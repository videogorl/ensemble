#if os(iOS)
import CoreImage
import EnsembleSupport
import Foundation
import Metal
import simd

final class LockScreenMetalBackdrop: @unchecked Sendable {
    enum MetalError: Error {
        case commandBufferCreationFailed
        case encoderCreationFailed
        case commandBufferFailed(status: MTLCommandBufferStatus, underlying: Error?)
        case outputImageCreationFailed
        case sessionFailed
    }

    private static let colorMeshSegments = 48
    private static let colorMeshVertexCount = colorMeshSegments * colorMeshSegments * 6

    private let device: MTLDevice
    let commandQueue: MTLCommandQueue
    private let colorMeshPipeline: MTLRenderPipelineState
    private let visualizerFieldPipeline: MTLRenderPipelineState
    private let visualizerPresentPipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
            let commandQueue = device.makeCommandQueue(),
            let meshLibrary = try? device.makeLibrary(source: Self.colorMeshSource, options: nil),
            let meshVertex = meshLibrary.makeFunction(name: "lockScreenMeshVertex"),
            let meshFragment = meshLibrary.makeFunction(name: "lockScreenColorMesh"),
            let vizLibrary = try? device.makeLibrary(source: VisualizerMetalShader.source, options: nil),
            let vizVertex = vizLibrary.makeFunction(name: "visualizerVertex"),
            let vizField = vizLibrary.makeFunction(name: "visualizerField"),
            let vizPresent = vizLibrary.makeFunction(name: "visualizerPresent")
        else { return nil }

        let meshDesc = MTLRenderPipelineDescriptor()
        meshDesc.vertexFunction = meshVertex
        meshDesc.fragmentFunction = meshFragment
        meshDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let fieldDesc = MTLRenderPipelineDescriptor()
        fieldDesc.vertexFunction = vizVertex
        fieldDesc.fragmentFunction = vizField
        fieldDesc.colorAttachments[0].pixelFormat = .r16Float

        let presentDesc = MTLRenderPipelineDescriptor()
        presentDesc.vertexFunction = vizVertex
        presentDesc.fragmentFunction = vizPresent
        presentDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToZero
        samplerDesc.tAddressMode = .clampToZero

        guard let colorMeshPipeline = try? device.makeRenderPipelineState(descriptor: meshDesc),
            let visualizerFieldPipeline = try? device.makeRenderPipelineState(descriptor: fieldDesc),
            let visualizerPresentPipeline = try? device.makeRenderPipelineState(descriptor: presentDesc),
            let sampler = device.makeSamplerState(descriptor: samplerDesc)
        else { return nil }

        self.device = device
        self.commandQueue = commandQueue
        self.colorMeshPipeline = colorMeshPipeline
        self.visualizerFieldPipeline = visualizerFieldPipeline
        self.visualizerPresentPipeline = visualizerPresentPipeline
        self.sampler = sampler
    }

    final class ColorMeshSession: @unchecked Sendable {
        private let backdrop: LockScreenMetalBackdrop
        private let texture: MTLTexture
        private let palette: [ArtworkPalette.RGB]
        private var failed = false
        private var didLogFailure = false

        init?(
            backdrop: LockScreenMetalBackdrop,
            width: Int,
            height: Int,
            palette: [ArtworkPalette.RGB]
        ) {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            guard let texture = backdrop.device.makeTexture(descriptor: desc) else { return nil }
            self.backdrop = backdrop
            self.texture = texture
            self.palette = palette
        }

        func renderFrame(progress: Float) throws -> CIImage {
            guard !failed else { throw MetalError.sessionFailed }
            let phase = Double(progress)
            let points = NowPlayingColorMesh.points(atPhase: phase)
            let colors = NowPlayingColorMesh.colors(from: palette, atPhase: phase).map {
                SIMD4<Float>(Float($0.red), Float($0.green), Float($0.blue), 1)
            }
            guard let commandBuffer = backdrop.commandQueue.makeCommandBuffer() else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "colorMesh failed to create command buffer")
                throw MetalError.commandBufferCreationFailed
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "colorMesh failed to create render encoder")
                throw MetalError.encoderCreationFailed
            }
            encoder.setRenderPipelineState(backdrop.colorMeshPipeline)
            points.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            colors.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.drawPrimitives(
                type: .triangle, vertexStart: 0, vertexCount: LockScreenMetalBackdrop.colorMeshVertexCount
            )
            encoder.endEncoding()
            do {
                try backdrop.commitAndVerify(commandBuffer, operation: "colorMesh", didLogFailure: &didLogFailure)
            } catch {
                failed = true
                throw error
            }
            guard
                let image = CIImage(mtlTexture: texture, options: [.colorSpace: backdrop.colorSpace])?
                    .oriented(.downMirrored)
            else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "colorMesh failed to wrap output texture")
                throw MetalError.outputImageCreationFailed
            }
            return image
        }
    }

    final class VisualizerSession: @unchecked Sendable {
        private let backdrop: LockScreenMetalBackdrop
        private let style: VisualizerStyle
        private let accent: SIMD4<Float>
        private let fieldTextures: [MTLTexture]
        private let outputTexture: MTLTexture
        private let outputSize: CGSize
        private let fieldWidth: Int
        private let fieldHeight: Int
        private let frameCount: Int
        private let fps: Float

        private var currentField = 0
        private var isPrepared = false
        private var failed = false
        private var didLogFailure = false
        private var uniforms = VisualizerMetalShader.Uniforms()
        private var waveform = [Float](repeating: 0, count: LiveAudioAnalyzer.waveformLength)
        private var bars = [Float](repeating: 0, count: VisualizerMetalShader.barCount)
        private var peaks = [Float](repeating: 0, count: VisualizerMetalShader.barCount)
        private var peakHold = [Float](repeating: 0, count: VisualizerMetalShader.barCount)
        private var peakVelocity = [Float](repeating: 0, count: VisualizerMetalShader.barCount)

        init?(
            backdrop: LockScreenMetalBackdrop,
            style: VisualizerStyle,
            accent: SIMD4<Float>,
            width: Int,
            height: Int,
            frameCount: Int,
            fps: Int32
        ) {
            let fieldWidth = max(1, width / 2)
            let fieldHeight = max(1, height / 2)

            let fieldDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float,
                width: fieldWidth,
                height: fieldHeight,
                mipmapped: false
            )
            fieldDesc.usage = [.renderTarget, .shaderRead]
            fieldDesc.storageMode = .private

            let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: fieldWidth,
                height: fieldHeight,
                mipmapped: false
            )
            outDesc.usage = [.renderTarget, .shaderRead]
            outDesc.storageMode = .private

            guard let f0 = backdrop.device.makeTexture(descriptor: fieldDesc),
                let f1 = backdrop.device.makeTexture(descriptor: fieldDesc),
                let outputTexture = backdrop.device.makeTexture(descriptor: outDesc)
            else { return nil }

            self.backdrop = backdrop
            self.style = style
            self.accent = accent
            self.fieldTextures = [f0, f1]
            self.outputTexture = outputTexture
            self.outputSize = CGSize(width: width, height: height)
            self.fieldWidth = fieldWidth
            self.fieldHeight = fieldHeight
            self.frameCount = frameCount
            self.fps = Float(fps)

            uniforms.fieldSize = SIMD2(Float(fieldWidth), Float(fieldHeight))
            uniforms.style = VisualizerMetalShader.styleIndex(style)
            uniforms.variant = 0
            if let palette = VisualizerMetalShader.palette(for: style, accent: accent) {
                uniforms.colorLow = palette.low
                uniforms.colorMid = palette.mid
                uniforms.colorHigh = palette.high
            }
        }

        func prepare(warmUpFrames: Int) throws {
            guard !failed else { throw MetalError.sessionFailed }
            guard let commandBuffer = backdrop.commandQueue.makeCommandBuffer() else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "visualizerPrepare failed to create command buffer")
                throw MetalError.commandBufferCreationFailed
            }
            for texture in fieldTextures {
                let clear = MTLRenderPassDescriptor()
                clear.colorAttachments[0].texture = texture
                clear.colorAttachments[0].loadAction = .clear
                clear.colorAttachments[0].storeAction = .store
                clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clear) else {
                    failed = true
                    backdrop.logFailureOnce(&didLogFailure, message: "visualizerClear failed to create render encoder")
                    throw MetalError.encoderCreationFailed
                }
                encoder.endEncoding()
            }
            if warmUpFrames > 0 {
                let start = max(0, frameCount - warmUpFrames)
                for frame in start..<frameCount {
                    try encodeFieldPass(into: commandBuffer, frame: frame)
                }
            }
            do {
                try backdrop.commitAndVerify(
                    commandBuffer, operation: "visualizerPrepare", didLogFailure: &didLogFailure
                )
            } catch {
                failed = true
                throw error
            }
            isPrepared = true
        }

        func renderFrame(frame: Int) throws -> CIImage {
            guard !failed else { throw MetalError.sessionFailed }
            if !isPrepared {
                try prepare(warmUpFrames: 0)
            }
            try step(frame: frame, present: true)
            guard
                let base = CIImage(mtlTexture: outputTexture, options: [.colorSpace: backdrop.colorSpace])?
                    .oriented(.downMirrored)
            else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "visualizerStep failed to wrap output texture")
                throw MetalError.outputImageCreationFailed
            }
            let scaleX = outputSize.width / CGFloat(fieldWidth)
            let scaleY = outputSize.height / CGFloat(fieldHeight)
            return base.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }

        private func encodeFieldPass(into commandBuffer: MTLCommandBuffer, frame: Int) throws {
            let progress = Float(frame % frameCount) / Float(frameCount)
            updateSyntheticAudio(progress: progress)

            let previous = fieldTextures[currentField]
            let next = fieldTextures[1 - currentField]

            let fieldPass = MTLRenderPassDescriptor()
            fieldPass.colorAttachments[0].texture = next
            fieldPass.colorAttachments[0].loadAction = .dontCare
            fieldPass.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: fieldPass) else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "visualizerField failed to create render encoder")
                throw MetalError.encoderCreationFailed
            }
            encoder.setRenderPipelineState(backdrop.visualizerFieldPipeline)
            encoder.setFragmentBytes(
                &uniforms, length: MemoryLayout<VisualizerMetalShader.Uniforms>.stride, index: 0)
            waveform.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
            bars.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            peaks.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 3) }
            encoder.setFragmentTexture(previous, index: 0)
            encoder.setFragmentSamplerState(backdrop.sampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            currentField = 1 - currentField
        }

        private func step(frame: Int, present: Bool) throws {
            guard let commandBuffer = backdrop.commandQueue.makeCommandBuffer() else {
                failed = true
                backdrop.logFailureOnce(&didLogFailure, message: "visualizerStep failed to create command buffer")
                throw MetalError.commandBufferCreationFailed
            }
            try encodeFieldPass(into: commandBuffer, frame: frame)

            if present {
                let next = fieldTextures[currentField]
                let presentPass = MTLRenderPassDescriptor()
                presentPass.colorAttachments[0].texture = outputTexture
                presentPass.colorAttachments[0].loadAction = .dontCare
                presentPass.colorAttachments[0].storeAction = .store
                guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: presentPass) else {
                    failed = true
                    backdrop.logFailureOnce(
                        &didLogFailure, message: "visualizerPresent failed to create render encoder"
                    )
                    throw MetalError.encoderCreationFailed
                }
                encoder.setRenderPipelineState(backdrop.visualizerPresentPipeline)
                encoder.setFragmentBytes(
                    &uniforms, length: MemoryLayout<VisualizerMetalShader.Uniforms>.stride, index: 0)
                encoder.setFragmentTexture(next, index: 0)
                encoder.setFragmentSamplerState(backdrop.sampler, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
            }

            do {
                try backdrop.commitAndVerify(
                    commandBuffer, operation: "visualizerStep", didLogFailure: &didLogFailure
                )
            } catch {
                failed = true
                throw error
            }
        }

        private func updateSyntheticAudio(progress: Float) {
            let deltaTime = 1 / fps
            let tau = 2 * Float.pi
            let theta = progress * tau

            let beatPulse = pow(max(0, 0.5 + 0.5 * sin(theta * 16)), 2.4)
            let swell = 0.5 + 0.5 * sin(theta * 2 - 0.6)
            let targetBass = min(1, 0.25 + 0.62 * beatPulse + 0.13 * swell)
            let targetLevel = min(1, 0.34 + 0.40 * beatPulse + 0.22 * swell)

            uniforms.bass = max(targetBass * targetBass, uniforms.bass - 2.5 * deltaTime)
            uniforms.level += (targetLevel - uniforms.level) * min(1, 12 * deltaTime)
            uniforms.time = progress * 25.0
            VisualizerMetalShader.applyMotion(to: &uniforms, style: style)

            let waveCount = waveform.count
            for i in 0..<waveCount {
                let x = Float(i) / Float(waveCount - 1)
                let envelope = sin(x * Float.pi)
                let fundamental = sin(x * tau * 3 + theta * 6) * 0.55
                let harmonic2 = sin(x * tau * 7 - theta * 10) * 0.28 * (0.4 + 0.6 * beatPulse)
                let harmonic3 = sin(x * tau * 13 + theta * 14) * 0.17 * swell
                waveform[i] = (fundamental + harmonic2 + harmonic3) * envelope * (0.55 + 0.45 * uniforms.level)
            }

            let count = bars.count
            for index in 0..<count {
                let band = Float(index) / Float(count - 1)
                let lowWeight = max(0, 1 - band * 1.45) * beatPulse
                let midWave = (0.5 + 0.5 * sin(band * 7.5 - theta * 4 + Float(index % 3) * 0.7)) * (0.45 + 0.45 * swell)
                let highShimmer = band * (0.5 + 0.5 * sin(band * 15 + theta * 8)) * 0.45
                let target = min(0.95, 0.14 + 0.56 * lowWeight + 0.42 * midWave + 0.26 * highShimmer)
                bars[index] = max(target, bars[index] - 1.6 * deltaTime)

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
        }
    }

    private func commitAndVerify(
        _ commandBuffer: MTLCommandBuffer,
        operation: String,
        didLogFailure: inout Bool
    ) throws {
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else {
            let error = MetalError.commandBufferFailed(
                status: commandBuffer.status,
                underlying: commandBuffer.error
            )
            logFailureOnce(
                &didLogFailure,
                message:
                    "\(operation) failed status=\(commandBuffer.status.rawValue) error=\(String(describing: commandBuffer.error))"
            )
            throw error
        }
    }

    private func logFailureOnce(_ didLogFailure: inout Bool, message: String) {
        guard !didLogFailure else { return }
        didLogFailure = true
        EnsembleLogger.error("[LockScreenArtwork] Metal \(message)")
    }

    func makeColorMeshSession(
        width: Int,
        height: Int,
        palette: [ArtworkPalette.RGB]
    ) -> ColorMeshSession? {
        ColorMeshSession(
            backdrop: self,
            width: width,
            height: height,
            palette: palette
        )
    }

    func makeVisualizerSession(
        style: VisualizerStyle,
        accent: SIMD4<Float>,
        width: Int,
        height: Int,
        frameCount: Int,
        fps: Int32
    ) -> VisualizerSession? {
        VisualizerSession(
            backdrop: self,
            style: style,
            accent: accent,
            width: width,
            height: height,
            frameCount: frameCount,
            fps: fps
        )
    }

    private static let colorMeshSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct MeshVertexOut {
            float4 position [[position]];
            float4 color;
        };

        static float2 hermite1D(float2 v0, float2 v1, float2 v2, float2 v3, uint seg, float t) {
            float2 m0 = v1 - v0;
            float2 m1 = 0.5 * (v2 - v0);
            float2 m2 = 0.5 * (v3 - v1);
            float2 m3 = v3 - v2;
            float2 p0 = seg == 0 ? v0 : (seg == 1 ? v1 : v2);
            float2 p1 = seg == 0 ? v1 : (seg == 1 ? v2 : v3);
            float2 t0 = seg == 0 ? m0 : (seg == 1 ? m1 : m2);
            float2 t1 = seg == 0 ? m1 : (seg == 1 ? m2 : m3);
            float t2 = t * t;
            float t3 = t2 * t;
            return (2.0 * t3 - 3.0 * t2 + 1.0) * p0
                + (t3 - 2.0 * t2 + t) * t0
                + (-2.0 * t3 + 3.0 * t2) * p1
                + (t3 - t2) * t1;
        }

        vertex MeshVertexOut lockScreenMeshVertex(
            uint vertexID [[vertex_id]],
            constant float2 *points [[buffer(0)]],
            constant float4 *colors [[buffer(1)]]
        ) {
            const uint segments = 48;
            const uint2 cornerOffsets[6] = {
                uint2(0, 0), uint2(1, 0), uint2(0, 1),
                uint2(1, 0), uint2(1, 1), uint2(0, 1)
            };
            uint quad = vertexID / 6;
            uint2 offset = cornerOffsets[vertexID % 6];
            uint qx = quad % segments;
            uint qy = quad / segments;

            float u = float(qx + offset.x) / float(segments);
            float v = float(qy + offset.y) / float(segments);

            float fx = u * 3.0;
            float fy = v * 3.0;
            uint ix = min(uint(fx), 2u);
            uint iy = min(uint(fy), 2u);
            float s = fx - float(ix);
            float t = fy - float(iy);

            float2 r0 = hermite1D(points[0], points[1], points[2], points[3], ix, s);
            float2 r1 = hermite1D(points[4], points[5], points[6], points[7], ix, s);
            float2 r2 = hermite1D(points[8], points[9], points[10], points[11], ix, s);
            float2 r3 = hermite1D(points[12], points[13], points[14], points[15], ix, s);
            float2 pos = hermite1D(r0, r1, r2, r3, iy, t);

            float sx = s * s * (3.0 - 2.0 * s);
            float sy = t * t * (3.0 - 2.0 * t);
            uint base = iy * 4 + ix;
            float4 top = mix(colors[base], colors[base + 1], sx);
            float4 bottom = mix(colors[base + 4], colors[base + 5], sx);
            float4 col = mix(top, bottom, sy);

            MeshVertexOut out;
            out.position = float4(pos.x * 2.0 - 1.0, 1.0 - pos.y * 2.0, 0.0, 1.0);
            out.color = col;
            return out;
        }

        fragment float4 lockScreenColorMesh(MeshVertexOut in [[stage_in]]) {
            return float4(in.color.rgb * 0.55, 1.0);
        }
        """
}
#endif
