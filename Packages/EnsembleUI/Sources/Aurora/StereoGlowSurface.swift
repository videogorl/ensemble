import Combine
import EnsembleCore
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Aurora's stereo glow, drawn by Core Animation: 80 sprite layers whose height and opacity
/// are re-targeted on two short timers while the compositor glides between samples, so
/// there is no per-frame app code. Size the view to the bar width × `baseHeight · maxScale`.
struct StereoGlowSurface: View {
    let bandsPublisher: AnyPublisher<StereoSpectrumBands, Never>
    let accentColor: Color
    let isActive: Bool
    let isLowPowerMode: Bool
    let barWidth: CGFloat
    let baseHeight: CGFloat

    @Environment(\.self) private var environment

    var body: some View {
        // Resolving in SwiftUI picks up the platform accent, including a user's macOS choice.
        let accent = accentColor.resolve(in: environment)
        Representable(
            bandsPublisher: bandsPublisher,
            configuration: StereoGlowRenderer.Configuration(
                accent: StereoGlowModel.RGB(red: Double(accent.red), green: Double(accent.green), blue: Double(accent.blue)),
                isActive: isActive,
                isLowPowerMode: isLowPowerMode,
                barWidth: barWidth,
                baseHeight: baseHeight
            )
        )
        .accessibilityHidden(true)
    }
}

#if canImport(UIKit)
extension StereoGlowSurface {
    struct Representable: UIViewRepresentable {
        let bandsPublisher: AnyPublisher<StereoSpectrumBands, Never>
        let configuration: StereoGlowRenderer.Configuration

        func makeCoordinator() -> StereoGlowRenderer {
            StereoGlowRenderer(bandsPublisher: bandsPublisher)
        }

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.layer.addSublayer(context.coordinator.layer)
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            context.coordinator.update(configuration)
        }

        static func dismantleUIView(_ view: UIView, coordinator: StereoGlowRenderer) {
            coordinator.stop()
        }
    }
}
#elseif canImport(AppKit)
extension StereoGlowSurface {
    struct Representable: NSViewRepresentable {
        let bandsPublisher: AnyPublisher<StereoSpectrumBands, Never>
        let configuration: StereoGlowRenderer.Configuration

        func makeCoordinator() -> StereoGlowRenderer {
            StereoGlowRenderer(bandsPublisher: bandsPublisher)
        }

        func makeNSView(context: Context) -> NSView {
            // Layer-hosting: the view owns a plain layer and the renderer manages what is inside it.
            let view = NSView()
            view.layer = CALayer()
            view.wantsLayer = true
            view.layer?.addSublayer(context.coordinator.layer)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            context.coordinator.update(configuration)
        }

        static func dismantleNSView(_ view: NSView, coordinator: StereoGlowRenderer) {
            coordinator.stop()
        }
    }
}
#endif

/// Owns the glow's layers, its two row timers and the latest band levels.
@MainActor
final class StereoGlowRenderer {
    struct Configuration: Equatable {
        var accent: StereoGlowModel.RGB
        var isActive: Bool
        var isLowPowerMode: Bool
        var barWidth: CGFloat
        var baseHeight: CGFloat
    }

    private typealias Row = StereoGlowModel.Row

    /// Keyframes per glide, sampling the log ease.
    private static let easeSamples = 8
    #if os(macOS)
    /// AppKit layers count y upward, so a tile's bottom edge is at y = 0.
    private static let bottomAnchorY: CGFloat = 0
    #else
    private static let bottomAnchorY: CGFloat = 1
    #endif

    let layer = CALayer()
    private var tiles: [Row: [CALayer]] = [:]
    private var timers: [Row: Timer] = [:]
    /// The levels each row last glided to, so silence and repeated values cost nothing.
    private var appliedLevels: [Row: [Float]] = [:]
    private var latestBands = StereoSpectrumBands.silent
    private var subscription: AnyCancellable?
    private var configuration: Configuration?

    init(bandsPublisher: AnyPublisher<StereoSpectrumBands, Never>) {
        // The bottom row is added first so the top row draws over it.
        for row in [Row.bottom, .top] {
            tiles[row] = (0..<StereoGlowModel.tileCount).map { _ in
                let tile = CALayer()
                tile.contentsGravity = .resize
                tile.anchorPoint = CGPoint(x: 0.5, y: Self.bottomAnchorY)
                tile.opacity = 0
                tile.transform = CATransform3DMakeScale(1, 0, 1)
                layer.addSublayer(tile)
                return tile
            }
        }
        subscription = bandsPublisher.sink { [weak self] bands in
            MainActor.assumeIsolated { self?.latestBands = bands }
        }
    }

    func update(_ configuration: Configuration) {
        let previous = self.configuration
        guard configuration != previous else { return }
        self.configuration = configuration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if configuration.accent != previous?.accent {
            applySprites(accent: configuration.accent)
        }
        if configuration.barWidth != previous?.barWidth || configuration.baseHeight != previous?.baseHeight {
            layout(barWidth: configuration.barWidth, baseHeight: configuration.baseHeight)
        }
        CATransaction.commit()

        if configuration.isActive != previous?.isActive || configuration.isLowPowerMode != previous?.isLowPowerMode {
            if configuration.isActive {
                startTimers(isLowPowerMode: configuration.isLowPowerMode)
            } else if previous?.isActive == true {
                settleToZero()
            }
        }
    }

    func stop() {
        stopTimers()
        subscription = nil
    }

    // MARK: - Layers

    private func applySprites(accent: StereoGlowModel.RGB) {
        let colors: [Row: StereoGlowModel.RGB] = [
            .top: accent,
            .bottom: StereoGlowModel.hueRotated(accent, degrees: StereoGlowModel.lowerRowHueRotation),
        ]
        for (row, rowTiles) in tiles {
            let sprite = colors[row].flatMap { StereoGlowModel.makeSprite(row: row, color: $0) }
            for tile in rowTiles { tile.contents = sprite }
        }
    }

    private func layout(barWidth: CGFloat, baseHeight: CGFloat) {
        let height = baseHeight * StereoGlowModel.maxScale
        layer.frame = CGRect(x: 0, y: 0, width: barWidth, height: height)
        let bottomY = Self.bottomAnchorY * height
        for rowTiles in tiles.values {
            for (index, tile) in rowTiles.enumerated() {
                let span = StereoGlowModel.tileSpan(ofTile: index, barWidth: barWidth)
                tile.bounds = CGRect(x: 0, y: 0, width: span.width, height: baseHeight)
                tile.position = CGPoint(x: span.minX + span.width / 2, y: bottomY)
            }
        }
    }

    // MARK: - Motion

    private func startTimers(isLowPowerMode: Bool) {
        stopTimers()
        for row in Row.allCases {
            // Low Power Mode halves both rates; each glide still lasts one period.
            let period = row.period * (isLowPowerMode ? 2 : 1)
            let timer = Timer(timeInterval: period, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample(row, period: period) }
            }
            RunLoop.main.add(timer, forMode: .common)
            timers[row] = timer
            sample(row, period: period)
        }
    }

    private func stopTimers() {
        timers.values.forEach { $0.invalidate() }
        timers = [:]
    }

    /// Takes the latest levels and glides every tile of `row` there over one period.
    private func sample(_ row: Row, period: TimeInterval) {
        let levels = (0..<StereoGlowModel.tileCount).map { StereoGlowModel.level(ofTile: $0, in: latestBands) }
        guard levels != appliedLevels[row] else { return }
        appliedLevels[row] = levels
        glide(row, to: levels, duration: period, easeWeight: row.easeWeight)
    }

    private func settleToZero() {
        stopTimers()
        let zeros = [Float](repeating: 0, count: StereoGlowModel.tileCount)
        for row in Row.allCases {
            appliedLevels[row] = zeros
            glide(row, to: zeros, duration: StereoGlowModel.settleDuration, easeWeight: 1)
        }
    }

    /// Animates each tile of `row` from where it is on screen to its levels' scale and opacity.
    private func glide(_ row: Row, to levels: [Float], duration: TimeInterval, easeWeight: Double) {
        guard let rowTiles = tiles[row] else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (tile, level) in zip(rowTiles, levels) {
            let target = row.response(to: level)
            let onScreen = tile.presentation() ?? tile
            let fromScale = (onScreen.value(forKeyPath: "transform.scale.y") as? NSNumber)?.doubleValue ?? 0
            let fromOpacity = Double(onScreen.opacity)
            tile.transform = CATransform3DMakeScale(1, target.scale, 1)
            tile.opacity = target.opacity
            tile.add(Self.easedAnimation("transform.scale.y", from: fromScale, to: Double(target.scale), duration: duration, weight: easeWeight), forKey: "scale")
            tile.add(Self.easedAnimation("opacity", from: fromOpacity, to: Double(target.opacity), duration: duration, weight: easeWeight), forKey: "opacity")
        }
        CATransaction.commit()
    }

    private static func easedAnimation(_ keyPath: String, from: Double, to: Double, duration: TimeInterval, weight: Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        let times = (0...easeSamples).map { Double($0) / Double(easeSamples) }
        animation.keyTimes = times.map { NSNumber(value: $0) }
        animation.values = times.map { from + (to - from) * StereoGlowModel.logEase($0, weight: weight) }
        animation.duration = duration
        return animation
    }
}
