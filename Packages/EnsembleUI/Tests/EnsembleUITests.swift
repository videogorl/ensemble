import Combine
import EnsembleDesignTokens
import EnsembleDomain
import SwiftUI
import XCTest
@testable import EnsembleUI
@testable import EnsembleCore
import EnsemblePersistence
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

final class EnsembleUITests: XCTestCase {
    #if !os(tvOS)
    func testWaveformDownsamplingBucketsDoNotOverlap() {
        XCTAssertEqual(WaveformView.peakPreservingResample([0, 0, 1, 0, 0], to: 2), [0, 1])
    }
    #endif

    func testNowPlayingOverflowIncludesEveryActionOnceAndGroupsSharing() {
        let sections = NowPlayingSecondaryMenuSection.allCases
        let folded: [NowPlayingSecondaryAction] = [
            .info, .shareLink, .addToLibrary, .addToPlaylist, .addToRecentPlaylist, .favorite,
        ]
        let actions = sections.flatMap { $0.actions(folded: folded) }
        let expected = Set(NowPlayingSecondaryAction.allCases)

        XCTAssertEqual(actions.first, .customize)
        XCTAssertEqual(actions.last, .favorite)
        XCTAssertEqual(Set(actions), expected)
        XCTAssertEqual(actions.count, expected.count)
        XCTAssertEqual(NowPlayingSecondaryMenuSection.folded.actions(folded: folded), [.info])
        XCTAssertEqual(
            NowPlayingSecondaryMenuSection.share.actions(folded: folded),
            [.shareEnsembleLink, .shareLink, .shareAudioFile])
        XCTAssertEqual(
            NowPlayingSecondaryMenuSection.playlistsAndQueue.actions(folded: folded),
            [.addToLibrary, .addToPlaylist, .addToRecentPlaylist])
        XCTAssertEqual(
            NowPlayingSecondaryMenuSection.favorite.actions(folded: folded),
            [.favorite])
    }

    func testMediaDetailSourceLabelsUseProviderOrLibraryAndServer() {
        let appleMusic = MusicSourcePresentation(
            capabilities: MusicSourceType.appleMusic.capabilities,
            serverName: "Apple Music",
            libraryName: "Apple Music",
            accountName: "This Device"
        )
        let plex = MusicSourcePresentation(
            capabilities: MusicSourceType.plex.capabilities,
            serverName: "Minibar",
            libraryName: "Music",
            accountName: "Plex Account"
        )

        XCTAssertEqual(
            mediaDetailSourceLabel(
                sourceType: .appleMusic,
                presentation: appleMusic,
                demoModeEnabled: false
            ),
            "Apple Music"
        )
        XCTAssertEqual(
            mediaDetailSourceLabel(
                sourceType: .plex,
                presentation: plex,
                demoModeEnabled: false
            ),
            "Music · Minibar"
        )
        XCTAssertEqual(
            mediaDetailSourceLabel(
                sourceType: .plex,
                presentation: plex,
                demoModeEnabled: true
            ),
            "Music · Plex Server"
        )
    }

    func testDuplicateProfileFocusServerTitleIncludesAccountEmail() {
        XCTAssertEqual(
            ProfileToolbarButton.serverSectionTitle(
                "Server Name",
                email: "email@domain.com",
                isDuplicate: true
            ),
            "Server Name (email@domain.com)"
        )
    }

    func testCompactArtistHeroOverscrollStartsBeforeSafeAreaClears() {
        XCTAssertEqual(
            ArtistDetailView.compactHeroOverscroll(globalMinY: -59),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            ArtistDetailView.compactHeroOverscroll(globalMinY: 11),
            11,
            accuracy: 0.001
        )
        XCTAssertEqual(
            ArtistDetailView.compactHeroOverscroll(globalMinY: 59),
            59,
            accuracy: 0.001
        )
    }

    func testNowPlayingMetricsDeriveEverySizeFromTheColumn() {
        let roomy = NowPlayingMetrics(paneWidth: 1000, height: 1400)

        XCTAssertEqual(roomy.column, NowPlayingMetrics.maxColumn)
        XCTAssertEqual(roomy.artwork, roomy.column)
        XCTAssertEqual(roomy.margin, 72)
        XCTAssertEqual(roomy.scale, 1.3, accuracy: 0.001)
        XCTAssertEqual(roomy.stackHeight, 1400)
        XCTAssertGreaterThan(roomy.artworkTop, NowPlayingMetrics.minimumArtworkMargin)
        XCTAssertEqual(
            roomy.artwork + 2 * roomy.artworkTop + roomy.titleRowHeight + 2 * roomy.groupGap
                + roomy.scrubberHeight + roomy.playbackSpacing + roomy.transportHeight + roomy.barButton,
            roomy.stackHeight,
            accuracy: 0.001
        )
    }

    func testNowPlayingMetricsShrinkArtworkBeforeControlsWhenTheTitleNeedsMoreSpace() {
        let tall = NowPlayingMetrics(paneWidth: 390, height: 900)
        let short = NowPlayingMetrics(paneWidth: 390, height: 440)
        let largeText = NowPlayingMetrics(
            paneWidth: 390, height: 440, fontSizes: .init(album: 26, title: 44, artist: 34, caption: 24)
        )

        XCTAssertEqual(tall.artwork, tall.column)
        XCTAssertLessThan(short.artwork, tall.artwork)
        XCTAssertLessThan(largeText.artwork, short.artwork)
        XCTAssertGreaterThan(largeText.titleRowHeight, short.titleRowHeight)
        XCTAssertGreaterThan(largeText.scrubberHeight, short.scrubberHeight)
        XCTAssertEqual(largeText.column, tall.column)
        XCTAssertEqual(short.artworkTop, NowPlayingMetrics.minimumArtworkMargin, accuracy: 0.001)
        XCTAssertGreaterThan(tall.artworkTop, short.artworkTop)
        XCTAssertEqual(tall.groupGap, 28)
        XCTAssertEqual(short.groupGap, 12)
    }

    func testNowPlayingCompressesMarginsThenGroupGapsThenArtwork() {
        let roomy = NowPlayingMetrics(paneWidth: 390, height: 900)
        let heightAtMinimumMargins = roomy.stackHeight - 2 * (roomy.artworkTop - NowPlayingMetrics.minimumArtworkMargin)
        let minimumMargins = NowPlayingMetrics(paneWidth: 390, height: heightAtMinimumMargins)
        let tighterGaps = NowPlayingMetrics(paneWidth: 390, height: heightAtMinimumMargins - 16)
        let smallerCover = NowPlayingMetrics(paneWidth: 390, height: heightAtMinimumMargins - 48)

        XCTAssertEqual(minimumMargins.artworkTop, NowPlayingMetrics.minimumArtworkMargin, accuracy: 0.001)
        XCTAssertEqual(minimumMargins.groupGap, roomy.groupGap, accuracy: 0.001)
        XCTAssertEqual(tighterGaps.groupGap, roomy.groupGap - 8, accuracy: 0.001)
        XCTAssertEqual(tighterGaps.artwork, roomy.artwork, accuracy: 0.001)
        XCTAssertEqual(smallerCover.groupGap, 12)
        XCTAssertLessThan(smallerCover.artwork, roomy.artwork)
    }

    func testNowPlayingArtworkCentersBetweenTheVisibleGrabberAndTitle() {
        let grabberClearance: CGFloat = 25
        let heights: [CGFloat] = [500, 740]
        for height in heights {
            let metrics = NowPlayingMetrics(paneWidth: 390, height: height, artworkTopExtension: grabberClearance)
            let topMargin = metrics.artworkTop + grabberClearance
            let bottomMargin = metrics.artworkAreaHeight - metrics.artworkTop - metrics.artwork
            XCTAssertEqual(topMargin, bottomMargin, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(topMargin, NowPlayingMetrics.minimumArtworkMargin)
        }
    }

    func testNowPlayingAccentKeepsContrastAndFallsBackForGreyOrBlackArtwork() {
        let saturated: [ArtworkPalette.RGB] = [
            .init(red: 0.08, green: 0.13, blue: 0.92),
            .init(red: 0.2, green: 0.97, blue: 0.45),
            .init(red: 0.95, green: 0.08, blue: 0.24),
        ]
        let neutral: [ArtworkPalette.RGB] = [
            .init(red: 0.58, green: 0.57, blue: 0.58),
            .init(red: 0.15, green: 0.02, blue: 0.01),
        ]

        func contrastRatio(_ color: ArtworkPalette.RGB, against background: Double) -> Double {
            let luminance = 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
            return (max(luminance, background) + 0.05) / (min(luminance, background) + 0.05)
        }

        for dark in [false, true] {
            let limit = dark ? 1 - NowPlayingAccentContrast.darkWashOpacity : NowPlayingAccentContrast.lightWashOpacity
            let background = NowPlayingAccentContrast.linear(limit)
            let fallback = NowPlayingAccentContrast.resolve([], dark: dark)
            XCTAssertEqual(NowPlayingAccentContrast.resolve(neutral, dark: dark), fallback)
            for (increasedContrast, minimumRatio) in [(false, 2.19), (true, 3.09)] {
                for swatch in saturated {
                    let color = NowPlayingAccentContrast.resolve(
                        [swatch], dark: dark, increasedContrast: increasedContrast
                    )
                    XCTAssertGreaterThanOrEqual(contrastRatio(color, against: background), minimumRatio)
                    XCTAssertNotEqual(color, fallback)
                }
            }

            let dominant = ArtworkPalette.RGB(red: 0.92, green: 0.35, blue: 0.12)
            let nearby = ArtworkPalette.RGB(red: 0.88, green: 0.42, blue: 0.16)
            let distant = ArtworkPalette.RGB(red: 0.10, green: 0.72, blue: 0.90)
            XCTAssertEqual(
                NowPlayingAccentContrast.resolve([dominant, nearby, distant], dark: dark),
                NowPlayingAccentContrast.resolve([distant], dark: dark)
            )

            let opposite = NowPlayingAccentContrast.resolve([dominant, nearby], dark: dark)
            XCTAssertGreaterThan(opposite.blue, opposite.red)
            XCTAssertNotEqual(opposite, fallback)
        }

        let darkBlue = ArtworkPalette.RGB(red: 0.10, green: 0.25, blue: 0.85)
        let standardBlue = NowPlayingAccentContrast.resolve([darkBlue], dark: true, increasedContrast: false)
        let highContrastBlue = NowPlayingAccentContrast.resolve([darkBlue], dark: true, increasedContrast: true)
        let darkBackground = NowPlayingAccentContrast.linear(1 - NowPlayingAccentContrast.darkWashOpacity)
        XCTAssertEqual(contrastRatio(standardBlue, against: darkBackground), 2.2, accuracy: 0.02)
        XCTAssertEqual(contrastRatio(highContrastBlue, against: darkBackground), 3.1, accuracy: 0.02)
        XCTAssertGreaterThan(
            0.2126 * highContrastBlue.red + 0.7152 * highContrastBlue.green + 0.0722 * highContrastBlue.blue,
            0.2126 * standardBlue.red + 0.7152 * standardBlue.green + 0.0722 * standardBlue.blue
        )

        let sourceLab = NowPlayingAccentContrast.toOklab(
            NowPlayingAccentContrast.linear(darkBlue.red),
            NowPlayingAccentContrast.linear(darkBlue.green),
            NowPlayingAccentContrast.linear(darkBlue.blue)
        )
        let resolvedLab = NowPlayingAccentContrast.toOklab(standardBlue.red, standardBlue.green, standardBlue.blue)
        let sourceHue = atan2(sourceLab.b, sourceLab.a)
        let resolvedHue = atan2(resolvedLab.b, resolvedLab.a)
        let hueDelta = abs(atan2(sin(resolvedHue - sourceHue), cos(resolvedHue - sourceHue)))
        XCTAssertLessThan(hueDelta, 0.02)

        let brightYellow = ArtworkPalette.RGB(red: 0.95, green: 0.90, blue: 0.25)
        let unchangedDark = NowPlayingAccentContrast.resolve([brightYellow], dark: true, increasedContrast: true)
        XCTAssertEqual(unchangedDark.red, NowPlayingAccentContrast.linear(brightYellow.red), accuracy: 1e-12)
        XCTAssertEqual(unchangedDark.green, NowPlayingAccentContrast.linear(brightYellow.green), accuracy: 1e-12)
        XCTAssertEqual(unchangedDark.blue, NowPlayingAccentContrast.linear(brightYellow.blue), accuracy: 1e-12)

        let deepNavy = ArtworkPalette.RGB(red: 0.08, green: 0.12, blue: 0.40)
        let unchangedLight = NowPlayingAccentContrast.resolve([deepNavy], dark: false, increasedContrast: true)
        XCTAssertEqual(unchangedLight.red, NowPlayingAccentContrast.linear(deepNavy.red), accuracy: 1e-12)
        XCTAssertEqual(unchangedLight.green, NowPlayingAccentContrast.linear(deepNavy.green), accuracy: 1e-12)
        XCTAssertEqual(unchangedLight.blue, NowPlayingAccentContrast.linear(deepNavy.blue), accuracy: 1e-12)
    }

    func testVisualizerDominantColorTracksLivePhaseAndEnergy() {
        let batteryStart = VisualizerMetalRenderer.dominantColor(
            style: .battery, variant: 0, time: 0, level: 0.4, bass: 0.2, barEnergy: 0, accent: .blue
        )
        let batteryLater = VisualizerMetalRenderer.dominantColor(
            style: .battery, variant: 0, time: 10, level: 0.4, bass: 0.2, barEnergy: 0, accent: .blue
        )
        let batteryVariant = VisualizerMetalRenderer.dominantColor(
            style: .battery, variant: 2, time: 0, level: 0.4, bass: 0.2, barEnergy: 0, accent: .blue
        )
        XCTAssertNotEqual(batteryStart, batteryLater)
        XCTAssertNotEqual(batteryStart, batteryVariant)

        let barsQuiet = VisualizerMetalRenderer.dominantColor(
            style: .bars, variant: 0, time: 0, level: 0.1, bass: 0.1, barEnergy: 0.1, accent: .pink
        )
        let barsLoud = VisualizerMetalRenderer.dominantColor(
            style: .bars, variant: 0, time: 0, level: 0.9, bass: 0.8, barEnergy: 0.95, accent: .pink
        )
        XCTAssertGreaterThan(
            barsLoud.red + barsLoud.green + barsLoud.blue, barsQuiet.red + barsQuiet.green + barsQuiet.blue)

        let wavesQuiet = VisualizerMetalRenderer.dominantColor(
            style: .waves, variant: 0, time: 0, level: 0.1, bass: 0.0, barEnergy: 0, accent: .blue
        )
        let wavesLoud = VisualizerMetalRenderer.dominantColor(
            style: .waves, variant: 0, time: 0, level: 0.95, bass: 0.9, barEnergy: 0, accent: .blue
        )
        XCTAssertGreaterThan(
            wavesLoud.red + wavesLoud.green + wavesLoud.blue, wavesQuiet.red + wavesQuiet.green + wavesQuiet.blue)
    }

    func testArtistBackdropFramePansLongestEdgeWithoutFaceAndZoomsTowardFace() {
        let viewport = CGSize(width: 390, height: 844)
        let landscape = CGSize(width: 1920, height: 1080)

        let start = ArtistBackdropFrame.compute(
            imageSize: landscape, viewport: viewport, focalPoint: nil, time: 0, reduceMotion: false
        )
        let quarter = ArtistBackdropFrame.compute(
            imageSize: landscape, viewport: viewport, focalPoint: nil, time: 12, reduceMotion: false
        )
        XCTAssertEqual(start.scale, 1, accuracy: 0.001)
        XCTAssertEqual(start.offset.width, 0, accuracy: 0.001)
        XCTAssertLessThan(quarter.offset.width, 0)
        XCTAssertGreaterThan(quarter.nameOffsetX, 0)

        let faceStart = ArtistBackdropFrame.compute(
            imageSize: landscape, viewport: viewport, focalPoint: CGPoint(x: 0.5, y: 0.3), time: 0, reduceMotion: false
        )
        let facePeak = ArtistBackdropFrame.compute(
            imageSize: landscape, viewport: viewport, focalPoint: CGPoint(x: 0.5, y: 0.3), time: 24, reduceMotion: false
        )
        let faceStatic = ArtistBackdropFrame.compute(
            imageSize: landscape, viewport: viewport, focalPoint: CGPoint(x: 0.5, y: 0.3), time: 24, reduceMotion: true
        )
        XCTAssertGreaterThan(facePeak.scale, faceStart.scale)
        XCTAssertEqual(facePeak.scaleAnchor, CGPoint(x: 0.5, y: 0.3))
        XCTAssertEqual(faceStatic.scale, 1, accuracy: 0.001)
        XCTAssertEqual(faceStatic.nameOffsetX, 0, accuracy: 0.001)
        XCTAssertGreaterThan(faceStart.nameY, viewport.height * 0.5)
    }

    func testArtistNameLayoutScalesByMeasuredWidthAndTraversesFullWord() {
        let viewport = CGSize(width: 402, height: 874)

        let passionPit = ArtistNameLayout.compute(name: "Passion Pit", viewport: viewport, reduceMotion: false)
        XCTAssertEqual(passionPit.lines, ["Passion", "Pit"])
        XCTAssertGreaterThan(passionPit.maxLineWidth, viewport.width * 1.2)
        XCTAssertLessThan(passionPit.maxLineWidth, viewport.width * 1.8)
        let leadingAtPeak = viewport.width / 2 - passionPit.maxLineWidth / 2 + passionPit.driftAmplitude
        let trailingAtTrough = viewport.width / 2 + passionPit.maxLineWidth / 2 - passionPit.driftAmplitude
        XCTAssertGreaterThanOrEqual(leadingAtPeak, 0)
        XCTAssertLessThanOrEqual(trailingAtTrough, viewport.width)
        XCTAssertLessThan(passionPit.lineSpacing, 0)

        let billie = ArtistNameLayout.compute(name: "Billie Eilish", viewport: viewport, reduceMotion: false)
        XCTAssertEqual(billie.lines, ["Billie", "Eilish"])
        XCTAssertLessThan(billie.lineSpacing, 0)

        let shortName = ArtistNameLayout.compute(name: "M83", viewport: viewport, reduceMotion: false)
        XCTAssertLessThanOrEqual(shortName.fontSize, ArtistNameLayout.maximumFontSizeCap)

        let longName = ArtistNameLayout.compute(name: "Supercalifragi", viewport: viewport, reduceMotion: false)
        XCTAssertGreaterThanOrEqual(longName.fontSize, ArtistNameLayout.minimumFontSize)

        let reduced = ArtistNameLayout.compute(name: "Passion Pit", viewport: viewport, reduceMotion: true)
        XCTAssertEqual(reduced.driftAmplitude, 0)
        XCTAssertLessThanOrEqual(reduced.maxLineWidth, viewport.width)

        let namePeakSpeed = passionPit.driftAmplitude * (.pi / ArtistBackdropFrame.sweepDuration)
        XCTAssertLessThanOrEqual(namePeakSpeed, ArtistBackdropFrame.maxPanSpeed(for: viewport) + 0.01)
    }

    func testArtistBackdropFrameMultiFacePanSpeedCapAndMirroredExtension() {
        let viewport = CGSize(width: 402, height: 874)
        let wide = CGSize(width: 1920, height: 1080)
        let maxSpeed = ArtistBackdropFrame.maxPanSpeed(for: viewport)

        func verifyCoverageAndSpeed(
            imageSize: CGSize,
            faces: [ArtistDetectedFace],
            allowsMirroredBottomExtension: Bool
        ) -> [ArtistBackdropFrame] {
            let steps = 48
            let dt = ArtistBackdropFrame.sweepDuration / Double(steps)
            var frames: [ArtistBackdropFrame] = []
            for step in 0...steps {
                let frame = ArtistBackdropFrame.compute(
                    imageSize: imageSize,
                    viewport: viewport,
                    faces: faces,
                    time: Double(step) * dt,
                    reduceMotion: false,
                    allowsMirroredBottomExtension: allowsMirroredBottomExtension
                )
                frames.append(frame)

                let x0 = (viewport.width - frame.baseSize.width) / 2
                let y0 = (viewport.height - frame.baseSize.height) / 2
                let anchorX = x0 + frame.scaleAnchor.x * frame.baseSize.width
                let anchorY = y0 + frame.scaleAnchor.y * frame.baseSize.height
                let left = anchorX - frame.scaleAnchor.x * frame.baseSize.width * frame.scale + frame.offset.width
                let top = anchorY - frame.scaleAnchor.y * frame.baseSize.height * frame.scale + frame.offset.height
                let right = left + frame.baseSize.width * frame.scale
                let bottom = top + frame.baseSize.height * frame.scale

                XCTAssertLessThanOrEqual(left, 0.5)
                XCTAssertGreaterThanOrEqual(right, viewport.width - 0.5)
                XCTAssertLessThanOrEqual(top, 0.5)
                if allowsMirroredBottomExtension {
                    XCTAssertGreaterThanOrEqual(
                        bottom, viewport.height * ArtistBackdropFrame.mirroredSeamMinYFraction - 0.5
                    )
                    let mirroredBottom = bottom + frame.baseSize.height * frame.scale
                    XCTAssertGreaterThanOrEqual(mirroredBottom, viewport.height - 0.5)
                } else {
                    XCTAssertGreaterThanOrEqual(bottom, viewport.height - 0.5)
                }
            }

            for index in 1..<frames.count {
                let prev = frames[index - 1]
                let curr = frames[index]
                let speed = hypot(curr.offset.width - prev.offset.width, curr.offset.height - prev.offset.height) / dt
                XCTAssertLessThanOrEqual(speed, maxSpeed + 0.5)
            }
            return frames
        }

        let twoFaces = [
            ArtistDetectedFace(center: CGPoint(x: 0.42, y: 0.36), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.56, y: 0.36), area: 0.06),
        ]
        let twoFaceFrames = verifyCoverageAndSpeed(
            imageSize: wide, faces: twoFaces, allowsMirroredBottomExtension: true
        )
        XCTAssertEqual(twoFaceFrames.first?.scale, ArtistBackdropFrame.multiFaceScale)
        XCTAssertEqual(twoFaceFrames.last?.scale, ArtistBackdropFrame.multiFaceScale)
        XCTAssertGreaterThan(
            abs((twoFaceFrames.last?.offset.width ?? 0) - (twoFaceFrames.first?.offset.width ?? 0)), 100
        )
        let firstFaceFrame = twoFaceFrames.first!
        let scaledW = firstFaceFrame.baseSize.width * firstFaceFrame.scale
        let originX = (viewport.width - scaledW) / 2
        let firstFaceScreenX = originX + twoFaces[0].center.x * scaledW + firstFaceFrame.offset.width
        let lastFaceFrame = twoFaceFrames.last!
        let lastFaceScreenX = originX + twoFaces[1].center.x * scaledW + lastFaceFrame.offset.width
        XCTAssertEqual(firstFaceScreenX, viewport.width * 0.5, accuracy: 2)
        XCTAssertEqual(lastFaceScreenX, viewport.width * 0.5, accuracy: 2)

        let closeFaces = [
            ArtistDetectedFace(center: CGPoint(x: 0.47, y: 0.35), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.53, y: 0.37), area: 0.06),
        ]
        let closeStart = ArtistBackdropFrame.compute(
            imageSize: wide,
            viewport: viewport,
            faces: closeFaces,
            time: 0,
            reduceMotion: false,
            allowsMirroredBottomExtension: true
        )
        let closePeak = ArtistBackdropFrame.compute(
            imageSize: wide,
            viewport: viewport,
            faces: closeFaces,
            time: ArtistBackdropFrame.sweepDuration,
            reduceMotion: false,
            allowsMirroredBottomExtension: true
        )
        XCTAssertEqual(closeStart.scale, 1, accuracy: 0.001)
        XCTAssertGreaterThan(closePeak.scale, 1.2)

        let threeFacesFitting = [
            ArtistDetectedFace(center: CGPoint(x: 0.43, y: 0.35), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.50, y: 0.34), area: 0.08),
            ArtistDetectedFace(center: CGPoint(x: 0.57, y: 0.36), area: 0.06),
        ]
        let threeFitFrames = verifyCoverageAndSpeed(
            imageSize: wide, faces: threeFacesFitting, allowsMirroredBottomExtension: true
        )
        let threeFirstX =
            originX + threeFacesFitting[0].center.x * scaledW + threeFitFrames.first!.offset.width
        let threeLastX =
            originX + threeFacesFitting[2].center.x * scaledW + threeFitFrames.last!.offset.width
        XCTAssertEqual(threeFirstX, viewport.width * 0.5, accuracy: 2)
        XCTAssertEqual(threeLastX, viewport.width * 0.5, accuracy: 2)

        let chvrches = [
            ArtistDetectedFace(center: CGPoint(x: 0.30, y: 0.35), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.50, y: 0.32), area: 0.08),
            ArtistDetectedFace(center: CGPoint(x: 0.72, y: 0.36), area: 0.06),
        ]
        _ = verifyCoverageAndSpeed(imageSize: wide, faces: chvrches, allowsMirroredBottomExtension: true)

        let arcadeFire = [
            ArtistDetectedFace(center: CGPoint(x: 0.12, y: 0.38), area: 0.03),
            ArtistDetectedFace(center: CGPoint(x: 0.25, y: 0.36), area: 0.04),
            ArtistDetectedFace(center: CGPoint(x: 0.38, y: 0.34), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.50, y: 0.33), area: 0.07),
            ArtistDetectedFace(center: CGPoint(x: 0.62, y: 0.35), area: 0.05),
            ArtistDetectedFace(center: CGPoint(x: 0.76, y: 0.37), area: 0.04),
            ArtistDetectedFace(center: CGPoint(x: 0.89, y: 0.39), area: 0.03),
        ]
        _ = verifyCoverageAndSpeed(imageSize: wide, faces: arcadeFire, allowsMirroredBottomExtension: true)

        let metric = [
            ArtistDetectedFace(center: CGPoint(x: 0.36, y: 0.28), area: 0.05),
            ArtistDetectedFace(center: CGPoint(x: 0.60, y: 0.30), area: 0.05),
            ArtistDetectedFace(center: CGPoint(x: 0.42, y: 0.58), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.64, y: 0.56), area: 0.05),
        ]
        _ = verifyCoverageAndSpeed(imageSize: wide, faces: metric, allowsMirroredBottomExtension: true)

        let lowFace = [ArtistDetectedFace(center: CGPoint(x: 0.5, y: 0.82), area: 0.08)]
        let lifted = ArtistBackdropFrame.compute(
            imageSize: wide,
            viewport: viewport,
            faces: lowFace,
            time: 0,
            reduceMotion: false,
            allowsMirroredBottomExtension: true
        )
        let unlifted = ArtistBackdropFrame.compute(
            imageSize: wide,
            viewport: viewport,
            faces: lowFace,
            time: 0,
            reduceMotion: false,
            allowsMirroredBottomExtension: false
        )
        XCTAssertLessThan(lifted.offset.height, unlifted.offset.height)
        _ = verifyCoverageAndSpeed(imageSize: wide, faces: lowFace, allowsMirroredBottomExtension: true)
        _ = verifyCoverageAndSpeed(imageSize: wide, faces: lowFace, allowsMirroredBottomExtension: false)
        _ = verifyCoverageAndSpeed(imageSize: wide, faces: [], allowsMirroredBottomExtension: false)
    }

    func testArtistBackdropFrameStartFaceOffsetVariesWhereMultiFacePanStarts() {
        let viewport = CGSize(width: 402, height: 874)
        let wide = CGSize(width: 1920, height: 1080)
        let faces = [
            ArtistDetectedFace(center: CGPoint(x: 0.30, y: 0.35), area: 0.06),
            ArtistDetectedFace(center: CGPoint(x: 0.50, y: 0.32), area: 0.08),
            ArtistDetectedFace(center: CGPoint(x: 0.72, y: 0.36), area: 0.06),
        ]
        func frame(at time: TimeInterval, startFaceOffset: Int) -> ArtistBackdropFrame {
            ArtistBackdropFrame.compute(
                imageSize: wide,
                viewport: viewport,
                faces: faces,
                time: time,
                reduceMotion: false,
                startFaceOffset: startFaceOffset
            )
        }
        let defaultStart = ArtistBackdropFrame.compute(
            imageSize: wide, viewport: viewport, faces: faces, time: 0, reduceMotion: false
        )

        XCTAssertEqual(frame(at: 0, startFaceOffset: 0), defaultStart)
        XCTAssertEqual(frame(at: 0, startFaceOffset: faces.count), defaultStart)
        let startXs = Set((0..<faces.count).map { frame(at: 0, startFaceOffset: $0).offset.width })
        XCTAssertEqual(startXs.count, faces.count)

        let steps = 48
        let dt = ArtistBackdropFrame.sweepDuration / Double(steps)
        let maxSpeed = ArtistBackdropFrame.maxPanSpeed(for: viewport)
        for offset in 0..<faces.count {
            for step in 1...steps {
                let previous = frame(at: Double(step - 1) * dt, startFaceOffset: offset).offset
                let current = frame(at: Double(step) * dt, startFaceOffset: offset).offset
                let speed = hypot(current.width - previous.width, current.height - previous.height) / dt
                XCTAssertLessThanOrEqual(speed, maxSpeed + 0.5)
            }
        }
    }

    func testArtistBackdropAdvanceGuardsSingleFaceAndFreshSlides() {
        let sweep = ArtistBackdropFrame.sweepDuration
        XCTAssertNil(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: false,
                cacheKey: "photo-2",
                faceCount: 1,
                currentFaceOffset: 0,
                startedAt: sweep,
                time: sweep,
                advanceRequestedKey: nil
            )
        )
        XCTAssertNil(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: false,
                cacheKey: "photo-2",
                faceCount: 1,
                currentFaceOffset: 0,
                startedAt: 0,
                time: sweep,
                advanceRequestedKey: nil
            )
        )
        XCTAssertNil(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: false,
                cacheKey: "photo-0",
                faceCount: 0,
                currentFaceOffset: 0,
                startedAt: 0,
                time: sweep,
                advanceRequestedKey: nil
            )
        )
        XCTAssertNil(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: true,
                cacheKey: "photo-1",
                faceCount: 1,
                currentFaceOffset: 0,
                startedAt: 0,
                time: sweep,
                advanceRequestedKey: "photo-1"
            )
        )
        XCTAssertNil(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: false,
                cacheKey: "group-2",
                faceCount: 3,
                currentFaceOffset: 0,
                startedAt: sweep,
                time: sweep + 0.02,
                advanceRequestedKey: nil
            )
        )
        XCTAssertEqual(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: true,
                cacheKey: "photo-1",
                faceCount: 1,
                currentFaceOffset: 0,
                startedAt: 0,
                time: sweep,
                advanceRequestedKey: nil
            ),
            .nextSlide(cacheKey: "photo-1")
        )
        XCTAssertEqual(
            NowPlayingArtistBackdropAdvance.action(
                hasNextSlide: false,
                cacheKey: "group-1",
                faceCount: 3,
                currentFaceOffset: 1,
                startedAt: 0,
                time: sweep,
                advanceRequestedKey: nil,
                randomStep: { $0.upperBound - 1 }
            ),
            .replayFace(startFaceOffset: 3)
        )
    }

    @MainActor
    func testArtistPhotoFocusDetectsDuplicateFingerprints() {
        let first = Data(repeating: 120, count: 64)
        let nearMatch = Data(repeating: 123, count: 64)
        let distinct = Data(repeating: 200, count: 64)

        XCTAssertTrue(ArtistPhotoFocus.isDuplicateFingerprint(first, nearMatch))
        XCTAssertFalse(ArtistPhotoFocus.isDuplicateFingerprint(first, distinct))
        XCTAssertFalse(ArtistPhotoFocus.isDuplicateFingerprint(Data(), Data()))
    }

    func testNowPlayingMetricsFoldCapsuleSlotsIntoOverflowAsTheColumnNarrows() {
        let wide = NowPlayingMetrics(paneWidth: 520, height: 900)
        let narrow = NowPlayingMetrics(paneWidth: 300, height: 900)
        let smallPhone = NowPlayingMetrics(paneWidth: 375, height: 667)

        XCTAssertEqual(wide.capsuleSlotCapacity, 3)
        XCTAssertEqual(smallPhone.capsuleSlotCapacity, 3)
        XCTAssertGreaterThan(wide.capsuleSlotCapacity, narrow.capsuleSlotCapacity)
        XCTAssertGreaterThanOrEqual(narrow.capsuleSlotCapacity, 0)
    }

    func testNowPlayingLayoutIsWideWheneverTwoPanesFitAcrossTheWindow() {
        let window = CGSize(width: 1100, height: 612)
        XCTAssertTrue(NowPlayingMetrics.isWide(paneWidth: window.width))
        XCTAssertTrue(NowPlayingMetrics.isWide(paneWidth: 820))
        XCTAssertFalse(NowPlayingMetrics.isWide(paneWidth: 600))
        let mac = NowPlayingMetrics.wide(in: window)
        XCTAssertLessThan(mac.artwork, mac.column)
        XCTAssertGreaterThanOrEqual(mac.controlsWidth, NowPlayingMetrics.minimumPaneWidth)
    }

    func testSmartMixIconFallsBackForOlderSymbolSets() {
        XCTAssertEqual(
            EnsembleDesign.Icon.smartMixIconName(modernSymbolSetAvailable: false),
            "sparkles"
        )
        XCTAssertEqual(
            EnsembleDesign.Icon.smartMixIconName(modernSymbolSetAvailable: true),
            "circle.dotted.and.circle"
        )
    }

    func testAccentPaletteUsesFixedValues() {
        let expected: [AppAccentColor: (Double, Double, Double)] = [
            .purple: (0xAA, 0x43, 0xB8),
            .blue: (0x04, 0x78, 0xE2),
            .pink: (0xEE, 0x2F, 0x5D),
            .red: (0xDC, 0x3E, 0x3D),
            .orange: (0xEC, 0x69, 0x22),
            .yellow: (0xEA, 0xBB, 0x02),
            .green: (0x20, 0xB5, 0x4B),
        ]
        XCTAssertEqual(Set(expected.keys), Set(AppAccentColor.allCases))
        for (accent, value) in expected {
            XCTAssertEqual(accent.color, Color(red: value.0 / 255, green: value.1 / 255, blue: value.2 / 255))
        }
    }

    func testMediaHeaderArtworkIdentityIsSourceScopedAndTracksFallbackRelinking() throws {
        let path = "/library/metadata/shared/thumb"
        let firstHeader = MediaHeaderData(
            title: "Playlist",
            metadataLine: "",
            artworkPath: path,
            sourceKey: "plex:account-a:server:library",
            ratingKey: "shared"
        )
        let secondHeader = MediaHeaderData(
            title: "Playlist",
            metadataLine: "",
            artworkPath: path,
            sourceKey: "plex:account-b:server:library",
            ratingKey: "shared"
        )
        let firstPrimary = try XCTUnwrap(makeMediaHeaderArtworkRequest(
            headerData: firstHeader,
            mediaType: .playlist
        ))
        let secondPrimary = try XCTUnwrap(makeMediaHeaderArtworkRequest(
            headerData: secondHeader,
            mediaType: .playlist
        ))
        XCTAssertNotEqual(firstPrimary.stableBlurCacheKey, secondPrimary.stableBlurCacheKey)

        func fallbackDescriptor(sourceKey: String?) -> ArtworkRequest {
            ArtworkRequest(
                path: path,
                sourceKey: sourceKey,
                ratingKey: "album-1",
                fallbackPath: nil,
                fallbackRatingKey: nil,
                identity: nil,
                fallbackIdentity: nil,
                tier: .hero,
                priority: .high
            )
        }

        XCTAssertNotEqual(
            mediaHeaderArtworkLoadIdentity(
                primary: firstPrimary,
                fallback: fallbackDescriptor(sourceKey: firstHeader.sourceKey)
            ),
            mediaHeaderArtworkLoadIdentity(
                primary: firstPrimary,
                fallback: fallbackDescriptor(sourceKey: secondHeader.sourceKey)
            )
        )
    }

    func testMediaHeaderBlurCacheKeyUsesResolvedFallbackIdentity() {
        let primary = ArtworkRequest(
            path: "/playlists/playlist-1/composite",
            sourceKey: "plex:account:server",
            ratingKey: "playlist-1",
            fallbackPath: nil,
            fallbackRatingKey: nil,
            identity: nil,
            fallbackIdentity: nil,
            tier: .hero,
            priority: .high
        )
        let fallback = ArtworkRequest(
            path: "https://example.com/album/{w}x{h}.jpg",
            sourceKey: "appleMusic:device:system:library",
            ratingKey: "album-1",
            fallbackPath: nil,
            fallbackRatingKey: nil,
            identity: nil,
            fallbackIdentity: nil,
            tier: .hero,
            priority: .high
        )

        XCTAssertNil(mediaHeaderBlurCacheKey(
            resolvedBlurCacheKey: nil,
            requests: [primary, fallback]
        ))
        XCTAssertEqual(
            mediaHeaderBlurCacheKey(
                resolvedBlurCacheKey: fallback.stableBlurCacheKey,
                requests: [primary, fallback]
            ),
            fallback.stableBlurCacheKey
        )
    }

    func testPlaylistHeaderUsesPersistedFallbackWhenCompositeIsMissing() throws {
        let sourceKey = "appleMusic:device:system:library"
        let fallbackPath = "https://example.com/album/{w}x{h}.jpg"
        let playlist = Playlist(
            id: "playlist-1",
            key: "playlist-1",
            title: "Sleepy Ambient",
            fallbackArtworkPath: fallbackPath,
            fallbackArtworkRatingKey: "album-1",
            fallbackArtworkSourceCompositeKey: sourceKey,
            sourceCompositeKey: sourceKey
        )

        let request = try XCTUnwrap(makePlaylistHeaderFallbackArtworkRequest(
            playlist: playlist,
            track: nil,
            fallbackSourceKey: nil
        ))

        XCTAssertEqual(request.path, fallbackPath)
        XCTAssertEqual(request.ratingKey, "album-1")
        XCTAssertEqual(request.sourceKey, sourceKey)
        XCTAssertEqual(request.identity?.kind, .album)
        XCTAssertEqual(request.identity?.ratingKey, "album-1")
        XCTAssertEqual(request.identity?.sourceCompositeKey, sourceKey)
    }

    func testPlaylistHeaderStillFallsBackToLoadedTrackArtwork() throws {
        let artworkPath = "/library/metadata/album-1/thumb"
        let track = Track(
            id: "track-1",
            key: "track-1",
            title: "Track",
            albumRatingKey: "album-1",
            thumbPath: artworkPath,
            fallbackThumbPath: artworkPath,
            sourceCompositeKey: "plex:account:server:library"
        )

        let request = try XCTUnwrap(makePlaylistHeaderFallbackArtworkRequest(
            playlist: nil,
            track: track,
            fallbackSourceKey: nil
        ))

        XCTAssertEqual(request.path, artworkPath)
        XCTAssertEqual(request.ratingKey, "track-1")
        XCTAssertEqual(request.fallbackPath, artworkPath)
        XCTAssertEqual(request.fallbackRatingKey, "album-1")
        XCTAssertEqual(request.fallbackIdentity?.kind, .album)
        XCTAssertEqual(request.fallbackIdentity?.ratingKey, "album-1")
        XCTAssertEqual(request.fallbackIdentity?.sourceCompositeKey, "plex:account:server:library")
    }

    @MainActor
    func testTrackArtworkThumbnailLoaderUsesResolverLocalFallback() async throws {
        let localArtworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: localArtworkURL) }

        let missingArtworkURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("png")
        let artworkLoader = RecordingArtworkLoader(url: missingArtworkURL, localURL: localArtworkURL)
        let track = Track(
            id: "track-1",
            key: "/library/metadata/track-1",
            title: "Track One",
            thumbPath: "/library/metadata/track-1/thumb",
            fallbackThumbPath: "/library/metadata/album-1/thumb",
            fallbackRatingKey: "album-1",
            sourceCompositeKey: "plex:server:library"
        )

        let image = await TrackArtworkThumbnailLoader.image(
            for: track,
            artworkLoader: artworkLoader,
            isCurrent: { true }
        )

        XCTAssertNotNil(image)
        let localRequests = await artworkLoader.localRequests
        XCTAssertEqual(localRequests.count, 1)
        XCTAssertEqual(localRequests.first?.minimumPixelDimension, ArtworkSize.thumbnail.requestPixelDimension)
        XCTAssertEqual(localRequests.first?.allowStaleIdentity, true)
    }

    /// A redraw of the shown track before its thumbnail arrives keeps that
    /// load (the queue cell used to drop it); moving to another track drops it.
    @MainActor
    func testTrackCellArtworkKeepsLoadAcrossRedrawAndDropsItForAnotherTrack() async throws {
        let imageURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let image = try XCTUnwrap(makePlatformImage(from: imageURL))
        func track(_ id: String) -> Track {
            Track(id: id, key: "/library/metadata/\(id)", title: id, thumbPath: "/library/metadata/\(id)/thumb", sourceCompositeKey: "plex:server:library")
        }

        for movesToAnotherTrack in [false, true] {
            let loader = GatedArtworkLoader(url: imageURL, image: image)
            let artwork = TrackCellArtwork()
            var received: [PlatformImage?] = []
            let deadline = Date().addingTimeInterval(2)
            artwork.show(track("a"), artworkLoader: loader) { received.append($0) }
            while await loader.requestedPaths.isEmpty, Date() < deadline { await Task.yield() }
            // The first load is now waiting on the loader.
            artwork.show(track(movesToAnotherTrack ? "b" : "a"), artworkLoader: loader) { received.append($0) }

            let expectedRequests = movesToAnotherTrack ? 2 : 1
            while await loader.requestedPaths.count < expectedRequests, Date() < deadline { await Task.yield() }
            await loader.releaseAll()
            while received.compactMap({ $0 }).isEmpty, Date() < deadline { await Task.yield() }
            for _ in 0..<20 { await Task.yield() }

            let delivered = received.compactMap { $0 }
            XCTAssertEqual(delivered.count, 1, "moves to another track: \(movesToAnotherTrack)")
            let requested = await loader.requestedPaths
            XCTAssertEqual(requested.count, expectedRequests)
            XCTAssertEqual(requested.last, "/library/metadata/\(movesToAnotherTrack ? "b" : "a")/thumb")
        }
    }

    func testArtworkPreBlurUsesVisibleArtworkSchedulerByDefault() async throws {
        let artworkURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: artworkURL) }
        let image = try XCTUnwrap(makePlatformImage(from: artworkURL))
        let scheduler = await MainActor.run { RecordingForegroundWorkScheduler() }

        let artworkLoader = RecordingArtworkLoader(url: nil)
        let blurredImage = await artworkLoader.blurredImage(
            for: image,
            cacheKey: "test-visible-blur-\(UUID().uuidString)",
            scheduler: scheduler
        )

        XCTAssertNotNil(blurredImage)
        let waitCalls = await scheduler.waitCalls
        XCTAssertEqual(waitCalls.map(\.kind), [.visibleArtworkRetry])
        XCTAssertEqual(waitCalls.map(\.policy), [.immediate])
    }

    func testChordLineSegmentsPreserveManualReturnsBeforeWrapping() {
        let line = LyricsLine(
            timestamp: 12,
            text: "First lyric line\nsecond physical lyric line",
            chords: [
                ParsedChord(symbol: "C", column: 0, offsetFromLyricStart: 0),
                ParsedChord(symbol: "G", column: 6, offsetFromLyricStart: 6)
            ]
        )

        let rows = ChordLineSegments.rows(for: line, maxColumns: 80)

        XCTAssertEqual(rows, [
            ChordLineSegments.Row(chords: "C     G", lyric: "First lyric line"),
            ChordLineSegments.Row(chords: "", lyric: "second physical lyric line")
        ])
    }

    func testChordLineSegmentWhitespaceOnlyLyricIsPlaceholderEligible() {
        let row = ChordLineSegments.Row(chords: "C", lyric: "   ")

        XCTAssertTrue(row.hasVisibleChords)
        XCTAssertFalse(row.hasVisibleLyric)
    }

    func testMediaDragPayloadPreservesTrackIdentity() throws {
        let track = Track(
            id: "track-1",
            key: "/library/metadata/track-1",
            title: "Track One",
            sourceCompositeKey: "server/library"
        )

        let payload = MediaDragPayload.track(track)

        XCTAssertEqual(payload.items.count, 1)
        XCTAssertEqual(payload.items[0].kind, .track)
        XCTAssertEqual(payload.items[0].id, "track-1")
        XCTAssertEqual(payload.items[0].sourceKey, "server/library")
        XCTAssertNil(payload.items[0].isSmartPlaylist)
    }

    func testMediaDragPayloadProviderRoundTripsPlaylist() async throws {
        let playlist = Playlist(
            id: "playlist-1",
            key: "/playlists/playlist-1",
            title: "Road",
            isSmart: false,
            sourceCompositeKey: "server/library"
        )
        let expected = MediaDragPayload.playlist(playlist)
        let provider = expected.itemProvider()

        let decoded = await MediaDragPayload.load(from: [provider])

        XCTAssertEqual(decoded, expected)
    }

    func testMediaDragPayloadProviderAdvertisesCustomAndJSONTypes() {
        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        let provider = MediaDragPayload.track(track).itemProvider()

        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(MediaDragPayload.typeIdentifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.json.identifier))
        XCTAssertTrue(MediaDragPayload.canLoad(from: [provider]))
    }

    func testMediaDragPayloadProviderAdvertisesAudioFileRepresentation() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp3")
        try Data("audio".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        let provider = MediaDragPayload.track(track).itemProvider(
            externalFileProvider: { tempURL }
        )

        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier))

        let loadedData: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url {
                    // NSItemProvider deletes this temporary file when the callback returns.
                    continuation.resume(with: Result { try Data(contentsOf: url) })
                } else {
                    continuation.resume(throwing: CocoaError(.fileNoSuchFile))
                }
            }
        }

        XCTAssertEqual(loadedData, Data("audio".utf8))
    }

    func testTrackItemProviderDefaultsExtensionlessExportNameToMP3() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try Data("audio".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            artistName: "Artist",
            trackNumber: 5
        )
        let provider = MediaDragPayload.trackItemProvider(
            for: track,
            externalFileProvider: { tempURL }
        )

        XCTAssertEqual(provider.suggestedName, "05. Track - Artist")
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType(filenameExtension: "mp3")!.identifier))
        let decoded = await MediaDragPayload.load(from: [provider])
        XCTAssertEqual(decoded, MediaDragPayload.track(track))
    }

    func testTrackItemProviderKeepsLocalFileExtensionInSuggestedName() {
        let localFilePath = NSTemporaryDirectory() + "lossless_\(UUID().uuidString).FLAC"
        FileManager.default.createFile(atPath: localFilePath, contents: Data("audio".utf8))
        defer { try? FileManager.default.removeItem(atPath: localFilePath) }

        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Lossless",
            artistName: "Artist",
            localFilePath: localFilePath,
            downloadedQuality: "original"
        )

        let provider = MediaDragPayload.trackItemProvider(for: track)

        XCTAssertEqual(provider.suggestedName, "Lossless - Artist")
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType(filenameExtension: "flac")!.identifier))
        XCTAssertTrue(MediaDragPayload.canLoad(from: [provider]))
    }

    func testMediaDragPayloadLoadsJSONFallback() async throws {
        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        let expected = MediaDragPayload.track(track)
        let encoded = try XCTUnwrap(expected.encodedData())
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: UTType.json.identifier,
            visibility: .all
        ) { completion in
            completion(encoded, nil)
            return nil
        }

        let decoded = await MediaDragPayload.load(from: [provider])

        XCTAssertEqual(decoded, expected)
    }

    #if os(macOS)
    func testMediaDragPayloadPasteboardItemExposesJSONFallbackWithoutStringFallback() throws {
        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        let expected = MediaDragPayload.track(track)
        let item = try XCTUnwrap(MediaDragPayload.track(track).pasteboardItem())
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        pasteboard.clearContents()

        XCTAssertTrue(item.types.contains(NSPasteboard.PasteboardType(MediaDragPayload.typeIdentifier)))
        XCTAssertTrue(item.types.contains(NSPasteboard.PasteboardType(UTType.json.identifier)))
        XCTAssertFalse(item.types.contains(.string))
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertTrue(MediaDragPayload.canLoad(from: pasteboard))
        XCTAssertEqual(MediaDragPayload.load(from: pasteboard), expected)
    }

    func testMediaDragPayloadFilePromiseWriterKeepsPayloadAndPromisesFile() throws {
        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        let expected = MediaDragPayload.track(track)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp3")
        try Data("audio".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writer = try XCTUnwrap(expected.filePromisePasteboardWriter(
            fallbackFileURL: tempURL,
            promisedFileName: "Track.mp3",
            fileTypeIdentifier: UTType(filenameExtension: "mp3")?.identifier ?? UTType.audio.identifier
        ))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        let types = writer.writableTypes(for: pasteboard)
        let customType = NSPasteboard.PasteboardType(MediaDragPayload.typeIdentifier)
        let promiseContentType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")
        let promisedFileNameType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-name")
        let promisedSuggestedFileNameType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-suggested-file-name")

        XCTAssertTrue(types.contains(customType))
        XCTAssertTrue(types.contains(NSPasteboard.PasteboardType(UTType.json.identifier)))
        XCTAssertTrue(types.contains(promiseContentType))
        XCTAssertFalse(types.contains(.string))
        XCTAssertTrue(
            [promisedFileNameType, promisedSuggestedFileNameType].contains { type in
                writer.pasteboardPropertyList(forType: type) as? String == "Track.mp3"
            }
        )

        let data = try XCTUnwrap(writer.pasteboardPropertyList(forType: customType) as? Data)
        let decoded = try JSONDecoder().decode(MediaDragPayload.self, from: data)
        XCTAssertEqual(decoded, expected)

        let jsonData = try XCTUnwrap(writer.pasteboardPropertyList(forType: NSPasteboard.PasteboardType(UTType.json.identifier)) as? Data)
        let jsonDecoded = try JSONDecoder().decode(MediaDragPayload.self, from: jsonData)
        XCTAssertEqual(jsonDecoded, expected)
    }

    @MainActor
    func testMacSidebarPlaylistDropRegistryTargetsAndDisablesRows() {
        let registry = MacSidebarPlaylistDropRegistry.shared
        let acceptableID = UUID()
        let duplicateID = UUID()
        let payload = MediaDragPayload.track(Track(id: "track", key: "/tracks/1", title: "Track"))
        var acceptableTargeted = false
        var duplicateDisabled = false
        var didDrop = false
        defer {
            registry.endDragging()
            registry.remove(id: acceptableID)
            registry.remove(id: duplicateID)
        }

        registry.update(
            id: acceptableID,
            frame: NSRect(x: 0, y: 0, width: 100, height: 40),
            canAccept: { _ in true },
            onTargetedChange: { acceptableTargeted = $0 },
            onDisabledChange: { _ in },
            onDrop: { _ in
                didDrop = true
                return true
            }
        )
        registry.update(
            id: duplicateID,
            frame: NSRect(x: 0, y: 50, width: 100, height: 40),
            canAccept: { _ in false },
            onTargetedChange: { _ in XCTFail("Duplicate target should not highlight") },
            onDisabledChange: { duplicateDisabled = $0 },
            onDrop: { _ in
                XCTFail("Duplicate target should not receive a drop")
                return false
            }
        )

        registry.beginDragging(payload)
        XCTAssertTrue(duplicateDisabled)

        registry.updateTarget(at: NSPoint(x: 20, y: 20))
        XCTAssertTrue(acceptableTargeted)
        XCTAssertTrue(registry.performDrop(at: NSPoint(x: 20, y: 20)))
        XCTAssertTrue(didDrop)

        registry.updateTarget(at: NSPoint(x: 20, y: 60))
        XCTAssertFalse(acceptableTargeted)
        XCTAssertFalse(registry.performDrop(at: NSPoint(x: 20, y: 60)))
    }

    func testMacTrailingSwipeSlotsUseAppKitOrdering() {
        let configured: [TrackSwipeAction?] = [.favoriteToggle, .addToPlaylist]

        XCTAssertEqual(
            MacNativeTrackTableView.appKitRowActionSlots(for: configured, edge: .leading),
            [.favoriteToggle, .addToPlaylist]
        )
        XCTAssertEqual(
            MacNativeTrackTableView.appKitRowActionSlots(for: configured, edge: .trailing),
            [.addToPlaylist, .favoriteToggle]
        )
    }

    @MainActor
    func testMacTrackRowDefersMutationCandidatesUntilMenuOpens() {
        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            sourceCompositeKey: "plex:account:server:library"
        )
        var candidateLookups = 0
        let dependencies = DependencyContainer()
        let configuration = NativeTrackListConfiguration(
            showArtwork: false,
            rowHeight: 48,
            interactionModel: TrackRowInteractionModel(
                onPlayNext: { _ in },
                mutationCandidates: { track in
                    candidateLookups += 1
                    return [track]
                }
            )
        )
        let coordinator = MacNativeTrackTableView.Coordinator(
            state: TrackListChange.State(
                rows: TrackListRows(sections: [NativeTrackListSection(id: "all", title: "", tracks: [track])]),
                rowState: TrackListChange.RowState(configuration: configuration, isOffline: false, displayRatingsRevision: 0)
            ),
            configuration: configuration,
            tableHeaderContent: nil,
            tableFooterContent: nil,
            artworkLoader: dependencies.artworkLoader,
            shareService: dependencies.shareService,
            toastCenter: dependencies.toastCenter,
            trackAvailabilityResolver: dependencies.trackAvailabilityResolver,
            settingsManager: dependencies.settingsManager,
            onRemoveFromPlaylist: nil,
            onTrackTap: { _, _, _ in }
        )

        XCTAssertNotNil(coordinator.tableView(NSTableView(), viewFor: nil, row: 0))
        XCTAssertEqual(candidateLookups, 0)
        XCTAssertNotNil(coordinator.contextMenu(forRow: 0))
        XCTAssertEqual(candidateLookups, 1)
    }

    #endif

    func testRootChromeLayoutUsesRootViewportWhenIPadSidebarIsNotVisible() {
        let transientDetailLayout = RootChromeLayout(
            frame: CGRect(x: 140, y: 0, width: 416, height: 800),
            bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 0),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 556, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: transientDetailLayout,
            rootFallback: rootFallback,
            sidebarRegistration: .hidden,
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved, rootFallback)
    }

    func testRootChromeLayoutInfersContentViewportWhenSidebarVisibilityIsUnknown() {
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 556, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: CGRect(x: 184, y: 0, width: 372, height: 800),
                bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 0),
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .absent,
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, CGRect(x: 184, y: 0, width: 372, height: 800))
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    func testRootChromeLayoutUsesContentViewportWhenIPadSidebarOverlaysDetail() {
        let overlayDetailLayout = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 556, height: 800),
            bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 0),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 556, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: overlayDetailLayout,
            rootFallback: rootFallback,
            sidebarRegistration: .visible(frame: CGRect(x: 0, y: 0, width: 184, height: 800)),
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, CGRect(x: 184, y: 0, width: 372, height: 800))
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    func testRootChromeLayoutUsesVisibleSidebarFallbackWidthWhenFrameIsUnavailable() {
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 900, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: rootFallback.frame,
                bottomPadding: rootFallback.bottomPadding,
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .visible(fallbackWidth: 260),
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, CGRect(x: 260, y: 0, width: 640, height: 800))
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    func testRootChromeLayoutUsesRootFallbackWhenSidebarIsHidden() {
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 900, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: CGRect(x: 300, y: 0, width: 600, height: 800),
                bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 20),
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .hidden,
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, rootFallback.frame)
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    func testRootChromeLayoutIgnoresResolvedLayoutWhenSidebarIsVisible() {
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 900, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: rootFallback.frame,
                bottomPadding: rootFallback.bottomPadding,
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .visible(fallbackWidth: 260),
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, CGRect(x: 260, y: 0, width: 640, height: 800))
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    func testRootChromeLayoutIgnoresTransientDetailFrameWhenSidebarFrameIsUnavailable() {
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 900, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: CGRect(x: 180, y: 0, width: 720, height: 760),
                bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 20),
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .visible(fallbackWidth: 260),
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, CGRect(x: 260, y: 0, width: 640, height: 800))
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    func testRootSidebarChromeRegistrationFreezesEqualPriorityFrameDuringSameRootSize() {
        let current = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 184, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.inferredPriority
        )
        let pushedFrame = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 220, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.inferredPriority
        )

        let stabilized = RootSidebarChromeRegistration.stabilized(
            current: current,
            next: pushedFrame,
            rootSizeChanged: false
        )

        XCTAssertEqual(stabilized, current)
    }

    func testRootSidebarChromeRegistrationKeepsCurrentWhenPreferenceIsAbsent() {
        let current = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 184, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.measuredPriority
        )

        let stabilized = RootSidebarChromeRegistration.stabilized(
            current: current,
            next: .absent,
            rootSizeChanged: false
        )

        XCTAssertEqual(stabilized, current)
    }

    func testRootSidebarChromeRegistrationAcceptsMeasuredSidebarOverInferredFrame() {
        let inferred = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 220, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.inferredPriority
        )
        let measured = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 184, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.measuredPriority
        )

        let stabilized = RootSidebarChromeRegistration.stabilized(
            current: inferred,
            next: measured,
            rootSizeChanged: false
        )

        XCTAssertEqual(stabilized, measured)
    }

    func testRootSidebarChromeRegistrationAcceptsFrameAfterRootSizeChange() {
        let current = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 184, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.inferredPriority
        )
        let rotated = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 260, height: 556),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.inferredPriority
        )

        let stabilized = RootSidebarChromeRegistration.stabilized(
            current: current,
            next: rotated,
            rootSizeChanged: true
        )

        XCTAssertEqual(stabilized, rotated)
    }

    func testRootSidebarChromeRegistrationClearsWhenSidebarIsHidden() {
        let current = RootSidebarChromeRegistration.visible(
            frame: CGRect(x: 0, y: 0, width: 184, height: 800),
            fallbackWidth: 260,
            priority: RootSidebarChromeRegistration.measuredPriority
        )

        let stabilized = RootSidebarChromeRegistration.stabilized(
            current: current,
            next: .hidden,
            rootSizeChanged: false
        )

        XCTAssertEqual(stabilized, .hidden)
    }

    func testRootChromeLayoutIgnoresIPadDetailFrameChangesWhenSidebarIsStable() {
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 556, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )
        let sidebarFrame = CGRect(x: 0, y: 0, width: 184, height: 800)

        let rootResolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: rootFallback.frame,
                bottomPadding: rootFallback.bottomPadding,
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .visible(frame: sidebarFrame),
            rootBounds: rootFallback.frame
        )
        let pushedResolved = RootChromeLayoutResolver.resolvePadLayout(
            from: RootChromeLayout(
                frame: CGRect(x: 128, y: 0, width: 428, height: 760),
                bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 20),
                horizontalOffset: 0,
                showsMiniPlayer: true
            ),
            rootFallback: rootFallback,
            sidebarRegistration: .visible(frame: sidebarFrame),
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(rootResolved, pushedResolved)
    }

    func testRootChromeLayoutUsesDetailSpanWhenIPadSidebarIsAdjacent() {
        let detailLayout = RootChromeLayout(
            frame: CGRect(x: 184, y: 0, width: 372, height: 556),
            bottomPadding: TrackListLayoutMetrics.detailMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )
        let rootFallback = RootChromeLayout(
            frame: CGRect(x: 0, y: 0, width: 556, height: 800),
            bottomPadding: TrackListLayoutMetrics.rootMiniPlayerBottomLift(safeAreaBottom: 20),
            horizontalOffset: 0,
            showsMiniPlayer: true
        )

        let resolved = RootChromeLayoutResolver.resolvePadLayout(
            from: detailLayout,
            rootFallback: rootFallback,
            sidebarRegistration: .visible(frame: CGRect(x: 0, y: 0, width: 184, height: 800)),
            rootBounds: rootFallback.frame
        )

        XCTAssertEqual(resolved.frame, CGRect(x: 184, y: 0, width: 372, height: 800))
        XCTAssertEqual(resolved.bottomPadding, rootFallback.bottomPadding)
        XCTAssertEqual(resolved.horizontalOffset, 0)
        XCTAssertTrue(resolved.showsMiniPlayer)
    }

    @MainActor
    func testSongsNativeRowsTrackFlatOrderAndIgnorePhaseAndGenreOnlyChanges() {
        let first = Track(id: "a", key: "/a", title: "Alpha", sourceCompositeKey: "plex:account:server:library")
        let second = Track(id: "b", key: "/b", title: "Beta", sourceCompositeKey: "plex:account:server:library")
        let sections = [LibraryViewModel.TrackSection(letter: "A", tracks: [first]),
                        LibraryViewModel.TrackSection(letter: "B", tracks: [second])]
        let initial = TrackBrowseSnapshot(tracks: [first, second], sections: sections,
                                          availableGenres: [], phase: .idle, isShowingStaleSnapshot: false)
        let reordered = TrackBrowseSnapshot(tracks: [second, first], sections: sections,
                                            availableGenres: [], phase: .idle, isShowingStaleSnapshot: false)
        for sortOption in [TrackSortOption.title, .duration] {
            let rows = SongsView.nativeTrackSections(from: initial, sortOption: sortOption)
            let reorderedRows = SongsView.nativeTrackSections(from: reordered, sortOption: sortOption)
            XCTAssertEqual(rows == reorderedRows, sortOption == .title)
            XCTAssertEqual(SongsView.nativeTrackSections(
                from: initial.updating(availableGenres: ["Rock"], phase: .refreshing), sortOption: sortOption
            ), rows)
        }
        XCTAssertEqual(SongsView.nativeTrackSections(from: reordered, sortOption: .duration).flatMap(\.tracks).map(\.id), ["b", "a"])
    }

    func testTrackListRowsKeepGlobalIndexesAcrossSupplementaryRows() {
        let firstTrack = Track(id: "track-1", key: "/tracks/1", title: "Track 1")
        let secondTrack = Track(id: "track-2", key: "/tracks/2", title: "Track 2")
        let thirdTrack = Track(id: "track-3", key: "/tracks/3", title: "Track 3")
        let trackRows = TrackListRows(sections: [
            NativeTrackListSection(id: "disc-1", title: "Disc 1", tracks: [firstTrack, secondTrack]),
            NativeTrackListSection(id: "disc-2", title: "Disc 2", tracks: [thirdTrack])
        ])

        let rows = trackRows.flattened(hasHeader: true, hasFooter: true, bottomContentInset: 18)

        XCTAssertEqual(rows, [
            .header,
            .section(id: "disc-1", title: "Disc 1"),
            .track(section: 0, row: 0),
            .track(section: 0, row: 1),
            .section(id: "disc-2", title: "Disc 2"),
            .track(section: 1, row: 0),
            .footer,
            .bottomSpacer(18)
        ])
        XCTAssertEqual(trackRows.track(section: 1, row: 0)?.index, 2)
        XCTAssertEqual(trackRows.track(section: 1, row: 0)?.track, thirdTrack)
        XCTAssertNil(trackRows.track(section: 1, row: 1))
        XCTAssertTrue(trackRows.position(ofTrackID: thirdTrack.playbackIdentity)! == (1, 0))
    }

    func testScrollIndexCompactTrailingPaddingDoesNotOverlapViewportEdge() {
        XCTAssertGreaterThanOrEqual(EnsembleScaffold.ScrollIndex.compactTrailingPadding, 0)
    }

    func testScrollIndexHitStripStaysClearOfTrailingRowActions() {
        XCTAssertLessThanOrEqual(EnsembleScaffold.ScrollIndex.hitTargetWidth, 14)
    }

    func testScrollIndexMapsLetterCentersToContainingSlot() {
        let letterHeight = EnsembleScaffold.ScrollIndex.letterHeight
        let letterSpacing = EnsembleScaffold.ScrollIndex.letterSpacing
        let verticalPadding = EnsembleScaffold.ScrollIndex.verticalPadding
        let slotHeight = letterHeight + letterSpacing

        for index in 0..<26 {
            let centerY = verticalPadding + (CGFloat(index) * slotHeight) + (letterHeight / 2)
            XCTAssertEqual(
                ScrollIndex.letterIndex(
                    for: centerY,
                    letterCount: 26,
                    letterHeight: letterHeight,
                    letterSpacing: letterSpacing,
                    verticalPadding: verticalPadding
                ),
                index
            )
        }
    }

    func testTrackRowInteractionModelResolvesRecentPlaylistAndFavoriteState() {
        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            artistName: "Artist",
            albumName: "Album",
            rating: 4,
            sourceCompositeKey: "plex:account:server:lib"
        )

        let model = TrackRowInteractionModel(
            onPlayNext: { _ in },
            onAddToRecentPlaylist: { _ in },
            onSetRating: { _, _ in },
            trackRating: { $0.id == "track-1" ? .favorite : .unrated },
            canAddToRecentPlaylist: { $0.id == "track-1" },
            recentPlaylistTitle: "Global Road Trip",
            recentPlaylistTitleForTrack: { _ in "Source Road Trip" }
        )

        let resolved = model.resolve(for: track)

        XCTAssertNotNil(resolved.onPlayNext)
        XCTAssertNotNil(resolved.onAddToRecentPlaylist)
        XCTAssertNotNil(resolved.onToggleFavorite)
        XCTAssertEqual(resolved.recentPlaylistTitle, "Source Road Trip")
        XCTAssertTrue(resolved.isFavorited)
        XCTAssertTrue(resolved.hasContextMenu)
    }

    func testTrackRowInteractionModelCheapStateMatchesResolvedActions() {
        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            rating: 4,
            sourceCompositeKey: "plex:account:server:lib"
        )

        let model = TrackRowInteractionModel(
            onPlayNext: { _ in },
            onAddToRecentPlaylist: { _ in },
            trackRating: { $0.id == "track-1" ? .favorite : .unrated },
            canAddToRecentPlaylist: { $0.id == "track-1" },
            recentPlaylistTitle: "Road Trip"
        )

        let resolved = model.resolve(for: track)

        XCTAssertEqual(model.isFavorited(track), resolved.isFavorited)
        XCTAssertEqual(model.hasContextMenu(for: track), resolved.hasContextMenu)
        XCTAssertTrue(TrackActionPresentation.isSupported(.playNext, resolvedActions: resolved))
        XCTAssertFalse(TrackActionPresentation.isSupported(.favoriteToggle, resolvedActions: resolved))
    }

    func testTrackRowInteractionModelSuppressesUnavailableRecentPlaylistAction() {
        let track = Track(
            id: "track-2",
            key: "/tracks/2",
            title: "Track",
            artistName: "Artist",
            albumName: "Album",
            rating: 0,
            sourceCompositeKey: "plex:account:server:lib"
        )

        let model = TrackRowInteractionModel(
            onAddToRecentPlaylist: { _ in },
            canAddToRecentPlaylist: { _ in false },
            recentPlaylistTitle: "Road Trip"
        )

        let resolved = model.resolve(for: track)

        XCTAssertNil(resolved.onAddToRecentPlaylist)
        XCTAssertNil(resolved.recentPlaylistTitle)
        XCTAssertFalse(resolved.isFavorited)
    }

    func testTrackRowInteractionModelCallbacksReceiveSourceScopedTrack() async {
        let subscriberTrack = Track(
            id: "7551",
            key: "/tracks/7551",
            title: "Techno Jeep",
            sourceCompositeKey: "plex:subscriber:server:music"
        )
        let freeAccountTrack = Track(
            id: "7551",
            key: "/tracks/7551",
            title: "Techno Jeep",
            sourceCompositeKey: "plex:free:server:music"
        )
        var toggledIdentities: [String] = []
        let toggled = expectation(description: "Both ratings change")
        toggled.expectedFulfillmentCount = 2

        let model = TrackRowInteractionModel(
            onSetRating: { track, _ in
                toggledIdentities.append(track.sourceScopedID)
                toggled.fulfill()
            },
            trackRating: { $0.sourceScopedID == freeAccountTrack.sourceScopedID ? .favorite : .unrated }
        )

        let subscriberActions = model.resolve(for: subscriberTrack)
        let freeAccountActions = model.resolve(for: freeAccountTrack)
        subscriberActions.onToggleFavorite?()
        freeAccountActions.onToggleFavorite?()
        await fulfillment(of: [toggled], timeout: 5)

        XCTAssertFalse(subscriberActions.isFavorited)
        XCTAssertTrue(freeAccountActions.isFavorited)
        XCTAssertEqual(Set(toggledIdentities), [
            subscriberTrack.sourceScopedID,
            freeAccountTrack.sourceScopedID
        ])
        XCTAssertEqual(toggledIdentities.count, 2)
    }

    func testMergedTrackFollowUpActionsSelectSourceAndOfferAllOnlyForHide() {
        let first = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            sourceCompositeKey: "plex:account:server:library-1"
        )
        let second = Track(
            id: "track-2",
            key: "/tracks/2",
            title: "Track",
            sourceCompositeKey: "plex:account:server:library-2"
        )
        var selections: [(title: String, includesAll: Bool)] = []
        let model = TrackRowInteractionModel(
            onAddToPlaylist: { _ in },
            onToggleHidden: { _ in },
            mutationCandidates: { _ in [first, second] },
            onSelectMutationSource: { title, _, allAction, _ in
                selections.append((title, allAction != nil))
            }
        )

        let resolved = model.resolve(for: first)
        resolved.onAddToPlaylist?()
        resolved.onToggleHidden?()

        XCTAssertEqual(selections.map(\.title), ["Add Song to Playlist", "Hide Song"])
        XCTAssertEqual(selections.map(\.includesAll), [false, true])
    }

    @MainActor
    func testNativeTrackListToolbarTracksHeaderLayoutAndOnlyPublishesVisibilityChanges() {
        let state = CollapsingToolbarScrollState()
        func update(headerBottom: CGFloat, visibleTop: CGFloat) {
            state.update(header: CGRect(x: 0, y: 0, width: 400, height: headerBottom), visibleTop: visibleTop)
        }

        update(headerBottom: 0, visibleTop: 300)
        XCTAssertFalse(state.isTitleVisible)
        update(headerBottom: 300.5, visibleTop: 300)
        XCTAssertFalse(state.isTitleVisible)
        update(headerBottom: 300.5, visibleTop: 300.5)
        XCTAssertTrue(state.isTitleVisible)
        update(headerBottom: 345, visibleTop: 300.5)
        XCTAssertFalse(state.isTitleVisible)

        withObservationTracking {
            _ = state.isTitleVisible
        } onChange: {
            XCTFail("Scrolling and remeasuring on the same side of the header must not publish a change")
        }
        update(headerBottom: 345, visibleTop: 120)
        update(headerBottom: 165, visibleTop: 164.5)
    }

    func testTrackListChangeReloadsOnStructureAndRedrawsOnDetailsOrRowState() {
        let source = "plex:subscriber:server:music"
        let a = Track(id: "a", key: "/tracks/a", title: "A", sourceCompositeKey: source)
        let b = Track(id: "b", key: "/tracks/b", title: "B", sourceCompositeKey: source)
        let renamedA = Track(id: "a", key: "/tracks/a", title: "A (Live)", sourceCompositeKey: source)
        let downloadedA = Track(id: "a", key: "/tracks/a", title: "A", localFilePath: "/tmp/a.flac", sourceCompositeKey: source)
        let otherAccountA = Track(id: "a", key: "/tracks/a", title: "A", sourceCompositeKey: "plex:free:server:music")
        let tracks = [a, b]

        func state(
            _ sections: [NativeTrackListSection],
            revision: UInt64? = nil,
            hasHeader: Bool = false,
            headerRevision: String? = nil,
            bottomSpacer: CGFloat = 0,
            currentTrackId: String? = nil,
            isOffline: Bool = false,
            ratingsRevision: UInt64 = 0
        ) -> TrackListChange.State {
            TrackListChange.State(
                rows: TrackListRows(sections: sections),
                contentRevision: revision,
                hasHeader: hasHeader,
                headerRevision: headerRevision,
                bottomSpacer: bottomSpacer,
                rowState: TrackListChange.RowState(
                    configuration: NativeTrackListConfiguration(currentTrackId: currentTrackId),
                    isOffline: isOffline,
                    displayRatingsRevision: ratingsRevision
                )
            )
        }
        func one(_ tracks: [Track], title: String = "") -> [NativeTrackListSection] {
            [NativeTrackListSection(id: "all", title: title, tracks: tracks)]
        }

        let base = state(one(tracks))
        let cases: [(String, TrackListChange.State, TrackListChange)] = [
            ("shared storage", state(one(tracks)), .none),
            ("equal copy", state(one([a, b].map { $0 })), .none),
            ("renamed track", state(one([renamedA, b])), .reconfigureVisibleRows),
            ("download finished", state(one([downloadedA, b])), .reconfigureVisibleRows),
            ("same id from another account", state(one([otherAccountA, b])), .reload),
            ("reordered", state(one([b, a])), .reload),
            ("removed", state(one([a])), .reload),
            ("section title", state(one(tracks, title: "A")), .reload),
            ("split into sections", state([
                NativeTrackListSection(id: "all", title: "", tracks: [a]),
                NativeTrackListSection(id: "more", title: "", tracks: [b])
            ]), .reload),
            ("header added", state(one(tracks), hasHeader: true), .reload),
            ("bottom spacer", state(one(tracks), bottomSpacer: 20), .reload),
            ("current track", state(one(tracks), currentTrackId: a.playbackIdentity), .reconfigureVisibleRows),
            ("offline", state(one(tracks), isOffline: true), .reconfigureVisibleRows),
            ("ratings revision", state(one(tracks), ratingsRevision: 1), .reconfigureVisibleRows)
        ]
        for (name, new, expected) in cases {
            XCTAssertEqual(TrackListChange.between(base, new), expected, name)
        }

        let withHeader = state(one(tracks), hasHeader: true)
        let artworkLoaded = state(one(tracks), hasHeader: true, headerRevision: "loaded")
        XCTAssertEqual(TrackListChange.between(withHeader, artworkLoaded), .none)

        // An unchanged revision skips the track comparison; a new one compares.
        let revised = state(one(tracks), revision: 1)
        XCTAssertEqual(TrackListChange.between(revised, state(one([renamedA, b]), revision: 1)), .none)
        XCTAssertEqual(TrackListChange.between(revised, state(one([renamedA, b]), revision: 2)), .reconfigureVisibleRows)
        XCTAssertEqual(TrackListChange.between(revised, state(one(tracks), revision: 2)), .none)
    }

    func testMediaMenuCatalogTrackLibraryContextIncludesBaseAndEditingActions() {
        let sections = MediaMenuCatalog.sections(
            for: .track,
            context: .library,
            availability: .full
        )

        XCTAssertEqual(sections.ids, [.playback, .playlist, .navigation, .sharing, .management])
        XCTAssertEqual(sections.actions(in: .playback), [.startTrackRadio, .shuffleFromTrack, .playNext, .playLast])
        XCTAssertEqual(sections.actions(in: .playlist), [.addToLibrary, .addToPlaylist, .addToRecentPlaylist, .favorite])
        XCTAssertEqual(sections.actions(in: .navigation), [.goToAlbum, .goToArtist])
        XCTAssertEqual(sections.actions(in: .sharing), [.shareEnsembleLink, .shareLink, .shareAudioFile])
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .editMetadata, .toggleHidden, .deleteTrack])
        XCTAssertEqual(sections.role(for: .deleteTrack), .destructive)
    }

    func testMediaMenuCatalogTrackMiniPlayerAddsTransportWithoutEditing() {
        let sections = MediaMenuCatalog.sections(
            for: .track,
            context: .miniPlayer,
            availability: .full
        )

        XCTAssertEqual(sections.actions(in: .transport), [.toggleShuffle, .repeatAll, .repeatOne])
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .toggleHidden])
        XCTAssertEqual(sections.role(for: .deleteTrack), nil)
    }

    func testTrackRowInteractionModelAddsOnlyCatalogAppleMusicTracksToLibrary() {
        let source = MusicSourceIdentifier.appleMusic.compositeKey
        let catalog = Track(id: "song", key: "apple-catalog", title: "Song", sourceCompositeKey: source)
        let library = Track(id: "library-song", key: "apple-library:song", title: "Song", sourceCompositeKey: source)
        let model = TrackRowInteractionModel(onAddToLibrary: { _ in })

        XCTAssertNotNil(model.resolve(for: catalog).onAddToLibrary)
        XCTAssertNil(model.resolve(for: library).onAddToLibrary)
    }

    func testTrackRowInteractionModelHidesAcceptedLibraryAdd() {
        let source = MusicSourceIdentifier.appleMusic.compositeKey
        let track = Track(id: "song", key: "apple-catalog", title: "Song", sourceCompositeKey: source)
        var canAdd = true
        let model = TrackRowInteractionModel(
            onAddToLibrary: { _ in },
            canAddToLibrary: { _ in canAdd }
        )

        XCTAssertNotNil(model.resolve(for: track).onAddToLibrary)
        canAdd = false
        XCTAssertNil(model.resolve(for: track).onAddToLibrary)
    }

    func testTrackRowInteractionModelUsesNormalizedAppleMusicActionAvailability() {
        let track = Track(
            id: "apple-song",
            key: "apple-library:apple-song",
            title: "Song",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let model = TrackRowInteractionModel(
            onSetRating: { _, _ in },
            onEditMetadata: { _ in },
            onDeleteTrack: { _ in },
            trackRating: { _ in .favorite }
        )

        let resolved = model.resolve(for: track)

        XCTAssertNotNil(resolved.onToggleFavorite)
        XCTAssertNotNil(resolved.onEditMetadata)
        XCTAssertNotNil(resolved.onDeleteTrack)
        XCTAssertFalse(resolved.favoriteAvailability.isAvailable)
        XCTAssertFalse(resolved.editMetadataAvailability.isAvailable)
        XCTAssertFalse(resolved.deleteAvailability.isAvailable)
        XCTAssertTrue(model.hasContextMenu(for: track))
    }

    @MainActor func testRatingButtonsToggleAndFollowSourceSupport() async throws {
        func plex(_ id: String, rating: Int) -> Track {
            Track(id: id, key: "/tracks/\(id)", title: "Song", rating: rating, sourceCompositeKey: "plex:account:server:lib")
        }
        func apple(isFavorite: Bool) -> Track {
            Track(
                id: "apple",
                key: "apple-library:apple",
                title: "Song",
                favoriteState: isFavorite,
                sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
            )
        }
        var changes: [String] = []
        var picker: (title: String, copies: [String], choose: (Track) -> Void)?
        func control(_ copies: [Track]) throws -> MediaRatingControl {
            let model = TrackRowInteractionModel(
                onSetRating: { changes.append("\($0.id) \($1.rawValue)") },
                mutationCandidates: { _ in copies },
                onSelectMutationSource: { title, copies, _, choose in picker = (title, copies.map(\.id), choose) }
            )
            return try XCTUnwrap(model.resolve(for: copies[0]).rating)
        }
        func available(_ control: MediaRatingControl) -> [MediaRating] {
            MediaRatingControl.choices.filter { control.availability(for: $0).isAvailable }
        }

        // One copy: the selected button removes the rating, and the other one replaces it.
        let favorite = try control([plex("1", rating: 9)])
        XCTAssertTrue(favorite.keepsMenuOpen)
        XCTAssertEqual(available(favorite), [.favorite, .disliked])
        XCTAssertEqual(favorite.tapped(.favorite).selection, .unrated)
        XCTAssertEqual(favorite.tapped(.disliked).selection, .disliked)
        XCTAssertEqual(favorite.tapped(.disliked).refreshed().selection, .favorite, "A failed save goes back")
        await favorite.tap(.favorite)?.value
        await favorite.tap(.disliked)?.value
        XCTAssertEqual(changes, ["1 unrated", "1 disliked"])
        XCTAssertNil(favorite.tapped(.favorite).tap(.favorite), "A menu that's out of date leaves a 9 alone")

        // An Apple Music favorite stays visible but can't be removed.
        XCTAssertEqual(available(try control([apple(isFavorite: false)])), [.favorite])
        let appleFavorite = try control([apple(isFavorite: true)])
        XCTAssertEqual(appleFavorite.selection, .favorite)
        XCTAssertEqual(available(appleFavorite), [])

        // Copies with different ratings: the picker says so, and changes only the chosen copy.
        let mixed = try control([plex("1", rating: 10), plex("2", rating: 0)])
        XCTAssertFalse(mixed.keepsMenuOpen)
        XCTAssertNil(mixed.tap(.favorite))
        XCTAssertEqual(picker?.title, "Change Favorite")
        XCTAssertEqual(picker?.copies, ["1", "2"])
        mixed.tap(.disliked)
        XCTAssertEqual(picker?.title, "Dislike")
        try control([plex("1", rating: 10), plex("2", rating: 8)]).tap(.favorite)
        XCTAssertEqual(picker?.title, "Remove Favorite")

        // Without a picker, the one copy that can change must do what the button shows.
        changes = []
        picker = nil
        let plexFirst = try control([plex("1", rating: 0), apple(isFavorite: true)])
        await plexFirst.tap(.favorite)?.value
        XCTAssertEqual(changes, ["1 favorite"])
        let appleFirst = try control([apple(isFavorite: true), plex("1", rating: 0)])
        XCTAssertEqual(available(appleFirst), [.disliked])
        XCTAssertNotNil(appleFirst.availability(for: .favorite).reason)
        XCTAssertNil(appleFirst.tap(.favorite))
        XCTAssertNil(picker)
    }

    func testMediaMenuInfoStatsRows() {
        func song(_ id: String, plays: Int, downloaded: Bool) -> Track {
            Track(id: id, key: id, title: id, duration: 200, localFilePath: downloaded ? "/\(id).m4a" : nil, playCount: plays)
        }
        let cases: [(String, MediaItemStats, [String])] = [
            ("song on two sources", .song(copies: [song("a", plays: 3, downloaded: false), song("b", plays: 2, downloaded: true)]),
             ["3:20", "5 plays", "Downloaded"]),
            ("partly downloaded album", .collection(
                songs: [song("a", plays: 1, downloaded: true), song("b", plays: 0, downloaded: false)],
                allCopies: [song("a", plays: 1, downloaded: true), song("b", plays: 0, downloaded: false), song("c", plays: 4, downloaded: false)]
            ), ["2 songs · 6 min", "5 plays", "1 of 2 downloaded"]),
            ("artist", .collection(songs: [song("a", plays: 1, downloaded: false)], allCopies: [song("a", plays: 1, downloaded: false)], albumCount: 1),
             ["1 album, 1 song · 3 min", "1 play"]),
            ("playlist", .collection(songs: [], allCopies: [], countsPlays: false), ["0 songs"]),
            ("unread shared playlist", .songCount(12), ["12 songs"])
        ]
        for (name, stats, expected) in cases {
            let rows = MediaMenuInfo.rows(for: stats).map { [$0.title, $0.subtitle].compactMap { $0 }.joined(separator: " · ") }
            XCTAssertEqual(rows, expected, name)
        }

        // A reload that only reorders the songs must compare equal, or an open menu rebuilds and jumps to its top.
        let lengths: [TimeInterval] = [0.1, 0.2, 0.3, 100.7, 233.456, 61.03]
        let songs = lengths.enumerated().map { Track(id: "\($0)", key: "\($0)", title: "\($0)", duration: $1) }
        XCTAssertNotEqual(lengths.reduce(0, +), lengths.reversed().reduce(0, +))
        XCTAssertEqual(
            MediaItemStats.collection(songs: songs, allCopies: songs),
            MediaItemStats.collection(songs: songs.reversed(), allCopies: songs.reversed())
        )
    }

    func testMediaMenuCatalogRetainsDisabledModelActionAndReason() throws {
        let availability = MusicItemActionAvailability.readOnly(reason: "This playlist is read-only.")
        let sections = MediaMenuCatalog.sections(
            for: .playlist(isSmart: false),
            context: .library,
            availability: MediaMenuAvailability(
                canRename: true,
                itemActions: [.rename: availability]
            )
        )

        let rename = try XCTUnwrap(sections.flatMap(\.actions).first { $0.id == .rename })
        XCTAssertEqual(rename.availability, availability)
        XCTAssertFalse(rename.availability.isAvailable)
        XCTAssertEqual(rename.availability.reason, "This playlist is read-only.")
    }

    func testMediaMenuCatalogRetainsUnavailableAppleUnfavoriteForMiniPlayer() throws {
        let availability = MusicItemActionAvailability.unavailable(
            reason: "Apple Music favorites cannot be removed in Ensemble."
        )
        let sections = MediaMenuCatalog.sections(
            for: .track,
            context: .miniPlayer,
            availability: MediaMenuAvailability(
                canFavorite: true,
                itemActions: [.favorite: availability]
            )
        )
        let renderable = MediaMenuCatalog.renderableSections(
            sections,
            state: MediaMenuState(isFavorited: true),
            handlers: MediaMenuHandlers(favorite: {})
        )

        let favorite = try XCTUnwrap(renderable.flatMap(\.actions).first { $0.id == .favorite })
        XCTAssertEqual(favorite.label(state: MediaMenuState(isFavorited: true))?.title, "Unfavorite")
        XCTAssertEqual(favorite.availability, availability)
    }

    func testMediaMenuCatalogQueueAndHistoryTrackContextsDivergeOnlyForRemoval() {
        let queue = MediaMenuCatalog.sections(
            for: .track,
            context: .queue(canRemove: true),
            availability: .full
        )
        let history = MediaMenuCatalog.sections(
            for: .track,
            context: .history,
            availability: .full
        )

        XCTAssertEqual(queue.actions(in: .destructive), [.removeFromQueue])
        XCTAssertEqual(queue.role(for: .removeFromQueue), .destructive)
        XCTAssertNil(history.first { $0.id == .destructive })
        XCTAssertEqual(queue.actions(in: .playback), history.actions(in: .playback))
        XCTAssertEqual(queue.actions(in: .playlist), history.actions(in: .playlist))
    }

    func testMediaMenuCatalogOffersRemoveFromTheOriginPlaylistBesideQueueRemovalAndNamesIt() throws {
        let origin = MediaMenuAvailability(canRemoveFromOriginPlaylist: true)
        let cases: [(MediaMenuContext, [MediaMenuActionID])] = [
            (.queue(canRemove: true), [.removeFromQueue, .removeFromPlaylist]),
            (.history, [.removeFromPlaylist]),
            (.miniPlayer, [.removeFromPlaylist]),
            (.nowPlayingControls, [.removeFromPlaylist]),
        ]
        for (context, expected) in cases {
            let sections = MediaMenuCatalog.sections(for: .track, context: context, availability: origin)
            XCTAssertEqual(sections.actions(in: .destructive), expected, "\(context)")
            XCTAssertEqual(sections.role(for: .removeFromPlaylist), .destructive)
            // Without a playlist the action is not in the menu at all.
            let without = MediaMenuCatalog.sections(for: .track, context: context, availability: MediaMenuAvailability())
            XCTAssertFalse(without.flatMap(\.actions).contains { $0.id == .removeFromPlaylist }, "\(context)")
        }

        let descriptor = MediaMenuActionDescriptor(.removeFromPlaylist, role: .destructive)
        XCTAssertEqual(
            descriptor.label(state: MediaMenuState(removeFromPlaylistTitle: "Road Trip"))?.title,
            "Remove from \u{201C}Road Trip\u{201D}"
        )
        XCTAssertEqual(descriptor.label(state: MediaMenuState())?.title, "Remove from Playlist")
        XCTAssertEqual(descriptor.accessibilityIdentifier, "menu.removeFromPlaylist")
    }

    func testMediaMenuCatalogPlaylistTrackAddsRemoveFromPlaylist() {
        let sections = MediaMenuCatalog.sections(
            for: .track,
            context: .playlistTrack(canRemove: true),
            availability: .full
        )

        XCTAssertEqual(sections.actions(in: .destructive), [.removeFromPlaylist])
        XCTAssertEqual(sections.role(for: .removeFromPlaylist), .destructive)
        XCTAssertEqual(sections.actions(in: .playback), [.startTrackRadio, .shuffleFromTrack, .playNext, .playLast])
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .editMetadata, .toggleHidden, .deleteTrack])
    }

    func testMediaMenuCatalogAlbumLibraryContextIncludesSharedActions() {
        let sections = MediaMenuCatalog.sections(
            for: .album,
            context: .library,
            availability: .full
        )

        XCTAssertEqual(sections.ids, [.playback, .playlist, .navigation, .sharing, .offline, .management])
        XCTAssertEqual(sections.actions(in: .playback), [.play, .shuffle, .radio, .playNext, .playLast])
        XCTAssertEqual(sections.actions(in: .playlist), [.addToPlaylist, .addToRecentPlaylist])
        XCTAssertEqual(sections.actions(in: .navigation), [.goToArtist])
        XCTAssertEqual(sections.actions(in: .sharing), [.shareEnsembleLink, .shareLink])
        XCTAssertEqual(sections.actions(in: .offline), [.download, .pin])
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .editMetadata, .toggleHidden, .deleteAlbum])
        XCTAssertEqual(sections.role(for: .deleteAlbum), .destructive)
    }

    func testMediaMenuCatalogArtistSearchContextKeepsSafeBaseActionsOnly() {
        let sections = MediaMenuCatalog.sections(
            for: .artist,
            context: .search,
            availability: .full
        )

        XCTAssertEqual(sections.ids, [.playback, .offline, .sharing, .management])
        XCTAssertEqual(sections.actions(in: .playback), [.play, .shuffle, .radio])
        XCTAssertEqual(sections.actions(in: .offline), [.download, .pin])
        XCTAssertEqual(sections.actions(in: .sharing), [.shareEnsembleLink])
        XCTAssertEqual(sections.actions(in: .management), [.toggleHidden])
    }

    func testMediaMenuCatalogSearchPlaylistIsNonDestructive() {
        let sections = MediaMenuCatalog.sections(
            for: .playlist(isSmart: false),
            context: .search,
            availability: .full
        )

        XCTAssertEqual(sections.ids, [.playback, .playlist, .offline, .sharing, .management])
        XCTAssertEqual(sections.actions(in: .playback), [.play, .shuffle, .playNext, .playLast])
        XCTAssertEqual(sections.actions(in: .playlist), [.addToPlaylist])
        XCTAssertEqual(sections.actions(in: .offline), [.download, .pin])
        XCTAssertEqual(sections.actions(in: .sharing), [.shareEnsembleLink])
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .toggleHidden])
    }

    func testMediaMenuCatalogSearchMergedPlaylistIsNonDestructive() {
        let sections = MediaMenuCatalog.sections(
            for: .mergedPlaylist(isSmart: false),
            context: .search,
            availability: .full
        )

        XCTAssertEqual(sections.ids, [.playback, .playlist, .offline, .sharing, .management])
        XCTAssertEqual(sections.actions(in: .playback), [.play, .shuffle, .playNext, .playLast])
        XCTAssertEqual(sections.actions(in: .playlist), [.addToPlaylist])
        XCTAssertEqual(sections.actions(in: .offline), [.download])
        XCTAssertEqual(sections.actions(in: .sharing), [.shareEnsembleLink])
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .toggleHidden])
    }

    func testMediaMenuCatalogRetainsSmartPlaylistManagementActionsAsReadOnly() throws {
        let regular = MediaMenuCatalog.sections(
            for: .playlist(isSmart: false),
            context: .library,
            availability: .full
        )
        let readOnly = MusicItemActionAvailability.readOnly(reason: "Smart playlists are read-only.")
        let smart = MediaMenuCatalog.sections(
            for: .playlist(isSmart: true),
            context: .library,
            availability: MediaMenuAvailability(
                itemActions: [
                    .rename: readOnly,
                    .editPlaylist: readOnly,
                    .deletePlaylist: readOnly
                ]
            )
        )

        XCTAssertEqual(regular.actions(in: .management), [.getInfo, .rename, .editPlaylist, .toggleHidden, .deletePlaylist])
        XCTAssertEqual(regular.role(for: .deletePlaylist), .destructive)
        XCTAssertEqual(smart.actions(in: .management), [.getInfo, .rename, .editPlaylist, .toggleHidden, .deletePlaylist])
        for actionID in [MediaMenuActionID.rename, .editPlaylist, .deletePlaylist] {
            let action = try XCTUnwrap(smart.flatMap(\.actions).first { $0.id == actionID })
            XCTAssertEqual(action.availability, readOnly)
        }
    }

    func testMediaMenuCatalogOmitsSmartPlaylistManagementWithoutHandlers() {
        let sections = MediaMenuCatalog.sections(
            for: .playlist(isSmart: true),
            context: .library,
            availability: .full
        )
        let renderable = MediaMenuCatalog.renderableSections(
            sections,
            state: MediaMenuState(),
            handlers: MediaMenuHandlers(getInfo: {})
        )

        XCTAssertEqual(renderable.actions(in: .management), [.getInfo])
    }

    func testMediaMenuCatalogRetainsMergedSmartManagementActionsAsReadOnly() throws {
        let readOnly = MusicItemActionAvailability.readOnly(reason: "Smart playlists are read-only.")
        let sections = MediaMenuCatalog.sections(
            for: .mergedPlaylist(isSmart: true),
            context: .library,
            availability: MediaMenuAvailability(
                itemActions: [
                    .rename: readOnly,
                    .deletePlaylist: readOnly
                ]
            )
        )

        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .rename, .toggleHidden, .deletePlaylist])
        for actionID in [MediaMenuActionID.rename, .deletePlaylist] {
            let action = try XCTUnwrap(sections.flatMap(\.actions).first { $0.id == actionID })
            XCTAssertEqual(action.availability, readOnly)
        }
    }

    func testDownloadMenuKeepsLocalRemovalAvailableWhenSourceSyncIsUnavailable() {
        let sourceAvailability = MusicItemActionAvailability.unavailable(
            reason: "This source is unavailable."
        )

        XCTAssertEqual(
            resolvedDownloadMenuAvailability(
                isDownloaded: true,
                sourceAvailability: sourceAvailability
            ),
            .available
        )
        XCTAssertEqual(
            resolvedDownloadMenuAvailability(
                isDownloaded: false,
                sourceAvailability: sourceAvailability
            ),
            sourceAvailability
        )
    }

    func testDetailMenuKeepsUnknownDownloadVisibleButUnavailable() {
        let album = Album(id: "legacy", key: "/album/legacy", title: "Legacy")
        let availability = album.actionAvailability(for: .download)

        XCTAssertEqual(
            resolvedDownloadMenuAvailability(
                isDownloaded: false,
                sourceAvailability: availability
            ),
            .unavailable(reason: "This item’s music source is unknown.")
        )
    }

    func testPlaylistDetailEditAvailabilityPreservesModelReasonAndLocalReadiness() {
        let readOnly = MusicItemActionAvailability.readOnly(reason: "Smart playlists are read-only.")
        XCTAssertEqual(
            resolvedPlaylistDetailEditAvailability(
                actionAvailability: readOnly,
                canEditContents: true,
                unavailableReason: "Playlist contents are not available to edit."
            ),
            readOnly
        )
        XCTAssertEqual(
            resolvedPlaylistDetailEditAvailability(
                actionAvailability: .available,
                canEditContents: false,
                unavailableReason: "Playlist contents are not available to edit."
            ),
            .unavailable(reason: "Playlist contents are not available to edit.")
        )
    }

    func testMergedDetailDownloadUsesAnyDownloadableOrDownloadedConstituent() {
        let apple = Playlist(
            id: "apple",
            key: "apple",
            title: "Mix",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let plex = Playlist(
            id: "plex",
            key: "/playlists/plex",
            title: "Mix",
            sourceCompositeKey: "plex:account:server"
        )
        let sourceAvailabilities = [
            apple.actionAvailability(for: .download),
            plex.actionAvailability(for: .download)
        ]

        XCTAssertEqual(
            resolvedMergedDownloadMenuAvailability(
                isAnyDownloaded: false,
                sourceAvailabilities: sourceAvailabilities
            ),
            .available
        )
        XCTAssertEqual(
            resolvedMergedDownloadMenuAvailability(
                isAnyDownloaded: true,
                sourceAvailabilities: [.unavailable(reason: "New downloads are unavailable.")]
            ),
            .available
        )
    }

    func testMediaMenuCatalogPinnedMergedPlaylistAddsUnpinAll() {
        let sections = MediaMenuCatalog.sections(
            for: .mergedPlaylist(isSmart: false),
            context: .pinned,
            availability: .full
        )

        XCTAssertEqual(sections.actions(in: .playback), [.play, .shuffle, .playNext, .playLast])
        XCTAssertEqual(sections.actions(in: .pinning), [.unpinAll])
        XCTAssertEqual(sections.role(for: .unpinAll), .destructive)
        XCTAssertEqual(sections.actions(in: .management), [.getInfo, .rename, .toggleHidden, .deletePlaylist])
    }

    func testTrackActionPresentationUsesSharedFavoriteState() {
        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            sourceCompositeKey: "plex:account:server:library"
        )
        let resolved = TrackRowInteractionModel(
            onPlayNext: { _ in },
            onSetRating: { _, _ in },
            trackRating: { _ in .favorite }
        )
        .resolve(for: track)

        XCTAssertTrue(TrackActionPresentation.isSupported(.playNext, resolvedActions: resolved))
        XCTAssertTrue(TrackActionPresentation.isSupported(.favoriteToggle, resolvedActions: resolved))
        XCTAssertEqual(TrackActionPresentation.title(for: .favoriteToggle, resolvedActions: resolved), "Unfavorite")
        XCTAssertEqual(
            TrackActionPresentation.systemImage(for: .favoriteToggle, resolvedActions: resolved),
            EnsembleDesign.Icon.favoriteRemoveFilled
        )
        XCTAssertEqual(
            TrackActionPresentation.confirmationToast(for: .addToPlaylist, track: track, dedupeNamespace: "test")?.dedupeKey,
            "test-swipe-add-to-playlist-plex:account:server:library||track-1"
        )
    }

    func testTrackActionPresentationDedupeKeysUseSourceScopedTrackIdentity() {
        let track = Track(
            id: "7551",
            key: "/tracks/7551",
            title: "Techno Jeep",
            sourceCompositeKey: "plex:free:server:music"
        )

        XCTAssertEqual(
            TrackActionPresentation.confirmationToast(for: .addToPlaylist, track: track, dedupeNamespace: "test")?.dedupeKey,
            "test-swipe-add-to-playlist-plex:free:server:music||7551"
        )
        XCTAssertEqual(
            TrackActionPresentation.favoriteLoadingToast(for: track, willFavorite: true, dedupeNamespace: "test").dedupeKey,
            "test-favorite-toggle-loading-plex:free:server:music||7551"
        )
    }

    #if os(macOS)
    func testAppKitTrackMenuRendersUnavailableAppleActionDisabledWithReason() throws {
        let track = Track(
            id: "apple-song",
            key: "apple-library:apple-song",
            title: "Song",
            sourceCompositeKey: MusicSourceIdentifier.appleMusic.compositeKey
        )
        let resolved = TrackRowInteractionModel(
            onSetRating: { _, _ in },
            trackRating: { _ in .favorite }
        )
        .resolve(for: track)

        let menu = try XCTUnwrap(NativeMediaTableActionBuilder.contextMenu(for: track, resolvedActions: resolved))
        let favoriteItem = try XCTUnwrap(menu.items.first { $0.title == "Unfavorite" })

        XCTAssertFalse(favoriteItem.isEnabled)
        XCTAssertEqual(favoriteItem.toolTip, "Apple Music favorites cannot be removed in Ensemble.")
    }

    func testAppKitTrackContextMenuUsesSharedCatalogOrder() throws {
        let track = Track(
            id: "track-1",
            key: "/tracks/1",
            title: "Track",
            artistName: "Artist",
            albumName: "Album",
            albumRatingKey: "album-1",
            artistRatingKey: "artist-1",
            sourceCompositeKey: "plex:account-1:server-1:library-1"
        )
        let resolved = TrackRowInteractionModel(
            onPlayNext: { _ in },
            onPlayLast: { _ in },
            onAddToPlaylist: { _ in },
            onAddToRecentPlaylist: { _ in },
            onSetRating: { _, _ in },
            onGoToAlbum: { _ in },
            onGoToArtist: { _ in },
            onGetInfo: { _ in },
            onEditMetadata: { _ in },
            onShareEnsembleLink: { _ in },
            onShareLink: { _ in },
            onShareFile: { _ in },
            onDeleteTrack: { _ in },
            onToggleHidden: { _ in },
            trackRating: { _ in .unrated },
            recentPlaylistTitle: "Road Trip"
        )
        .resolve(for: track)

        let menu = try XCTUnwrap(NativeMediaTableActionBuilder.contextMenu(for: track, resolvedActions: resolved))
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        XCTAssertEqual(
            titles,
            [
                "Play Next",
                "Play Last",
                "Add to Playlist…",
                "Add to Road Trip",
                "Favorite",
                "Go to Album",
                "Go to Artist",
                "Share Ensemble Link…",
                "Share Link…",
                "Share Audio File…",
                "Get Info…",
                "Edit Metadata…",
                "Hide",
                "Delete Track"
            ]
        )
    }

    func testAppKitQueueContextMenuAddsRemoveFromQueueThroughCatalog() throws {
        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        var resolved = TrackRowInteractionModel(
            onPlayNext: { _ in },
            onPlayLast: { _ in }
        )
        .resolve(for: track)
        resolved.infoSections = [MediaMenuInfoSection(title: "Stats", rows: [.init(title: "1 play", subtitle: nil)])]

        let menu = try XCTUnwrap(
            NativeMediaTableActionBuilder.contextMenu(
                for: track,
                resolvedActions: resolved,
                context: .queue(canRemove: true),
                onRemoveFromQueue: {}
            )
        )
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        XCTAssertEqual(titles, ["Play Next", "Play Last", "Remove from Queue"])
        let history = try XCTUnwrap(
            NativeMediaTableActionBuilder.contextMenu(for: track, resolvedActions: resolved, context: .history)
        )
        XCTAssertEqual(history.items.filter { !$0.isSeparatorItem }.map(\.title), ["Play Next", "Play Last"])
        let library = try XCTUnwrap(NativeMediaTableActionBuilder.contextMenu(for: track, resolvedActions: resolved))
        XCTAssertTrue(library.items.contains { $0.title == "1 play" })
    }

    func testAppKitPlaylistTrackContextMenuAddsRemoveFromPlaylistThroughCatalog() throws {
        let track = Track(id: "track-1", key: "/tracks/1", title: "Track")
        let resolved = TrackRowInteractionModel(
            onPlayNext: { _ in },
            onPlayLast: { _ in }
        )
        .resolve(for: track)

        let menu = try XCTUnwrap(
            NativeMediaTableActionBuilder.contextMenu(
                for: track,
                resolvedActions: resolved,
                context: .playlistTrack(canRemove: true),
                onRemoveFromPlaylist: {}
            )
        )
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)

        XCTAssertEqual(titles, ["Play Next", "Play Last", "Remove from Playlist"])
    }
    #endif

    #if !os(tvOS)
    @MainActor
    func testArtistPhotoFocusRespectsCancellationAndCachesByStringKey() async throws {
        let imageURL = try makeTemporaryPNG()
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let firstImage = try XCTUnwrap(makePlatformImage(from: imageURL))
        let secondImage = try XCTUnwrap(makePlatformImage(from: imageURL))
        let key = "plex:test-server|/library/metadata/\(UUID().uuidString)/art"

        let cancelledTask = Task {
            await ArtistPhotoFocus.resolve(firstImage, key: key)
        }
        cancelledTask.cancel()
        let cancelledPoint = await cancelledTask.value
        XCTAssertNil(cancelledPoint)
        XCTAssertFalse(ArtistPhotoFocus.hasCachedEntry(forKey: key))

        let resolvedPoint = await ArtistPhotoFocus.resolve(firstImage, key: key)
        XCTAssertTrue(ArtistPhotoFocus.hasCachedEntry(forKey: key))
        XCTAssertEqual(ArtistPhotoFocus.cachedPoint(forKey: key), resolvedPoint)

        let cachedTask = Task {
            await ArtistPhotoFocus.resolve(secondImage, key: key)
        }
        cachedTask.cancel()
        let cachedPoint = await cachedTask.value
        XCTAssertEqual(cachedPoint, resolvedPoint)
    }
    #endif

    #if canImport(UIKit) && !os(tvOS)
    func testQueueReorderLandsWhereTheTableShowsIt() {
        typealias Section = QueueTableView.Coordinator.QueueSection
        func items(_ ids: [String], _ source: QueueItemSource) -> [QueueItem] {
            ids.map {
                QueueItem(
                    id: $0, track: Track(id: $0, key: "/tracks/\($0)", title: $0, sourceCompositeKey: "plex:a:s:l"),
                    source: source)
            }
        }
        func sections(upNext: [String], continuePlaying: [String]) -> [Section] {
            [
                Section(type: .upNext, items: items(upNext, .upNext)),
                Section(type: .continuePlaying, items: items(continuePlaying, .continuePlaying)),
                Section(type: .autoplay, items: items(["x", "y"], .autoplay)),
                Section(type: .endOfRecommendations, items: []),
            ]
        }

        let upNextOnly = sections(upNext: ["a", "b"], continuePlaying: [])
        XCTAssertEqual(upNextOnly.lastMoveTarget(from: IndexPath(row: 0, section: 0)), IndexPath(row: 1, section: 0))
        XCTAssertEqual(upNextOnly.lastMoveTarget(from: IndexPath(row: 1, section: 2)), IndexPath(row: 2, section: 0))

        let both = sections(upNext: ["a"], continuePlaying: ["c", "d"])
        XCTAssertEqual(both.lastMoveTarget(from: IndexPath(row: 0, section: 0)), IndexPath(row: 2, section: 1))
        XCTAssertEqual(both.lastMoveTarget(from: IndexPath(row: 1, section: 1)), IndexPath(row: 1, section: 1))

        XCTAssertNil(sections(upNext: [], continuePlaying: []).lastMoveTarget(from: IndexPath(row: 0, section: 2)))

        func order(_ sections: [Section], moving source: IndexPath, to destination: IndexPath) -> [String] {
            var queue = sections.flatMap(\.items)
            let sourceIndex = queue.firstIndex { $0.id == sections[source.section].items[source.row].id }!
            let destinationIndex = sections.queueIndex(movingFrom: source, to: destination, in: queue)
            let item = queue.remove(at: sourceIndex)
            queue.insert(item, at: destinationIndex > sourceIndex ? destinationIndex - 1 : destinationIndex)
            return queue.map(\.id)
        }
        XCTAssertEqual(
            order(upNextOnly, moving: IndexPath(row: 0, section: 0), to: IndexPath(row: 1, section: 0)),
            ["b", "a", "x", "y"])
        XCTAssertEqual(
            order(both, moving: IndexPath(row: 0, section: 1), to: IndexPath(row: 1, section: 1)),
            ["a", "d", "c", "x", "y"])
        XCTAssertEqual(
            order(both, moving: IndexPath(row: 1, section: 1), to: IndexPath(row: 0, section: 1)),
            ["a", "d", "c", "x", "y"])
        XCTAssertEqual(
            order(both, moving: IndexPath(row: 0, section: 0), to: IndexPath(row: 1, section: 1)),
            ["c", "a", "d", "x", "y"])
        XCTAssertEqual(
            order(both, moving: IndexPath(row: 0, section: 0), to: IndexPath(row: 2, section: 1)),
            ["c", "d", "a", "x", "y"])
    }
    #endif
}

private extension Array where Element == MediaMenuSection {
    var ids: [MediaMenuSectionID] {
        map(\.id)
    }

    func actions(in sectionID: MediaMenuSectionID) -> [MediaMenuActionID] {
        first { $0.id == sectionID }?.actions.map(\.id) ?? []
    }

    func role(for actionID: MediaMenuActionID) -> MediaMenuActionDescriptor.Role? {
        flatMap(\.actions).first { $0.id == actionID }?.role
    }
}

private func makeTemporaryPNG() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("png")
    let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII=")!
    try data.write(to: url)
    return url
}

private func makePlatformImage(from url: URL) -> PlatformImage? {
    #if os(macOS)
        return NSImage(contentsOf: url)
    #else
        return UIImage(contentsOfFile: url.path)
    #endif
}

@MainActor
private final class RecordingForegroundWorkScheduler: ForegroundWorkScheduling, @unchecked Sendable {
    struct WaitCall: Equatable {
        let kind: ForegroundWorkKind
        let policy: ForegroundWorkPolicy
    }

    var isIdleForNonessentialWork = true
    private(set) var waitCalls: [WaitCall] = []

    func beginInteraction(_ state: ForegroundInteractionState) {}

    func endInteraction(_ state: ForegroundInteractionState) {}

    func setStartupSyncInFlight(_ inFlight: Bool) {}

    func setForegroundActive(_ active: Bool) {}

    func waitUntilAllowed(_ kind: ForegroundWorkKind, policy: ForegroundWorkPolicy) async -> Bool {
        waitCalls.append(WaitCall(kind: kind, policy: policy))
        return true
    }
}

/// Holds every resolve until `releaseAll`, so a test can act while loads are in flight.
private actor GatedArtworkLoader: ArtworkLoaderProtocol {
    let url: URL
    let image: PlatformImage
    private(set) var requestedPaths: [String?] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    init(url: URL, image: PlatformImage) {
        self.url = url
        self.image = image
    }

    func resolve(_ request: ArtworkRequest, policy _: ArtworkResolutionPolicy) async -> ArtworkImageResolutionOutcome {
        requestedPaths.append(request.path)
        if !isReleased {
            await withCheckedContinuation { waiting.append($0) }
        }
        return .resolved(ArtworkResolvedImage(url: url, image: image, blurCacheKey: url.path, identityKey: url.path))
    }

    func releaseAll() {
        isReleased = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func invalidateURLCache() async {}

    @MainActor
    func clearCaches() async throws {}
}

private actor RecordingArtworkLoader: ArtworkLoaderProtocol {
    struct LocalRequest: Equatable {
        let path: String?
        let sourceKey: String?
        let ratingKey: String?
        let minimumPixelDimension: Int?
        let allowStaleIdentity: Bool
    }

    let url: URL?
    let localURL: URL?
    private(set) var localRequests: [LocalRequest] = []

    init(
        url: URL?,
        localURL: URL? = nil
    ) {
        self.url = url
        self.localURL = localURL
    }

    func resolve(
        _ request: ArtworkRequest,
        policy: ArtworkResolutionPolicy
    ) async -> ArtworkImageResolutionOutcome {
        let resolvedURL = localURL ?? (policy == .allowRemote ? url : nil)
        if localURL != nil {
            localRequests.append(LocalRequest(
                path: request.path,
                sourceKey: request.sourceKey,
                ratingKey: request.ratingKey,
                minimumPixelDimension: request.tier.rawValue,
                allowStaleIdentity: true
            ))
        }
        guard let resolvedURL else { return .unavailable(.noArtworkURL) }
        #if canImport(UIKit)
        let image = UIImage(contentsOfFile: resolvedURL.path)
        #else
        let image = NSImage(contentsOf: resolvedURL)
        #endif
        guard let image else { return .unavailable(.imageLoadFailed(resolvedURL)) }
        return .resolved(ArtworkResolvedImage(
            url: resolvedURL,
            image: image,
            blurCacheKey: request.stableBlurCacheKey,
            identityKey: request.stableIdentityKey
        ))
    }

    func invalidateURLCache() async {}

    @MainActor
    func clearCaches() async throws {}
}
