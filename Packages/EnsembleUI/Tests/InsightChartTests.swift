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
