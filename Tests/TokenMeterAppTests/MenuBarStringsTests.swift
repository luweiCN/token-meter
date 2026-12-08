import Foundation
import SwiftUI
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

@MainActor
final class MenuBarStringsTests: XCTestCase {
    func testExplicitAndSystemLanguages() {
        let chinese = MenuBarStrings(language: .zhCN, preferredLanguages: ["en-US"])
        let english = MenuBarStrings(language: .en, preferredLanguages: ["zh-Hans"])
        XCTAssertEqual(chinese.locale.identifier, "zh_CN")
        XCTAssertEqual(english.locale.identifier, "en_US")
        XCTAssertEqual(MenuBarStrings(language: .system, preferredLanguages: ["zh-Hant-TW"]), chinese)
        XCTAssertEqual(MenuBarStrings(language: .system, preferredLanguages: ["en-GB", "zh-CN"]), english)
        XCTAssertEqual(MenuBarStrings(language: .system, preferredLanguages: ["ja-JP"]), english)
        XCTAssertEqual(MenuBarStrings(language: .system, preferredLanguages: []), english)

        for key in MenuBarStrings.Key.allCases {
            XCTAssertFalse(chinese(key).isEmpty)
            XCTAssertFalse(english(key).isEmpty)
            XCTAssertNotEqual(chinese(key), english(key))
        }
        XCTAssertEqual(chinese(.openApp), "打开应用")
        XCTAssertEqual(english(.openApp), "Open App")
        XCTAssertEqual(english.sessions(1), "1 session")
        XCTAssertEqual(english.sessions(2), "2 sessions")
    }

    func testDatesAndTimesUseTheResolvedLanguage() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-09T11:04:00Z"))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let style = Date.FormatStyle(timeZone: utc)
            .month(.wide).day().weekday(.wide).hour().minute()
        let chinese = MenuBarStrings(language: .zhCN).date(date, style)
        let english = MenuBarStrings(language: .en).date(date, style)
        XCTAssertTrue(chinese.contains("12月"))
        XCTAssertTrue(chinese.contains("星期三"))
        XCTAssertTrue(english.contains("December"))
        XCTAssertTrue(english.contains("Wednesday"))
        XCTAssertTrue(english.contains("AM"))
        XCTAssertFalse(chinese.contains("AM"))
    }

    func testQuotaNotificationsUseBothLanguages() {
        let event = UsageNotificationEvent.quotaThresholdCrossed(
            providerId: "qoder-cli", providerName: "Qoder CLI", metricLabel: "套餐", usedPercent: 85, thresholdPercent: 80
        )
        let chinese = UsageNotificationCenter.content(for: event, strings: .init(language: .zhCN))
        let english = UsageNotificationCenter.content(for: event, strings: .init(language: .en))
        XCTAssertEqual(chinese.title, "Qoder CLI 额度提醒")
        XCTAssertEqual(chinese.body, "套餐 已用 85%，已达 80% 提醒阈值")
        XCTAssertEqual(english.title, "Qoder CLI quota alert")
        XCTAssertEqual(english.body, "Plan: 85% used · 80% alert threshold")
    }

    func testCreditBalancesUseTheSelectedLanguage() throws {
        let balance = AccountCredits.codex(.amount(1))
        let chinese = try XCTUnwrap(balance.displayBalance(strings: .init(language: .zhCN)))
        let english = try XCTUnwrap(balance.displayBalance(strings: .init(language: .en)))
        XCTAssertEqual(chinese.help, "账户余额 1 积分")
        XCTAssertEqual(english.help, "Account balance 1 credit")
    }

    func testMenuBarPopoverColorsMatchDesktopTokens() {
        assertPalette(.dark, [
            0x0B0D11, 0x12161D, 0x181D26, 0xF1F5F9, 0x94A3B8, 0x738299,
            0x222936, 0x22D3EE, 0x04151C, 0x34D399, 0xFBBF24, 0xF87171,
        ], tintWarn: Color(hex: 0xFBBF24).opacity(0.10), tintDanger: Color(hex: 0xF87171).opacity(0.11))
        assertPalette(.light, [
            0xF5F6F8, 0xFFFFFF, 0xF0F2F5, 0x0F172A, 0x475569, 0x64748B,
            0xE3E7EE, 0x0891B2, 0xFFFFFF, 0x059669, 0xB45309, 0xDC2626,
        ], tintWarn: Color(hex: 0xD97706).opacity(0.09), tintDanger: Color(hex: 0xDC2626).opacity(0.08))
    }

    func testDataTintsAndQuotaColorsMatchBothThemes() {
        XCTAssertEqual(MBTheme.dark.cost, Color(hex: 0xA78BFA))
        XCTAssertEqual(MBTheme.light.cost, Color(hex: 0x7C3AED))
        for (theme, alpha) in [(MBTheme.dark, 0.12), (.light, 0.10)] {
            XCTAssertEqual(theme.tintAccent, theme.accent.opacity(alpha))
            XCTAssertEqual(theme.tintCost, theme.cost.opacity(alpha))
            XCTAssertEqual(theme.tintOk, theme.ok.opacity(alpha))
            XCTAssertEqual(theme.quotaColors(.ok).stroke, theme.ok)
            XCTAssertEqual(theme.quotaColors(.ok).tint, theme.tintOk)
            XCTAssertEqual(theme.quotaColors(.warning).stroke, theme.warn)
            XCTAssertEqual(theme.quotaColors(.warning).tint, theme.tintWarn)
            XCTAssertEqual(theme.quotaColors(.bad).stroke, theme.danger)
            XCTAssertEqual(theme.quotaColors(.bad).tint, theme.tintDanger)
        }
    }

    private func assertPalette(_ theme: MBTheme, _ rgb: [UInt32], tintWarn: Color, tintDanger: Color) {
        XCTAssertEqual([
            theme.bg, theme.surface, theme.surface2, theme.fg, theme.fg2, theme.muted,
            theme.border, theme.accent, theme.onAccent, theme.ok, theme.warn, theme.danger,
        ], rgb.map(Color.init(hex:)))
        XCTAssertEqual(theme.tintWarn, tintWarn)
        XCTAssertEqual(theme.tintDanger, tintDanger)
    }
}
