import SwiftUI
import XCTest
import EnsembleCore
@testable import EnsembleUI

#if !os(tvOS)
/// Renders every chart form with several rows and with one, so an invalid axis domain traps here
/// instead of on a device.
@MainActor
final class InsightChartTests: XCTestCase {
    private func points(_ count: Int) -> [InsightPoint] {
        (0..<count).map { InsightPoint(date: Date(timeIntervalSince1970: Double($0) * 86_400), value: Double($0 + 1)) }
    }

    private func shares(_ count: Int) -> [InsightShare] {
        (0..<count).map { InsightShare(label: "Item \($0)", value: Double($0 + 1), fraction: 1 / Double(count)) }
    }

    private func charts(rows: Int) -> [InsightChartData] {
        var clock = [Double](repeating: 0, count: 168)
        for index in 0..<min(rows * 24, 168) { clock[index] = Double(index % 7) }
        return [
            .trend(points: points(max(rows, 2)), splitIndex: max(rows, 2) / 2, earlierAverage: 2, recentAverage: 3, unit: .day),
            .series(points: points(rows), unit: .day, valueName: "Days"),
            .clock(minutes: clock, firstWeekday: 2),
            .clock(minutes: [Double](repeating: 0, count: 168), firstWeekday: 1),
            .shares(valueName: "Minutes", shares(rows)),
        ]
    }

    func testEveryChartFormRendersWithManyRowsAndWithOne() {
        for rows in [1, 7] {
            for data in charts(rows: rows) {
                for isCompact in [true, false] {
                    let renderer = ImageRenderer(
                        content: InsightChart(data: data, isCompact: isCompact).frame(width: 320, height: 200)
                    )
                    XCTAssertNotNil(renderer.cgImage, "\(data) rows=\(rows) compact=\(isCompact)")
                }
            }
        }
    }
}
#endif

/// The orbit's layout must be collision-free by construction, for any shares.
final class OrbitLayoutTests: XCTestCase {
    func testCirclesNeverOverlapAndStayInBounds() {
        func normalised(_ weights: [Double]) -> [Double] {
            let total = weights.reduce(0, +)
            return weights.map { $0 / total }
        }
        let distributions: [(String, [Double])] = [
            ("equal 9", normalised(Array(repeating: 1, count: 9))),
            ("dominant 9", normalised([50] + Array(repeating: 1, count: 8))),
            ("3 artists", normalised([3, 2, 1])),
            ("2 artists", normalised([3, 1])),
            ("steep 9", normalised((0..<9).map { pow(0.5, Double($0)) })),
            ("4 artists", normalised([4, 3, 2, 1])),
        ]
        for (side, labelHeight, gap) in [(350.0, 18.0, 6.0), (300.0, 18.0, 6.0), (96.0, 0.0, 3.0)] {
            for (name, fractions) in distributions {
                let placements = OrbitLayout.place(fractions: fractions, side: side, labelHeight: labelHeight, gap: gap)
                let context = "\(name), side \(side)"
                XCTAssertEqual(placements.count, fractions.count, context)
                for placement in placements {
                    XCTAssertGreaterThan(placement.diameter, 0, context)
                    let farthest = hypot(placement.x, placement.y) + placement.diameter / 2
                    XCTAssertLessThanOrEqual(farthest, side / 2 - gap + 0.001, "bounds, \(context)")
                }
                for i in placements.indices {
                    for j in placements.indices where j > i {
                        let (a, b) = (placements[i], placements[j])
                        let distance = hypot(a.x - b.x, a.y - b.y)
                        XCTAssertGreaterThanOrEqual(distance, (a.diameter + b.diameter) / 2 + gap - 0.001, "overlap \(i)/\(j), \(context)")
                    }
                }
                // The centre's name band (1.5 diameters wide) stays clear of every other circle.
                if labelHeight > 0, let centre = placements.first {
                    for placement in placements.dropFirst() {
                        let dx = max(abs(placement.x) - 0.75 * centre.diameter, 0)
                        let dy = max(centre.diameter / 2 - placement.y, placement.y - (centre.diameter / 2 + labelHeight), 0)
                        XCTAssertGreaterThanOrEqual(hypot(dx, dy), placement.diameter / 2 + gap - 0.001, "label band, \(context)")
                    }
                }
            }
        }
    }
}
