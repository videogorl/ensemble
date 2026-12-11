import Foundation
import simd

public enum VisualizerMetalShader {
    public struct Uniforms: Sendable {
        public var fieldSize: SIMD2<Float> = .zero
        public var time: Float = 0
        public var bass: Float = 0
        public var level: Float = 0
        public var decay: Float = 0.95
        public var zoom: Float = 1
        public var rotation: Float = 0
        public var style: UInt32 = 0
        public var variant: UInt32 = 0
        public var barCount: UInt32 = UInt32(VisualizerMetalShader.barCount)
        public var waveformLength: UInt32 = UInt32(LiveAudioAnalyzer.waveformLength)
        public var colorLow: SIMD4<Float> = .zero
        public var colorMid: SIMD4<Float> = .zero
        public var colorHigh: SIMD4<Float> = .zero

        public init() {}
    }

    public struct Palette: Sendable, Equatable {
        public let low: SIMD4<Float>
        public let mid: SIMD4<Float>
        public let high: SIMD4<Float>

        public init(low: SIMD4<Float>, mid: SIMD4<Float>, high: SIMD4<Float>) {
            self.low = low
            self.mid = mid
            self.high = high
        }
    }

    public static let barCount = 32
    public static let batteryVariantCount = 3
    public static let batteryVariantDuration: Double = 24

    public static func styleIndex(_ style: VisualizerStyle) -> UInt32 {
        switch style {
        case .battery: 0
        case .bars: 1
        case .waves: 2
        }
    }

    public static func palette(for style: VisualizerStyle, accent: SIMD4<Float>) -> Palette? {
        switch style {
        case .battery:
            nil
        case .bars:
            Palette(low: accent * 0.35, mid: accent, high: accent + (SIMD4<Float>(1, 1, 1, 1) - accent) * 0.75)
        case .waves:
            Palette(low: SIMD4(0.02, 0.07, 0.24, 1), mid: SIMD4(0.08, 0.55, 0.85, 1), high: SIMD4(0.85, 0.97, 1, 1))
        }
    }

    public static func applyMotion(to uniforms: inout Uniforms, style: VisualizerStyle) {
        switch (style, uniforms.variant) {
        case (.battery, 0):
            uniforms.decay = 0.955
            uniforms.zoom = 1.012 + uniforms.bass * 0.035
            uniforms.rotation = 0.006
        case (.battery, 1):
            uniforms.decay = 0.962
            uniforms.zoom = 1.006 + uniforms.bass * 0.02
            uniforms.rotation = -0.014
        case (.battery, _):
            uniforms.decay = 0.95
            uniforms.zoom = 0.988 - uniforms.bass * 0.02
            uniforms.rotation = 0.018
        case (.waves, _):
            uniforms.decay = 0.982
            uniforms.zoom = 1
            uniforms.rotation = 0
        case (.bars, _):
            uniforms.decay = 0
            uniforms.zoom = 1
            uniforms.rotation = 0
        }
    }

    public static let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 uv;
        };

        struct Uniforms {
            float2 fieldSize;
            float time;
            float bass;
            float level;
            float decay;
            float zoom;
            float rotation;
            uint style;
            uint variant;
            uint barCount;
            uint waveformLength;
            float4 colorLow;
            float4 colorMid;
            float4 colorHigh;
        };

        vertex VertexOut visualizerVertex(uint vertexID [[vertex_id]]) {
            const float2 positions[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
            VertexOut out;
            out.position = float4(positions[vertexID], 0.0, 1.0);
            out.uv = positions[vertexID] * float2(0.5, -0.5) + 0.5;
            return out;
        }

        static float sampleWave(constant float *wave, uint count, float t) {
            float x = clamp(t, 0.0, 1.0) * float(count - 1);
            uint i = uint(x);
            uint j = min(i + 1, count - 1);
            return mix(wave[i], wave[j], x - float(i));
        }

        static float glowLine(float distance, float thickness) {
            return smoothstep(thickness * 2.5, 0.0, distance);
        }

        fragment float4 visualizerField(
            VertexOut in [[stage_in]],
            constant Uniforms &u [[buffer(0)]],
            constant float *wave [[buffer(1)]],
            constant float *bars [[buffer(2)]],
            constant float *peaks [[buffer(3)]],
            texture2d<float> previous [[texture(0)]],
            sampler fieldSampler [[sampler(0)]]
        ) {
            float aspect = u.fieldSize.x / max(u.fieldSize.y, 1.0);
            float2 uv = in.uv;
            float2 p = (uv - 0.5) * float2(aspect, 1.0);
            float pixel = 1.0 / max(u.fieldSize.y, 1.0);

            if (u.style == 1) {
                float height = 1.0 - uv.y;
                float slot = uv.x * float(u.barCount);
                uint index = min(uint(slot), u.barCount - 1);
                float within = fract(slot);
                const float maxHeight = 0.84;
                float barLevel = max(bars[index], 0.08);
                float top = barLevel * maxHeight;
                float peak = max(peaks[index], 0.08) * maxHeight + 0.012;
                float inBar = within >= 0.10 && within <= 0.90 ? 1.0 : 0.0;
                float body = 0.0;
                if (height <= top) {
                    float progress = height / max(top, 0.001);
                    body = mix(0.28, 0.82, progress) * inBar;
                } else {
                    float above = height - top;
                    body = exp(-above * 4.2) * (0.28 + 0.34 * barLevel) * mix(0.45, 1.0, inBar);
                }
                float ambient = exp(-height * 2.2) * (0.14 + 0.18 * u.level);
                float value = max(body, ambient);
                if (inBar > 0.5 && abs(height - peak) < 0.006) {
                    value = 1.0;
                }
                return float4(value, 0.0, 0.0, 1.0);
            }

            float c = cos(u.rotation);
            float s = sin(u.rotation);
            float2 q = float2(c * p.x - s * p.y, s * p.x + c * p.y) / u.zoom;
            float history;
            if (u.style == 2) {
                q.y += 0.0075;
                float2 previousUV = q / float2(aspect, 1.0) + 0.5;
                float2 dx = float2(2.2 / max(u.fieldSize.x, 1.0), 0.0);
                history = 0.5 * previous.sample(fieldSampler, previousUV).r
                    + 0.25 * previous.sample(fieldSampler, previousUV - dx).r
                    + 0.25 * previous.sample(fieldSampler, previousUV + dx).r;
            } else {
                q += 0.004 * float2(sin(q.y * 9.0 + u.time * 0.7), cos(q.x * 9.0 - u.time * 0.6));
                history = previous.sample(fieldSampler, q / float2(aspect, 1.0) + 0.5).r;
            }
            history *= u.decay;

            float thickness = (1.5 + 3.0 * u.level) * pixel;
            float line;
            if (u.style == 2) {
                float waveBoost = mix(1.8, 1.0, u.level);
                float idleRipple = sin(uv.x * 9.42477 + u.time * 0.9) * 0.025;
                float y = sampleWave(wave, u.waveformLength, uv.x) * 0.30 * waveBoost + idleRipple;
                float yUpper = sampleWave(wave, u.waveformLength, fract(uv.x * 0.8 + 0.15)) * 0.24 * waveBoost
                    + sin(uv.x * 6.28318 - u.time * 0.7) * 0.03;
                float waveThickness = (3.0 + 4.5 * u.level) * pixel;
                float primary = glowLine(abs(p.y - 0.16 - y), waveThickness);
                float upper = glowLine(abs(p.y + 0.16 - yUpper), waveThickness * 1.25) * 0.78;
                float lower = glowLine(abs(p.y - 0.32 + y * 0.55), waveThickness * 1.4) * 0.65;
                line = max(primary, max(upper, lower));
            } else if (u.variant == 0) {
                float angle = atan2(p.y, p.x) / (2.0 * M_PI_F) + 0.5;
                float radius = 0.17 + 0.06 * u.bass + sampleWave(wave, u.waveformLength, abs(angle * 2.0 - 1.0)) * 0.12;
                line = glowLine(abs(length(p) - radius), thickness);
            } else if (u.variant == 1) {
                float y = sampleWave(wave, u.waveformLength, uv.x) * 0.24;
                line = glowLine(abs(p.y - y), thickness);
            } else {
                float x = sampleWave(wave, u.waveformLength, uv.y) * 0.16;
                line = glowLine(abs(abs(p.x) - (0.1 + 0.05 * u.bass + x)), thickness);
            }

            float gain = u.style == 2 ? (0.90 + 0.30 * u.level) : (0.75 + 0.5 * u.level);
            float value = max(history, line * gain);
            return float4(value, 0.0, 0.0, 1.0);
        }

        fragment float4 visualizerPresent(
            VertexOut in [[stage_in]],
            constant Uniforms &u [[buffer(0)]],
            texture2d<float> field [[texture(0)]],
            sampler fieldSampler [[sampler(0)]]
        ) {
            float v = field.sample(fieldSampler, in.uv).r;
            float3 color;
            if (u.style == 0) {
                float3 phase = u.variant == 0 ? float3(0.0, 0.33, 0.67)
                    : (u.variant == 1 ? float3(0.05, 0.15, 0.3) : float3(0.5, 0.25, 0.0));
                float t = v * 0.9 + u.time * 0.04;
                color = (0.5 + 0.5 * cos(6.28318 * (t + phase))) * smoothstep(0.02, 0.3, v);
            } else {
                float3 low = u.colorLow.rgb;
                float3 mid = u.colorMid.rgb;
                float3 high = u.colorHigh.rgb;
                color = v < 0.6 ? mix(low, mid, v / 0.6) : mix(mid, high, saturate((v - 0.6) / 0.4));
                color *= smoothstep(0.0, 0.12, v);
            }
            return float4(color, 1.0);
        }
        """
}
