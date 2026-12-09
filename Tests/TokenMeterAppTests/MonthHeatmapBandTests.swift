import AppKit
import SwiftUI
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

@MainActor
final class MonthHeatmapBandTests: XCTestCase {
    func testFixedTokenIntervalsIncludeTheirLowerBoundary() {
        let cases: [(Int64, MonthHeatmapBand)] = [
            (-1, .zero), (0, .zero), (1, .lightBlue), (99_999_999, .lightBlue),
            (100_000_000, .blue), (299_999_999, .blue),
            (300_000_000, .cyan), (599_999_999, .cyan),
            (600_000_000, .green), (999_999_999, .green),
            (1_000_000_000, .yellow), (1_999_999_999, .yellow),
            (2_000_000_000, .red), (4_000_000_000, .red), (.max, .red),
        ]
        for (tokens, expected) in cases {
            XCTAssertEqual(MonthHeatmapBand.band(for: tokens), expected, "\(tokens) Token")
        }
    }

    func testOrdinaryDaysStayVisibleAlongsideAnExtremePeak() {
        let values: [Int64] = [0, 300_000_000, 700_000_000, 800_000_000, 4_000_000_000]
        XCTAssertEqual(values.map(MonthHeatmapBand.band(for:)), [.zero, .cyan, .green, .green, .red])
    }

    func testRangeLabelsUseTheSameBoundariesAsClassification() {
        XCTAssertEqual(MonthHeatmapBand.allCases.count, 7)
        XCTAssertEqual(MonthHeatmapBand.lightBlue.rangeLabel, "非零，不足1亿 Token")
        XCTAssertEqual(MonthHeatmapBand.green.rangeLabel, "6亿至不足10亿 Token")
        XCTAssertEqual(MonthHeatmapBand.yellow.rangeLabel, "10亿至不足20亿 Token")
        XCTAssertEqual(MonthHeatmapBand.red.rangeLabel, "20亿及以上 Token")
        XCTAssertEqual(MonthHeatmapBand.green.rangeLabel(strings: .init(language: .en)), "600M to under 1B tokens")
        for band in MonthHeatmapBand.allCases {
            XCTAssertEqual(MonthHeatmapBand.band(for: band.minimumTokens), band)
        }
    }

    func testBundledColorsKeepAllSixPositiveBandsAndUseNewZeroInBothThemes() {
        let dark: [UInt32] = [0x181D26, 0x4D7C97, 0x4C8DD8, 0x2BA2B5, 0x45B68B, 0xD0AD48, 0xF4A5A0]
        let light: [UInt32] = [0xECEFF4, 0x5289AC, 0x3476BE, 0x00798F, 0x087559, 0x866200, 0xB82F39]
        XCTAssertEqual(MonthHeatmapBand.allCases.map { $0.color(in: .dark) }, dark.map(Color.init(hex:)))
        XCTAssertEqual(MonthHeatmapBand.allCases.map { $0.color(in: .light) }, light.map(Color.init(hex:)))
    }

    func testEveryPositiveBandContrastsWithZeroAndThePanelInBothThemes() throws {
        for theme in [MBTheme.dark, .light] {
            for band in MonthHeatmapBand.allCases where band != .zero {
                for background in [MonthHeatmapBand.zero.color(in: theme), theme.surface2, theme.surface, theme.bg] {
                    let foreground = try luminance(band.color(in: theme), over: background)
                    let backdrop = try luminance(background)
                    let contrast = (max(foreground, backdrop) + 0.05) / (min(foreground, backdrop) + 0.05)
                    XCTAssertGreaterThanOrEqual(contrast, 3, "\(band) 必须与零用量和面板背景清楚区分")
                }
            }
        }
    }

    private func luminance(_ color: Color, over background: Color? = nil) throws -> Double {
        let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        let backdrop = try background.map { try XCTUnwrap(NSColor($0).usingColorSpace(.sRGB)) }
        let alpha = rgb.alphaComponent
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent * alpha + (backdrop?.redComponent ?? 0) * (1 - alpha))
            + 0.7152 * linear(rgb.greenComponent * alpha + (backdrop?.greenComponent ?? 0) * (1 - alpha))
            + 0.0722 * linear(rgb.blueComponent * alpha + (backdrop?.blueComponent ?? 0) * (1 - alpha))
    }
}
