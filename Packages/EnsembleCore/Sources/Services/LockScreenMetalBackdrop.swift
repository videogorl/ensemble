#if os(iOS)
import CoreImage
import Foundation
import Metal
import simd

final class LockScreenMetalBackdrop: @unchecked Sendable {
    private struct ColorMeshUniforms {
        var progress: Float = 0
        var pad0: Float = 0
        var pad1: Float = 0
        var pad2: Float = 0
        var c0: SIMD4<Float> = .zero
        var c1: SIMD4<Float> = .zero
        var c2: SIMD4<Float> = .zero
        var c3: SIMD4<Float> = .zero
        var c4: SIMD4<Float> = .zero
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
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
        private let albumColors: [SIMD4<Float>]
        private let artistColors: [SIMD4<Float>]

        init?(
            backdrop: LockScreenMetalBackdrop,
            width: Int,
            height: Int,
            albumColors: [SIMD4<Float>],
            artistColors: [SIMD4<Float>]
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
            self.albumColors = albumColors
            self.artistColors = artistColors
        }

        func renderFrame(progress: Float) -> CIImage? {
            let morph = (1 - cos(progress * 2 * .pi)) * 0.5
            func color(_ index: Int) -> SIMD4<Float> {
                let a = albumColors[index % albumColors.count]
                let b = artistColors[index % artistColors.count]
                return a + (b - a) * morph
            }
            var uniforms = ColorMeshUniforms(
                progress: progress,
                c0: color(0),
                c1: color(1),
                c2: color(2),
                c3: color(3),
                c4: color(4)
            )
            guard let commandBuffer = backdrop.commandQueue.makeCommandBuffer() else { return nil }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
                encoder.setRenderPipelineState(backdrop.colorMeshPipeline)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ColorMeshUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
            }
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return CIImage(mtlTexture: texture, options: [.colorSpace: backdrop.colorSpace])?.oriented(.downMirrored)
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
            clearField()
        }

        func warmUp(frames: Int) {
            let start = max(0, frameCount - frames)
            for frame in start..<frameCount {
                step(frame: frame, present: false)
            }
        }

        func renderFrame(frame: Int) -> CIImage? {
            step(frame: frame, present: true)
            guard
                let base = CIImage(mtlTexture: outputTexture, options: [.colorSpace: backdrop.colorSpace])?
                    .oriented(.downMirrored)
            else { return nil }
            let scaleX = outputSize.width / CGFloat(fieldWidth)
            let scaleY = outputSize.height / CGFloat(fieldHeight)
            return base.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }

        private func clearField() {
            guard let commandBuffer = backdrop.commandQueue.makeCommandBuffer() else { return }
            for texture in fieldTextures {
                let clear = MTLRenderPassDescriptor()
                clear.colorAttachments[0].texture = texture
                clear.colorAttachments[0].loadAction = .clear
                clear.colorAttachments[0].storeAction = .store
                clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                commandBuffer.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
            }
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }

        private func step(frame: Int, present: Bool) {
            let progress = Float(frame % frameCount) / Float(frameCount)
            updateSyntheticAudio(progress: progress)

            guard let commandBuffer = backdrop.commandQueue.makeCommandBuffer() else { return }
            let previous = fieldTextures[currentField]
            let next = fieldTextures[1 - currentField]

            let fieldPass = MTLRenderPassDescriptor()
            fieldPass.colorAttachments[0].texture = next
            fieldPass.colorAttachments[0].loadAction = .dontCare
            fieldPass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: fieldPass) {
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
            }
            currentField = 1 - currentField

            if present {
                let presentPass = MTLRenderPassDescriptor()
                presentPass.colorAttachments[0].texture = outputTexture
                presentPass.colorAttachments[0].loadAction = .dontCare
                presentPass.colorAttachments[0].storeAction = .store
                if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: presentPass) {
                    encoder.setRenderPipelineState(backdrop.visualizerPresentPipeline)
                    encoder.setFragmentBytes(
                        &uniforms, length: MemoryLayout<VisualizerMetalShader.Uniforms>.stride, index: 0)
                    encoder.setFragmentTexture(next, index: 0)
                    encoder.setFragmentSamplerState(backdrop.sampler, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.endEncoding()
                }
            }

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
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

    func makeColorMeshSession(
        width: Int,
        height: Int,
        albumColors: [SIMD4<Float>],
        artistColors: [SIMD4<Float>]
    ) -> ColorMeshSession? {
        ColorMeshSession(
            backdrop: self,
            width: width,
            height: height,
            albumColors: albumColors,
            artistColors: artistColors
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
            float2 uv;
        };

        struct ColorMeshUniforms {
            float progress;
            float pad0;
            float pad1;
            float pad2;
            float4 c0;
            float4 c1;
            float4 c2;
            float4 c3;
            float4 c4;
        };

        vertex MeshVertexOut lockScreenMeshVertex(uint vertexID [[vertex_id]]) {
            const float2 positions[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
            MeshVertexOut out;
            out.position = float4(positions[vertexID], 0.0, 1.0);
            out.uv = positions[vertexID] * float2(0.5, -0.5) + 0.5;
            return out;
        }

        fragment float4 lockScreenColorMesh(
            MeshVertexOut in [[stage_in]],
            constant ColorMeshUniforms &u [[buffer(0)]]
        ) {
            const uint colorIndices[16] = { 0, 1, 1, 0, 2, 1, 3, 3, 2, 4, 0, 3, 0, 4, 4, 0 };
            float4 palette[5] = { u.c0, u.c1, u.c2, u.c3, u.c4 };
            float2 uv = in.uv;
            float3 sum = float3(0.0);
            float weightSum = 0.0;

            for (uint i = 0; i < 16; ++i) {
                uint row = i / 4;
                uint col = i % 4;
                float2 pos = float2(float(col) / 3.0, float(row) / 3.0);
                bool moveX = col > 0 && col < 3;
                bool moveY = row > 0 && row < 3;
                if (moveX || moveY) {
                    float path = float(i);
                    float angle = u.progress * 6.2831853 + path * 1.24;
                    if (moveX) {
                        pos.x += cos(angle) * (0.075 + path * 0.0015);
                    }
                    if (moveY) {
                        pos.y += sin(angle) * (0.085 - path * 0.0015);
                    }
                }
                float2 delta = uv - pos;
                float d2 = dot(delta, delta);
                float w = exp(-d2 * 9.5);
                sum += palette[colorIndices[i]].rgb * w;
                weightSum += w;
            }

            float3 color = sum / max(weightSum, 0.0001);
            color *= 0.64;
            return float4(color, 1.0);
        }
        """
}
#endif
