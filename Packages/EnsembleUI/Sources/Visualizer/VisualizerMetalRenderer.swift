import EnsembleCore
import SwiftUI

#if canImport(MetalKit)
import Metal
import MetalKit
import QuartzCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Renders the full-screen Now Playing visualizer from live engine output.
///
/// Every style draws an intensity field, then maps it to color. Battery and
/// Waves feed the previous field back with a small zoom, swirl, or drift, the
/// trail technique the early-2000s desktop visualizers used. Bars draws the
/// spectrum directly with falling peak caps.
final class VisualizerMetalRenderer: NSObject, MTKViewDelegate {
    fileprivate struct Pipelines: Sendable {
        let library: MTLLibrary
        let field: MTLRenderPipelineState
        let present: MTLRenderPipelineState
        let sampler: MTLSamplerState

        init?(device: MTLDevice) {
            guard let library = try? device.makeLibrary(source: VisualizerMetalShader.source, options: nil),
                let vertex = library.makeFunction(name: "visualizerVertex")
            else { return nil }
            func pipeline(_ name: String, format: MTLPixelFormat) -> MTLRenderPipelineState? {
                guard let fragment = library.makeFunction(name: name) else { return nil }
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = vertex
                descriptor.fragmentFunction = fragment
                descriptor.colorAttachments[0].pixelFormat = format
                return try? device.makeRenderPipelineState(descriptor: descriptor)
            }
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = .linear
            descriptor.magFilter = .linear
            descriptor.sAddressMode = .clampToZero
            descriptor.tAddressMode = .clampToZero
            guard let field = pipeline("visualizerField", format: VisualizerMetalRenderer.fieldFormat),
                let present = pipeline("visualizerPresent", format: .bgra8Unorm),
                let sampler = device.makeSamplerState(descriptor: descriptor)
            else { return nil }
            self.library = library
            self.field = field
            self.present = present
            self.sampler = sampler
        }
    }

    @MainActor @Observable
    fileprivate final class PipelineCache {
        static let shared = PipelineCache()
        private(set) var pipelines: Pipelines?

        private init() {
            guard let device = MTLCreateSystemDefaultDevice() else { return }
            Task {
                pipelines = await Task.detached(priority: .userInitiated) {
                    Pipelines(device: device)
                }.value
            }
        }
    }

    @MainActor static var isAvailable: Bool { PipelineCache.shared.pipelines != nil }

    private typealias Uniforms = VisualizerMetalShader.Uniforms
    private static let barCount = VisualizerMetalShader.barCount
    private static let batteryVariantCount = VisualizerMetalShader.batteryVariantCount
    private static let batteryVariantDuration = VisualizerMetalShader.batteryVariantDuration
    private static let fieldFormat = MTLPixelFormat.r16Float

    private let analyzer: LiveAudioAnalyzer
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let pipelines: Pipelines?

    private var fieldTextures: [MTLTexture] = []
    private var currentField = 0
    private var fieldNeedsClear = true
    private var uniforms = Uniforms()
    private var style: VisualizerStyle = .battery
    private var accent = SIMD4<Float>(0.3, 0.5, 1, 1)

    private let startTime = CACurrentMediaTime()
    private var lastFrameTime: Double?
    private var bars = [Float](repeating: 0, count: barCount)
    private var peaks = [Float](repeating: 0, count: barCount)
    private var peakHold = [Float](repeating: 0, count: barCount)
    private var peakVelocity = [Float](repeating: 0, count: barCount)
    private var isDrawing = false
    private var hasDrawn = false
    private var onDominantColorChange: ((ArtworkPalette.RGB) -> Void)?
    private var pendingDominantColor: ArtworkPalette.RGB?
    private var isColorPublishScheduled = false
    private var lastPublishedColor: ArtworkPalette.RGB?
    private var lastColorPublishTime: Double = -.infinity
    private var lastPublishedStyle: VisualizerStyle?
    private var lastPublishedVariant: UInt32?
    private static let colorPublishInterval: Double = 2.0
    private static let minimumColorChannelDelta: Double = 0.12

    @MainActor init(feed: LiveAudioFeed) {
        analyzer = LiveAudioAnalyzer(feed: feed)
        pipelines = PipelineCache.shared.pipelines
        device = pipelines?.library.device
        commandQueue = device?.makeCommandQueue()
        super.init()
    }

    func makeView() -> MTKView {
        let view = MTKView(frame: .zero, device: device)
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        view.isPaused = true
        return view
    }

    func update(
        view: MTKView,
        style: VisualizerStyle,
        accentColor: Color,
        framesPerSecond: Int,
        isPaused: Bool,
        onDominantColorChange: ((ArtworkPalette.RGB) -> Void)? = nil
    ) {
        self.onDominantColorChange = onDominantColorChange
        if onDominantColorChange == nil {
            pendingDominantColor = nil
        }
        let styleChanged = style != self.style
        if styleChanged {
            self.style = style
            fieldNeedsClear = true
        }
        let nextAccent = Self.resolvedRGBA(accentColor)
        let accentChanged = nextAccent != accent
        accent = nextAccent
        if view.preferredFramesPerSecond != framesPerSecond {
            view.preferredFramesPerSecond = framesPerSecond
        }
        let hasPipelines = pipelines != nil
        let shouldPause = isPaused || !hasPipelines
        let pauseChanged = view.isPaused != shouldPause
        if pauseChanged {
            view.isPaused = shouldPause
            lastFrameTime = nil
        }
        if shouldPause && hasPipelines && (!hasDrawn || styleChanged || accentChanged || pauseChanged) {
            view.draw()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Resizing the drawable can request a nested draw.
        guard !isDrawing else { return }
        isDrawing = true
        defer { isDrawing = false }

        let scale = Self.renderScale(for: view)
        let size = CGSize(
            width: (view.bounds.width * scale).rounded(.down),
            height: (view.bounds.height * scale).rounded(.down)
        )
        guard size.width > 0, size.height > 0 else { return }
        if view.drawableSize != size {
            view.drawableSize = size
        }
        prepareFieldTextures(size: size)

        guard fieldTextures.count == 2,
            let pipelines,
              let commandQueue,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        advanceAudioState()

        let previous = fieldTextures[currentField]
        let next = fieldTextures[1 - currentField]
        if fieldNeedsClear {
            let clear = MTLRenderPassDescriptor()
            clear.colorAttachments[0].texture = previous
            clear.colorAttachments[0].loadAction = .clear
            clear.colorAttachments[0].storeAction = .store
            clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            commandBuffer.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
            fieldNeedsClear = false
        }

        let fieldPass = MTLRenderPassDescriptor()
        fieldPass.colorAttachments[0].texture = next
        fieldPass.colorAttachments[0].loadAction = .dontCare
        fieldPass.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: fieldPass) {
            encoder.label = "Visualizer field"
            encoder.setRenderPipelineState(pipelines.field)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            analyzer.waveform.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
            bars.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            peaks.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 3) }
            encoder.setFragmentTexture(previous, index: 0)
            encoder.setFragmentSamplerState(pipelines.sampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        currentField = 1 - currentField

        guard let drawable = view.currentDrawable,
              let presentPass = view.currentRenderPassDescriptor,
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: presentPass) else {
            commandBuffer.commit()
            return
        }
        encoder.label = "Visualizer present"
        encoder.setRenderPipelineState(pipelines.present)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(next, index: 0)
        encoder.setFragmentSamplerState(pipelines.sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        hasDrawn = true
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Audio state

    private func advanceAudioState() {
        let now = CACurrentMediaTime()
        let deltaTime = Float(min(0.1, max(0, now - (lastFrameTime ?? now))))
        lastFrameTime = now
        analyzer.update()
        let spectrum = analyzer.spectrum

        let bandsPerBar = spectrum.count / Self.barCount
        var barSum: Float = 0
        var barPeak: Float = 0
        for index in 0..<Self.barCount {
            let start = index * bandsPerBar
            let target = spectrum[start..<(start + bandsPerBar)].max() ?? 0
            let boosted = pow(max(0, min(1, target)), 0.65)
            bars[index] = max(boosted, bars[index] - 1.5 * deltaTime)
            barSum += bars[index]
            barPeak = max(barPeak, bars[index])

            if bars[index] >= peaks[index] {
                peaks[index] = bars[index]
                peakHold[index] = 0.35
                peakVelocity[index] = 0
            } else if peakHold[index] > 0 {
                peakHold[index] -= deltaTime
            } else {
                peakVelocity[index] += 2.2 * deltaTime
                peaks[index] = max(bars[index], peaks[index] - peakVelocity[index] * deltaTime)
            }
        }

        let bass = (spectrum.prefix(6).reduce(0, +) / 6)
        uniforms.bass = max(bass * bass, uniforms.bass - 2.5 * deltaTime)
        uniforms.level += (analyzer.level - uniforms.level) * min(1, 12 * deltaTime)

        let elapsed = now - startTime
        uniforms.time = Float(elapsed.truncatingRemainder(dividingBy: 3600))
        uniforms.style = VisualizerMetalShader.styleIndex(style)
        uniforms.variant = style == .battery
            ? UInt32(Int(elapsed / Self.batteryVariantDuration) % Self.batteryVariantCount)
            : 0
        VisualizerMetalShader.applyMotion(to: &uniforms, style: style)
        applyPalette()

        let barEnergy = 0.55 * (barSum / Float(Self.barCount)) + 0.45 * barPeak
        publishDominantColorIfNeeded(now: now, barEnergy: barEnergy)
    }

    private func publishDominantColorIfNeeded(now: Double, barEnergy: Float) {
        guard onDominantColorChange != nil else { return }
        let modeChanged = lastPublishedStyle != style || lastPublishedVariant != uniforms.variant
        guard modeChanged || now - lastColorPublishTime >= Self.colorPublishInterval else { return }
        let next = Self.dominantColor(
            style: style,
            variant: uniforms.variant,
            time: uniforms.time,
            level: uniforms.level,
            bass: uniforms.bass,
            barEnergy: barEnergy,
            accentRGBA: accent
        )
        let changedEnough =
            lastPublishedColor.map { previous in
                abs(previous.red - next.red) >= Self.minimumColorChannelDelta
                    || abs(previous.green - next.green) >= Self.minimumColorChannelDelta
                    || abs(previous.blue - next.blue) >= Self.minimumColorChannelDelta
            } ?? true
        guard modeChanged || changedEnough else { return }
        lastPublishedStyle = style
        lastPublishedVariant = uniforms.variant
        lastPublishedColor = next
        lastColorPublishTime = now
        scheduleDominantColorPublish(next)
    }

    private func scheduleDominantColorPublish(_ color: ArtworkPalette.RGB) {
        pendingDominantColor = color
        guard !isColorPublishScheduled else { return }
        isColorPublishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isColorPublishScheduled = false
            guard let color = self.pendingDominantColor else { return }
            self.pendingDominantColor = nil
            self.onDominantColorChange?(color)
        }
    }

    private func applyPalette() {
        guard let palette = VisualizerMetalShader.palette(for: style, accent: accent) else { return }
        uniforms.colorLow = palette.low
        uniforms.colorMid = palette.mid
        uniforms.colorHigh = palette.high
    }

    static func dominantColor(
        style: VisualizerStyle,
        variant: UInt32 = 0,
        time: Float = 0,
        level: Float = 0.35,
        bass: Float = 0.2,
        barEnergy: Float = 0.45,
        accent: Color
    ) -> ArtworkPalette.RGB {
        dominantColor(
            style: style,
            variant: variant,
            time: time,
            level: level,
            bass: bass,
            barEnergy: barEnergy,
            accentRGBA: resolvedRGBA(accent)
        )
    }

    static func dominantColor(
        style: VisualizerStyle,
        variant: UInt32,
        time: Float,
        level: Float,
        bass: Float,
        barEnergy: Float,
        accentRGBA: SIMD4<Float>
    ) -> ArtworkPalette.RGB {
        if style == .battery {
            let phase: SIMD3<Float> =
                switch variant % UInt32(batteryVariantCount) {
                case 0: SIMD3(0.0, 0.33, 0.67)
                case 1: SIMD3(0.05, 0.15, 0.3)
                default: SIMD3(0.5, 0.25, 0.0)
                }
            let intensity = min(1, max(0, 0.38 + 0.42 * level + 0.12 * bass))
            let t = intensity * 0.9 + time * 0.04
            let angle = Float(2 * Double.pi) * (SIMD3(repeating: t) + phase)
            return ArtworkPalette.RGB(
                red: Double(0.5 + 0.5 * cos(angle.x)),
                green: Double(0.5 + 0.5 * cos(angle.y)),
                blue: Double(0.5 + 0.5 * cos(angle.z))
            )
        }
        guard let palette = VisualizerMetalShader.palette(for: style, accent: accentRGBA) else {
            return ArtworkPalette.RGB(
                red: Double(min(1, max(0, accentRGBA.x))),
                green: Double(min(1, max(0, accentRGBA.y))),
                blue: Double(min(1, max(0, accentRGBA.z)))
            )
        }
        let intensity: Float =
            style == .bars
            ? min(1, max(0.32, 0.34 + 0.58 * barEnergy))
            : min(1, max(0.32, 0.36 + 0.50 * level + 0.14 * bass))
        let low = SIMD3(palette.low.x, palette.low.y, palette.low.z)
        let mid = SIMD3(palette.mid.x, palette.mid.y, palette.mid.z)
        let high = SIMD3(palette.high.x, palette.high.y, palette.high.z)
        let color: SIMD3<Float>
        if intensity < 0.6 {
            color = low + (mid - low) * (intensity / 0.6)
        } else {
            color = mid + (high - mid) * min(1, (intensity - 0.6) / 0.4)
        }
        return ArtworkPalette.RGB(
            red: Double(min(1, max(0, color.x))),
            green: Double(min(1, max(0, color.y))),
            blue: Double(min(1, max(0, color.z)))
        )
    }

    // MARK: - Resources

    private func prepareFieldTextures(size: CGSize) {
        let width = Int(size.width)
        let height = Int(size.height)
        if fieldTextures.count == 2, fieldTextures[0].width == width, fieldTextures[0].height == height {
            return
        }
        guard let device else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.fieldFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        fieldTextures = (0..<2).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        uniforms.fieldSize = SIMD2(Float(width), Float(height))
        fieldNeedsClear = true
    }

    /// Half the native pixel density keeps the fill cost low; the soft upscale suits the look.
    private static func renderScale(for view: MTKView) -> CGFloat {
        #if canImport(UIKit)
        return max(1, view.traitCollection.displayScale) * 0.5
        #else
        let backing = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        return max(1, backing) * 0.5
        #endif
    }

    private static func resolvedRGBA(_ color: Color) -> SIMD4<Float> {
        #if canImport(UIKit)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return SIMD4(Float(red), Float(green), Float(blue), 1)
        #else
        let resolved = NSColor(color).usingColorSpace(.deviceRGB) ?? .systemBlue
        return SIMD4(Float(resolved.redComponent), Float(resolved.greenComponent), Float(resolved.blueComponent), 1)
        #endif
    }
}
#endif
