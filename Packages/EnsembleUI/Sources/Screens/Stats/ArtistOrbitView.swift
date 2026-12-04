import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// The artists behind an orbit's shares, so the detail page can draw their artwork.
struct OrbitArtwork {
    let entries: [String: StatsEntry]
    let items: StatsLibraryItems
}

/// Where each circle of an orbit sits and how large it is, in points from the orbit's centre.
/// Circle sizes are capped by the room around them, so no two circles overlap, no ring reaches the
/// centre or the bounds, and the centre's name has its own band, whatever the shares are.
enum OrbitLayout {
    struct Placement: Equatable {
        /// Position in the shares; the first is the centre.
        let index: Int
        let x: Double
        let y: Double
        let diameter: Double
    }

    /// Circles on the inner ring; the rest go on the outer one.
    static let innerRingCount = 3
    /// Ring radii as fractions of the room from the centre to the bounds.
    private static let ringFractions = (inner: 0.56, outer: 0.84)

    /// - Parameters:
    ///   - fractions: each artist's share, largest first; the first goes in the middle.
    ///   - side: the square the orbit must fit in.
    ///   - labelHeight: room reserved under the centre circle for its name; 0 for none.
    ///   - gap: the clear space kept between neighbours and at the bounds.
    ///   - centreFraction: the centre circle's radius as a fraction of the room; the inner ring always clears it.
    static func place(
        fractions: [Double], side: Double, labelHeight: Double, gap: Double, centreFraction: Double = 0.20
    ) -> [Placement] {
        guard !fractions.isEmpty else { return [] }
        let reach = max(side / 2 - gap, 0)
        let others = fractions.count - 1
        let innerCount = min(innerRingCount, others)
        let outerCount = others - innerCount

        let centreRadius = min(centreFraction, 0.32) * reach
        let innerRing = ringFractions.inner * reach
        let outerRing = ringFractions.outer * reach
        // The centre's name sits in a band under it that the inner circles must clear.
        let labelClearance = (labelHeight > 0 ? hypot(1.5 * centreRadius, centreRadius + labelHeight) : centreRadius) + gap
        // Neighbours on a ring are 2·ring·sin(π/count) apart, which must hold two radii and a gap.
        func chordCap(_ ring: Double, _ count: Int) -> Double {
            count > 1 ? ring * sin(.pi / Double(count)) - gap / 2 : .infinity
        }
        let innerCap = max(0, min(0.16 * reach, innerRing - labelClearance, chordCap(innerRing, innerCount)))
        let outerCap = max(0, min(0.11 * reach, reach - outerRing, outerRing - innerRing - innerCap - gap, chordCap(outerRing, outerCount)))

        let reference = max(fractions.dropFirst().first ?? 1, 0.0001)
        func radius(_ index: Int, cap: Double) -> Double {
            cap * min(max((fractions[index] / reference).squareRoot(), 0.5), 1)
        }
        var placements = [Placement(index: 0, x: 0, y: 0, diameter: centreRadius * 2)]
        for (ring, count, ringRadius, cap, first) in [
            (1, innerCount, innerRing, innerCap, 1),
            (2, outerCount, outerRing, outerCap, 1 + innerCount),
        ] {
            // The outer ring is turned half a step so its circles sit between the inner ones.
            let offset = ring == 1 ? 0 : Double.pi / Double(max(count, 1))
            for position in 0..<count {
                let angle = -Double.pi / 2 + offset + 2 * Double.pi * Double(position) / Double(count)
                placements.append(Placement(
                    index: first + position,
                    x: cos(angle) * ringRadius,
                    y: sin(angle) * ringRadius,
                    diameter: radius(first + position, cap: cap) * 2
                ))
            }
        }
        return placements
    }

    /// The guide rings to draw: one per ring that holds circles.
    static func ringRadii(shareCount: Int, side: Double, gap: Double) -> [Double] {
        let reach = max(side / 2 - gap, 0)
        let radii = [ringFractions.inner * reach, ringFractions.outer * reach]
        return Array(radii.prefix(shareCount > 1 + innerRingCount ? 2 : shareCount > 1 ? 1 : 0))
    }
}

/// The top artist in the middle and up to eight more on two rings around it, sized by their share
/// of the period. The layout is fixed; on the detail page the rings turn slowly unless Reduce Motion
/// is on, and only the centre carries a name (the ranked list below names the rest). VoiceOver reads
/// the artists as a list.
struct ArtistOrbitView: View {
    let shares: [InsightShare]
    let artwork: OrbitArtwork?
    let isCompact: Bool
    /// Called with the entry id of a circle on a ring that was tapped; nil makes the orbit read-only.
    var onSelect: ((String) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0.0

    private static let minimumTarget = 44.0
    private var labelHeight: Double { isCompact ? 0 : 18 }
    private var gap: Double { isCompact ? 4 : 6 }

    var body: some View {
        OrbitDiagram(
            ids: shares.map(\.id), fractions: shares.map(\.fraction), labelHeight: labelHeight, gap: gap, phase: phase,
            ringColor: EnsembleDesign.Color.accent.opacity(0.15)
        ) { placement in
            if placement.index == 0 {
                node(placement).overlay(alignment: .bottom) { centreName(diameter: placement.diameter) }
            } else {
                node(placement)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.6), value: shares.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Artist orbit")
        .onAppear(perform: startTurning)
        .onDisappear(perform: stopTurning)
        .onChange(of: reduceMotion) { _, _ in
            stopTurning()
            startTurning()
        }
    }

    /// One artist: its artwork on the detail page, otherwise an accent-tinted disc that fades with rank.
    private func node(_ placement: OrbitLayout.Placement) -> some View {
        let share = shares[placement.index]
        let opacity = placement.index == 0 ? 1 : placement.index <= OrbitLayout.innerRingCount ? 0.7 : 0.4
        return Group {
            if let entry = share.entryID.flatMap({ artwork?.entries[$0] }), let artwork {
                StatsEntryArtwork(kind: .artists, entry: entry, items: artwork.items, size: placement.diameter > 60 ? .card : .tiny, dimension: placement.diameter)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(EnsembleDesign.Color.accent.opacity(opacity), lineWidth: 2))
            } else {
                Circle().fill(EnsembleDesign.Color.accent.opacity(opacity))
            }
        }
        .frame(width: placement.diameter, height: placement.diameter)
        // A circle that can be tapped gets a 44 pt target around it; the circle keeps its size.
        .frame(
            width: placement.index > 0 && onSelect != nil ? max(placement.diameter, Self.minimumTarget) : placement.diameter,
            height: placement.index > 0 && onSelect != nil ? max(placement.diameter, Self.minimumTarget) : placement.diameter
        )
        .contentShape(Circle())
        .onTapGesture {
            if placement.index > 0, let id = share.entryID { onSelect?(id) }
        }
        // Each circle is its own element, so VoiceOver (and a scripted test) can reach and activate it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(share.label), \(Int((share.fraction * 100).rounded())) percent of your listening")
        .accessibilityAddTraits(placement.index > 0 && onSelect != nil ? .isButton : [])
        .accessibilityAction { if placement.index > 0, let id = share.entryID { onSelect?(id) } }
        .accessibilityIdentifier("insights.orbit.node.\(placement.index)")
    }

    @ViewBuilder
    private func centreName(diameter: Double) -> some View {
        if !isCompact, let top = shares.first {
            Text(top.label)
                .font(EnsembleDesign.Typography.cardMetadata)
                .foregroundColor(EnsembleDesign.Color.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: diameter * 1.5, height: labelHeight)
                .offset(y: labelHeight)
        }
    }

    // MARK: - Motion

    private func startTurning() {
        guard !isCompact, !reduceMotion else { return }
        withAnimation(.linear(duration: 240).repeatForever(autoreverses: false)) { phase = 360 }
    }

    private func stopTurning() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { phase = 0 }
    }
}

/// The orbit's drawing: guide rings, the circles on them (turned by `phase`, each turned back so its content stays
/// upright) and the centre, placed by `OrbitLayout`. What each circle shows is up to the caller: the Insights orbit
/// and the reel's top-artist page draw their own.
struct OrbitDiagram<Node: View>: View {
    /// One per circle, for identity: a circle that stays on a ring glides to its new place.
    let ids: [String]
    let fractions: [Double]
    let labelHeight: Double
    let gap: Double
    var centreFraction = 0.20
    var phase = 0.0
    let ringColor: Color
    @ViewBuilder let node: (OrbitLayout.Placement) -> Node

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let placements = OrbitLayout.place(
                fractions: fractions, side: side, labelHeight: labelHeight, gap: gap, centreFraction: centreFraction
            )
            let radii = OrbitLayout.ringRadii(shareCount: fractions.count, side: side, gap: gap)
            ZStack {
                ForEach(radii.indices, id: \.self) { ring in
                    Circle()
                        .stroke(ringColor, lineWidth: 1)
                        .frame(width: radii[ring] * 2)
                }
                ZStack {
                    ForEach(placements.dropFirst().map { Positioned(id: ids[$0.index], placement: $0) }) { item in
                        node(item.placement)
                            .rotationEffect(.degrees(-phase))
                            .offset(x: item.placement.x, y: item.placement.y)
                            .transition(.opacity)
                    }
                }
                .rotationEffect(.degrees(phase))
                if let centre = placements.first {
                    node(centre)
                        .id(ids[centre.index])
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    private struct Positioned: Identifiable {
        let id: String
        let placement: OrbitLayout.Placement
    }
}
