import EnsembleDesignTokens
import EnsembleCore
import SwiftUI

/// The artists behind an orbit's shares, so the detail page can draw their artwork.
struct OrbitArtwork {
    let entries: [String: StatsEntry]
    let items: StatsLibraryItems
}

/// The top artist in the middle and up to eight more on two rings around it, sized by their share
/// of the period. The layout is fixed; on the detail page the rings turn slowly unless Reduce Motion
/// is on. VoiceOver reads the artists as a list.
struct ArtistOrbitView: View {
    let shares: [InsightShare]
    let artwork: OrbitArtwork?
    let isCompact: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = 0.0

    /// Circles on the inner ring; the rest go on the outer one.
    private static let innerRingCount = 3
    /// Radii as fractions of the view's side: where each ring sits and the largest circle on it.
    private static let centre = 0.17
    private static let rings: [(radius: Double, largest: Double)] = [(0.31, 0.10), (0.425, 0.07)]

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                ForEach(Array(ringSlots.enumerated()), id: \.offset) { index, slots in
                    if !slots.isEmpty {
                        Circle()
                            .stroke(EnsembleDesign.Color.accent.opacity(0.15), lineWidth: 1)
                            .frame(width: Self.rings[index].radius * side * 2)
                    }
                }
                ZStack {
                    ForEach(ringSlots.indices, id: \.self) { ring in
                        ForEach(ringSlots[ring], id: \.index) { slot in
                            circle(for: slot, ring: ring, side: side)
                        }
                    }
                }
                .rotationEffect(.degrees(phase))
                if let top = shares.first {
                    node(top, diameter: Self.centre * side * 2, opacity: 1, turnsWithRing: false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Artist orbit")
        .accessibilityChildren {
            VStack {
                ForEach(shares) { share in
                    Text("\(share.label), \(Int((share.fraction * 100).rounded())) percent of your listening")
                }
            }
        }
        .onAppear(perform: startTurning)
        .onDisappear(perform: stopTurning)
        .onChange(of: reduceMotion) { _, _ in
            stopTurning()
            startTurning()
        }
    }

    // MARK: - Layout

    private struct Slot {
        /// Position in `shares`.
        let index: Int
        /// Where on the ring, in radians; the first circle of a ring sits at the top.
        let angle: Double
    }

    /// The circles of each ring, by rank: the next three after the centre on the inner ring, then the rest.
    private var ringSlots: [[Slot]] {
        let others = Array(shares.indices.dropFirst())
        let inner = Array(others.prefix(Self.innerRingCount))
        let outer = Array(others.dropFirst(Self.innerRingCount))
        return [inner, outer].enumerated().map { ring, indices in
            // The outer ring is turned half a step so its circles sit between the inner ones.
            let offset = ring == 0 ? 0 : Double.pi / Double(max(indices.count, 1))
            return indices.enumerated().map { position, index in
                Slot(index: index, angle: -Double.pi / 2 + offset + 2 * Double.pi * Double(position) / Double(indices.count))
            }
        }
    }

    private func circle(for slot: Slot, ring: Int, side: Double) -> some View {
        let geometry = Self.rings[ring]
        let reference = max(shares.dropFirst().first?.fraction ?? 1, 0.0001)
        let scale = (shares[slot.index].fraction / reference).squareRoot()
        let diameter = geometry.largest * side * 2 * min(max(scale, 0.5), 1)
        return node(shares[slot.index], diameter: diameter, opacity: ring == 0 ? 0.7 : 0.4, turnsWithRing: true)
            .offset(x: cos(slot.angle) * geometry.radius * side, y: sin(slot.angle) * geometry.radius * side)
    }

    /// One artist: its artwork or a tinted disc, with the name beneath on the detail page. A circle on
    /// a ring turns back against it so the name stays upright.
    private func node(_ share: InsightShare, diameter: Double, opacity: Double, turnsWithRing: Bool) -> some View {
        Group {
            if !isCompact, let entry = share.entryID.flatMap({ artwork?.entries[$0] }), let artwork {
                StatsEntryArtwork(kind: .artists, entry: entry, items: artwork.items, size: diameter > 60 ? .card : .tiny, dimension: diameter)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(EnsembleDesign.Color.accent.opacity(opacity), lineWidth: 2))
            } else {
                Circle().fill(EnsembleDesign.Color.accent.opacity(opacity))
            }
        }
        .frame(width: diameter, height: diameter)
        .overlay(alignment: .top) {
            if !isCompact {
                Text(share.label)
                    .font(EnsembleDesign.Typography.cardMetadata)
                    .foregroundColor(EnsembleDesign.Color.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: max(diameter * 1.7, 56))
                    .offset(y: diameter + 2)
            }
        }
        .rotationEffect(.degrees(turnsWithRing ? -phase : 0))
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
