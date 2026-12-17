#if !os(tvOS)
import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct ArtistBackdropFrame: Equatable {
    public let baseSize: CGSize
    public let scale: CGFloat
    public let scaleAnchor: CGPoint
    public let offset: CGSize
    let nameOffsetX: CGFloat
    public let nameY: CGFloat

    public static let sweepDuration: TimeInterval = 24
    public static let crossfadeDuration: TimeInterval = 1.5
    static let maxPanSpeedViewportFraction: CGFloat = 0.04
    static let maxSingleFaceZoomDelta: CGFloat = 0.24
    static let multiFaceScale: CGFloat = 1.12
    static let closeFaceMaxWidthFraction: CGFloat = 0.40
    static let closeFaceMaxHeightFraction: CGFloat = 0.28
    static let mirroredSeamMinYFraction: CGFloat = 0.78

    static func maxPanSpeed(for viewport: CGSize) -> CGFloat {
        maxPanSpeedViewportFraction * viewport.width
    }

    static func maxCosineSweepTravel(for viewport: CGSize) -> CGFloat {
        maxPanSpeed(for: viewport) * (2 * sweepDuration / .pi)
    }

    static func maxSineHalfSpan(for viewport: CGSize) -> CGFloat {
        maxPanSpeed(for: viewport) * (sweepDuration / .pi)
    }

    static func compute(
        imageSize: CGSize,
        viewport: CGSize,
        focalPoint: CGPoint?,
        time: TimeInterval,
        reduceMotion: Bool,
        reversePan: Bool = false,
        allowsMirroredBottomExtension: Bool = false
    ) -> Self {
        compute(
            imageSize: imageSize,
            viewport: viewport,
            faces: focalPoint.map { [ArtistDetectedFace(center: $0, area: 0.1)] } ?? [],
            time: time,
            reduceMotion: reduceMotion,
            reversePan: reversePan,
            allowsMirroredBottomExtension: allowsMirroredBottomExtension
        )
    }

    public static func compute(
        imageSize: CGSize,
        viewport: CGSize,
        faces: [ArtistDetectedFace],
        time: TimeInterval,
        reduceMotion: Bool,
        reversePan: Bool = false,
        startFaceOffset: Int = 0,
        allowsMirroredBottomExtension: Bool = false
    ) -> Self {
        let fill = max(viewport.width / max(1, imageSize.width), viewport.height / max(1, imageSize.height))
        let baseWidth = max(viewport.width, imageSize.width * fill)
        let baseHeight = max(viewport.height, imageSize.height * fill)
        let baseSize = CGSize(width: baseWidth, height: baseHeight)
        let phase = time * .pi / sweepDuration
        let nameTravel = min(viewport.width * 0.22, maxSineHalfSpan(for: viewport))
        let allowedBottom = allowsMirroredBottomExtension ? viewport.height * mirroredSeamMinYFraction : viewport.height

        if faces.count == 1 {
            return singleFaceFrame(
                focalPoint: faces[0].center,
                baseSize: baseSize,
                viewport: viewport,
                allowedBottom: allowedBottom,
                phase: phase,
                nameTravel: nameTravel,
                reduceMotion: reduceMotion
            )
        }

        if faces.count >= 2 {
            let xs = faces.map(\.center.x)
            let ys = faces.map(\.center.y)
            let minX = xs.min() ?? 0.5
            let maxX = xs.max() ?? 0.5
            let minY = ys.min() ?? 0.5
            let maxY = ys.max() ?? 0.5
            let groupCenter = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            let horizontalSpread = (maxX - minX) * baseWidth
            let verticalSpread = (maxY - minY) * baseHeight

            if horizontalSpread <= viewport.width * closeFaceMaxWidthFraction,
                verticalSpread <= viewport.height * closeFaceMaxHeightFraction
            {
                return singleFaceFrame(
                    focalPoint: groupCenter,
                    baseSize: baseSize,
                    viewport: viewport,
                    allowedBottom: allowedBottom,
                    phase: phase,
                    nameTravel: nameTravel,
                    reduceMotion: reduceMotion
                )
            }

            let scale = multiFaceScale
            let scaledW = baseWidth * scale
            let scaledH = baseHeight * scale
            let originX = (viewport.width - scaledW) / 2
            let originY = (viewport.height - scaledH) / 2
            let minDx = viewport.width - scaledW - originX
            let maxDx = -originX
            let minDy = allowedBottom - scaledH - originY
            let maxDy = -originY

            func clampedTarget(for point: CGPoint) -> CGSize {
                let faceX = originX + point.x * scaledW
                let faceY = originY + point.y * scaledH
                return CGSize(
                    width: clamp(viewport.width * 0.5 - faceX, min: minDx, max: maxDx),
                    height: clamp(viewport.height * 0.34 - faceY, min: minDy, max: maxDy)
                )
            }

            let ordered = faces.sorted { lhs, rhs in
                if horizontalSpread >= verticalSpread {
                    return lhs.center.x == rhs.center.x ? lhs.center.y < rhs.center.y : lhs.center.x < rhs.center.x
                }
                return lhs.center.y == rhs.center.y ? lhs.center.x < rhs.center.x : lhs.center.y < rhs.center.y
            }
            let targets = ordered.map { clampedTarget(for: $0.center) }
            let importances = ordered.map(ArtistPhotoFocus.importance(of:))
            let maxTravel = maxCosineSweepTravel(for: viewport)
            var waypoints = selectMultiFaceWaypoints(
                targets: targets,
                faces: ordered,
                importances: importances,
                maxTravel: maxTravel,
                startFaceOffset: startFaceOffset
            )
            if reversePan { waypoints.reverse() }

            let offset: CGSize
            if reduceMotion {
                offset = clampedTarget(for: groupCenter)
            } else {
                let progress = (1 - cos(phase)) / 2
                offset = samplePolyline(waypoints, progress: progress)
            }

            let midOffset = samplePolyline(waypoints, progress: 0.5)
            let groupScreenY = originY + groupCenter.y * scaledH + midOffset.height
            let nameY = groupScreenY < viewport.height * 0.48 ? viewport.height * 0.56 : viewport.height * 0.18
            let direction: CGFloat = reversePan ? -1 : 1
            let nameOffsetX = reduceMotion ? 0 : sin(phase) * direction * nameTravel

            return Self(
                baseSize: baseSize,
                scale: scale,
                scaleAnchor: CGPoint(x: 0.5, y: 0.5),
                offset: offset,
                nameOffsetX: nameOffsetX,
                nameY: nameY
            )
        }

        let overflowX = baseWidth - viewport.width
        let overflowY = baseHeight - viewport.height
        let pansHorizontally =
            abs(overflowX - overflowY) > 1 ? overflowX > overflowY : imageSize.width >= imageSize.height
        let direction: CGFloat = reversePan ? -1 : 1
        let wave = reduceMotion ? 0 : sin(phase) * direction
        let maxHalfSpan = maxSineHalfSpan(for: viewport)
        let scale: CGFloat
        let offset: CGSize
        if pansHorizontally {
            scale = max(1, (viewport.width * 1.06) / max(1, baseWidth))
            let maxX = min(max(0, (baseWidth * scale - viewport.width) / 2), maxHalfSpan)
            offset = CGSize(width: -wave * maxX, height: 0)
        } else {
            scale = max(1, (viewport.height * 1.06) / max(1, baseHeight))
            let maxY = min(max(0, (baseHeight * scale - viewport.height) / 2), maxHalfSpan)
            offset = CGSize(width: 0, height: -wave * maxY)
        }
        return Self(
            baseSize: baseSize,
            scale: scale,
            scaleAnchor: CGPoint(x: 0.5, y: 0.5),
            offset: offset,
            nameOffsetX: wave * nameTravel,
            nameY: viewport.height * 0.44
        )
    }

    private static func singleFaceFrame(
        focalPoint: CGPoint,
        baseSize: CGSize,
        viewport: CGSize,
        allowedBottom: CGFloat,
        phase: Double,
        nameTravel: CGFloat,
        reduceMotion: Bool
    ) -> Self {
        let baseWidth = baseSize.width
        let baseHeight = baseSize.height
        let maxEdgeDistance = max(1, max(viewport.width, viewport.height))
        let zoomDelta = min(maxSingleFaceZoomDelta, maxCosineSweepTravel(for: viewport) / maxEdgeDistance)
        let zoomProgress = reduceMotion ? 0 : (1 - cos(phase)) / 2
        let scale = 1 + zoomDelta * zoomProgress
        let anchor = focalPoint
        let x0 = (viewport.width - baseWidth) / 2
        let y0 = (viewport.height - baseHeight) / 2
        let anchorX = x0 + focalPoint.x * baseWidth
        let anchorY = y0 + focalPoint.y * baseHeight
        let scaledLeft = anchorX - focalPoint.x * baseWidth * scale
        let scaledTop = anchorY - focalPoint.y * baseHeight * scale
        let minDx = viewport.width - baseWidth * scale - scaledLeft
        let maxDx = -scaledLeft
        let minDy = allowedBottom - baseHeight * scale - scaledTop
        let maxDy = -scaledTop
        let dx = clamp(viewport.width * 0.5 - anchorX, min: minDx, max: maxDx)
        let dy = clamp(viewport.height * 0.34 - anchorY, min: minDy, max: maxDy)
        let faceScreenY = anchorY + dy
        let nameY = faceScreenY < viewport.height * 0.48 ? viewport.height * 0.56 : viewport.height * 0.18
        let nameOffsetX = reduceMotion ? 0 : sin(phase) * nameTravel
        return Self(
            baseSize: baseSize,
            scale: scale,
            scaleAnchor: anchor,
            offset: CGSize(width: dx, height: dy),
            nameOffsetX: nameOffsetX,
            nameY: nameY
        )
    }

    private static func selectMultiFaceWaypoints(
        targets: [CGSize],
        faces: [ArtistDetectedFace],
        importances: [CGFloat],
        maxTravel: CGFloat,
        startFaceOffset: Int
    ) -> [CGSize] {
        guard targets.count > 1 else { return targets }

        func window(from anchor: Int, step: Int) -> [CGSize] {
            var path = [targets[anchor]]
            var length: CGFloat = 0
            var index = anchor + step
            while targets.indices.contains(index) {
                length += distance(path[path.count - 1], targets[index])
                if length > maxTravel { break }
                path.append(targets[index])
                index += step
            }
            return path
        }

        var bestStart = 0
        var bestEnd = 0
        var bestImportance: CGFloat = -1
        var bestCount = 0
        var bestCenterProximity: CGFloat = -.infinity

        for start in 0..<targets.count {
            var length: CGFloat = 0
            var importanceSum: CGFloat = 0
            var centerDistanceSum: CGFloat = 0
            for end in start..<targets.count {
                if end > start {
                    length += distance(targets[end - 1], targets[end])
                }
                if length > maxTravel { break }
                importanceSum += importances[end]
                centerDistanceSum += hypot(faces[end].center.x - 0.5, faces[end].center.y - 0.5)
                let count = end - start + 1
                let centerProximity = -centerDistanceSum / CGFloat(count)
                let isBetter =
                    importanceSum > bestImportance + 1e-6
                    || (abs(importanceSum - bestImportance) <= 1e-6 && count > bestCount)
                    || (abs(importanceSum - bestImportance) <= 1e-6 && count == bestCount
                        && centerProximity > bestCenterProximity)
                if isBetter {
                    bestStart = start
                    bestEnd = end
                    bestImportance = importanceSum
                    bestCount = count
                    bestCenterProximity = centerProximity
                }
            }
        }

        let shift = (startFaceOffset % targets.count + targets.count) % targets.count
        let anchorIndex = (bestStart + shift) % targets.count
        if shift == 0, bestEnd > bestStart {
            return Array(targets[bestStart...bestEnd])
        }
        if shift != 0 {
            let forward = window(from: anchorIndex, step: 1)
            if forward.count > 1 { return forward }
            let backward = window(from: anchorIndex, step: -1)
            if backward.count > 1 { return backward }
        }

        let leftCandidate = anchorIndex > 0 ? anchorIndex - 1 : nil
        let rightCandidate = anchorIndex + 1 < targets.count ? anchorIndex + 1 : nil
        let neighborIndex: Int?
        switch (leftCandidate, rightCandidate) {
        case (let l?, let r?):
            neighborIndex = importances[l] >= importances[r] ? l : r
        case (let l?, nil):
            neighborIndex = l
        case (nil, let r?):
            neighborIndex = r
        case (nil, nil):
            neighborIndex = nil
        }

        guard let neighborIndex else { return [targets[anchorIndex]] }
        let start = targets[anchorIndex]
        let neighbor = targets[neighborIndex]
        let span = distance(start, neighbor)
        guard span > 0 else { return [start] }
        let fraction = min(1, maxTravel / span)
        let cappedEnd = CGSize(
            width: start.width + (neighbor.width - start.width) * fraction,
            height: start.height + (neighbor.height - start.height) * fraction
        )
        return anchorIndex < neighborIndex ? [start, cappedEnd] : [cappedEnd, start]
    }

    private static func distance(_ lhs: CGSize, _ rhs: CGSize) -> CGFloat {
        hypot(rhs.width - lhs.width, rhs.height - lhs.height)
    }

    private static func samplePolyline(_ points: [CGSize], progress: CGFloat) -> CGSize {
        guard let first = points.first else { return .zero }
        guard points.count > 1 else { return first }
        var segmentLengths: [CGFloat] = []
        var totalLength: CGFloat = 0
        for index in 0..<(points.count - 1) {
            let length = distance(points[index], points[index + 1])
            segmentLengths.append(length)
            totalLength += length
        }
        guard totalLength > 0 else { return first }
        let targetDistance = clamp(progress, min: 0, max: 1) * totalLength
        var accumulated: CGFloat = 0
        for index in 0..<segmentLengths.count {
            let segmentLength = segmentLengths[index]
            if accumulated + segmentLength >= targetDistance || index == segmentLengths.count - 1 {
                let localProgress = segmentLength > 0 ? (targetDistance - accumulated) / segmentLength : 0
                let a = points[index]
                let b = points[index + 1]
                return CGSize(
                    width: a.width + (b.width - a.width) * localProgress,
                    height: a.height + (b.height - a.height) * localProgress
                )
            }
            accumulated += segmentLength
        }
        return points.last ?? first
    }

    private static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        Swift.min(upper, Swift.max(lower, value))
    }
}

public struct ArtistNameLayout: Equatable, Sendable {
    static let targetWidthMultiplier: CGFloat = 1.38
    static let reduceMotionWidthFraction: CGFloat = 0.88
    static let minimumFontSize: CGFloat = 56
    static let minimumReduceMotionFontSize: CGFloat = 32
    static let maximumFontSizeWidthFraction: CGFloat = 0.44
    static let maximumFontSizeCap: CGFloat = 220
    static let maximumStackHeightFraction: CGFloat = 0.46
    static let traversalEdgeMargin: CGFloat = 16
    static let capGapRatio: CGFloat = 0.08
    private static let referenceFontSize: CGFloat = 100

    public let lines: [String]
    public let fontSize: CGFloat
    let maxLineWidth: CGFloat
    public let lineSpacing: CGFloat
    let driftAmplitude: CGFloat

    public static func compute(name: String, viewport: CGSize, reduceMotion: Bool) -> Self {
        let lines = name.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !lines.isEmpty, viewport.width > 0, viewport.height > 0 else {
            return Self(lines: [], fontSize: minimumFontSize, maxLineWidth: 0, lineSpacing: 0, driftAmplitude: 0)
        }

        let targetWidth = viewport.width * (reduceMotion ? reduceMotionWidthFraction : targetWidthMultiplier)
        let referenceWidth = maxWidth(of: lines, at: referenceFontSize)
        let minSize = reduceMotion ? minimumReduceMotionFontSize : minimumFontSize
        let widthCappedMax = min(maximumFontSizeCap, viewport.width * maximumFontSizeWidthFraction)
        let heightCappedMax =
            lines.count > 1
            ? (viewport.height * maximumStackHeightFraction) / (CGFloat(lines.count) * 0.78)
            : widthCappedMax
        let maxSize = max(minSize, min(widthCappedMax, heightCappedMax))

        var fontSize: CGFloat
        if referenceWidth > 0 {
            let scaled = referenceFontSize * (targetWidth / referenceWidth)
            fontSize = min(maxSize, max(minSize, scaled))
        } else {
            fontSize = minSize
        }

        var measuredWidth = maxWidth(of: lines, at: fontSize)
        if reduceMotion, measuredWidth > targetWidth, measuredWidth > 0 {
            fontSize = max(minimumReduceMotionFontSize, fontSize * (targetWidth / measuredWidth))
            measuredWidth = maxWidth(of: lines, at: fontSize)
        }

        let metrics = verticalMetrics(at: fontSize)
        let lineSpacing = -(metrics.lineHeight - metrics.capHeight) + fontSize * capGapRatio

        let maxAmplitude = ArtistBackdropFrame.maxSineHalfSpan(for: viewport)
        let driftAmplitude: CGFloat
        if reduceMotion {
            driftAmplitude = 0
        } else if measuredWidth > viewport.width {
            driftAmplitude = min((measuredWidth - viewport.width) / 2 + traversalEdgeMargin, maxAmplitude)
        } else {
            driftAmplitude = min(min(viewport.width * 0.12, max(0, (viewport.width - measuredWidth) / 2)), maxAmplitude)
        }

        return Self(
            lines: lines,
            fontSize: fontSize,
            maxLineWidth: measuredWidth,
            lineSpacing: lineSpacing,
            driftAmplitude: driftAmplitude
        )
    }

    public func horizontalOffset(at time: TimeInterval, reduceMotion: Bool) -> CGFloat {
        let phase = time * .pi / ArtistBackdropFrame.sweepDuration
        return reduceMotion ? 0 : -cos(phase) * driftAmplitude
    }

    private static func maxWidth(of lines: [String], at fontSize: CGFloat) -> CGFloat {
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .black)
        #elseif canImport(AppKit)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .black)
        #endif
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        return lines.reduce(0) { widest, line in
            max(widest, ceil((line as NSString).size(withAttributes: attributes).width))
        }
    }

    private static func verticalMetrics(at fontSize: CGFloat) -> (lineHeight: CGFloat, capHeight: CGFloat) {
        #if canImport(UIKit)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .black)
        return (font.lineHeight, font.capHeight)
        #elseif canImport(AppKit)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .black)
        return (ceil(font.ascender - font.descender + font.leading), font.capHeight)
        #endif
    }
}

public enum ArtistBackdropScrim {
    public static let blurStart: CGFloat = 0.42
    public static let blurEnd: CGFloat = 0.78

    public static func stops(usesFade: Bool) -> [(opacity: Double, location: CGFloat)] {
        [
            (0.30, 0),
            (0, 0.14),
            (0, 0.36),
            (usesFade ? 0.72 : 0.56, 0.56),
            (usesFade ? 0.90 : 0.78, 0.76),
            (usesFade ? 0.94 : 0.84, 1),
        ]
    }
}
#endif
