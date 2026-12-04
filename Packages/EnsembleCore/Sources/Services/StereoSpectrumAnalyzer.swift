import Accelerate
import Foundation

/// Per-channel levels of the narrow bands the stereo glow shows, each 0...1, in
/// ascending `displayedBands` order.
public struct StereoSpectrumBands: Equatable, Sendable {
    /// The bands shown, out of 256 four-bin bands per channel (band `b` covers FFT bins
    /// 4b+3 ... 4b+6 at 44.1 kHz). Band 0 is deliberately left out, as in Zune.
    public static let displayedBands = [1, 2, 3, 4, 6, 10, 12, 25, 40, 51, 64, 80, 90, 102, 115, 128, 160, 179, 204, 255]
    public static let silent = StereoSpectrumBands(
        left: [Float](repeating: 0, count: displayedBands.count),
        right: [Float](repeating: 0, count: displayedBands.count)
    )

    public var left: [Float]
    public var right: [Float]
}

/// Reproduces the Zune desktop software's spectrum analysis for the stereo glow:
/// one unsmoothed 2048-point Blackman-Harris FFT per channel, each bin on an 80 dB
/// scale, averaged in decibels over four-bin bands.
/// See `docs/investigations/2026-12-04-zune-aurora-reverse-engineering.md`.
/// Owned by one reader and used from one thread.
final class StereoSpectrumAnalyzer {
    static let fftSize = 1 << fftLog2
    private static let fftLog2 = 11
    /// Bands are defined in Hz from Zune's 44.1 kHz bin layout, so other rates cover the same frequencies.
    private static let referenceBinWidth = 44_100.0 / Double(fftSize)
    /// 4-term Blackman-Harris, symmetric.
    private static let window: [Float] = (0..<fftSize).map { index in
        let phase = 2 * Double.pi * Double(index) / Double(fftSize - 1)
        return Float(0.35875 - 0.48829 * cos(phase) + 0.14128 * cos(2 * phase) - 0.01168 * cos(3 * phase))
    }

    /// The bins of one band: the ones below Nyquist, and how many slots the band averages over.
    private struct BandBins {
        var bins: Range<Int>
        var slotCount: Int
    }

    private let fft = vDSP.FFT(log2n: vDSP_Length(fftLog2), radix: .radix2, ofType: DSPSplitComplex.self)
    private var leftSamples = [Float](repeating: 0, count: fftSize)
    private var rightSamples = [Float](repeating: 0, count: fftSize)
    private var windowed = [Float](repeating: 0, count: fftSize)
    private var real = [Float](repeating: 0, count: fftSize / 2)
    private var imaginary = [Float](repeating: 0, count: fftSize / 2)
    private var bandBins: [BandBins] = []
    private var bandSampleRate: Double = 0

    /// The bands for the stereo audio `feed` is playing out now, or silence when there is none.
    func update(from feed: LiveAudioFeed) -> StereoSpectrumBands {
        guard feed.copyCurrentWindow(left: &leftSamples, right: &rightSamples) else { return .silent }
        return analyze(left: leftSamples, right: rightSamples, sampleRate: feed.sampleRate)
    }

    /// Band levels for one `fftSize` frame per channel, samples in -1...1.
    func analyze(left: [Float], right: [Float], sampleRate: Double) -> StereoSpectrumBands {
        guard sampleRate > 0, left.count == Self.fftSize, right.count == Self.fftSize else { return .silent }
        refreshBandBins(sampleRate: sampleRate)
        return StereoSpectrumBands(left: bandLevels(left), right: bandLevels(right))
    }

    private func bandLevels(_ samples: [Float]) -> [Float] {
        guard let fft else { return StereoSpectrumBands.silent.left }
        vDSP.multiply(samples, Self.window, result: &windowed)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                }
                let input = split
                fft.forward(input: input, output: &split)
            }
        }
        return bandBins.map { band in
            var sum: Float = 0
            for bin in band.bins { sum += Self.level(real: real[bin], imaginary: imaginary[bin]) }
            return sum / Float(band.slotCount)
        }
    }

    /// One bin's level: Zune's `10·log10(|X|²·2⁻²²)` on int16 samples, over 80 dB, re-expressed
    /// for float samples (×2¹⁵ in amplitude). vDSP's packed real FFT returns twice the DFT, so
    /// `|X|² = |vDSP|² / 4` and `256·|X|²` becomes `64·|vDSP|²`.
    private static func level(real: Float, imaginary: Float) -> Float {
        let power = 64 * (real * real + imaginary * imaginary)
        return min(1, max(0, 10 * log10(max(power, .leastNormalMagnitude)) / 80))
    }

    private func refreshBandBins(sampleRate: Double) {
        guard sampleRate != bandSampleRate else { return }
        bandSampleRate = sampleRate
        let binWidth = sampleRate / Double(Self.fftSize)
        let nyquistBin = Self.fftSize / 2
        bandBins = StereoSpectrumBands.displayedBands.map { band in
            // Band b spans [(4b + 2.5)·B, (4b + 6.5)·B) with B the 44.1 kHz bin width.
            let low = (4 * Double(band) + 2.5) * Self.referenceBinWidth
            let high = (4 * Double(band) + 6.5) * Self.referenceBinWidth
            let first = Int((low / binWidth).rounded(.up))
            let end = Int((high / binWidth).rounded(.up))
            if end > first {
                // Bins at or above Nyquist still count as zero-valued slots.
                return BandBins(bins: first..<max(first, min(end, nyquistBin)), slotCount: end - first)
            }
            let nearest = Int(((low + high) / 2 / binWidth).rounded())
            return nearest < nyquistBin && low < sampleRate / 2
                ? BandBins(bins: nearest..<(nearest + 1), slotCount: 1)
                : BandBins(bins: 0..<0, slotCount: 1)
        }
    }
}
