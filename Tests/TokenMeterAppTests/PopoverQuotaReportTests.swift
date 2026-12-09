import AppKit
import Foundation
import SwiftUI
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

final class PopoverQuotaReportTests: XCTestCase {
    func testDecodesGoReportAndUsesLocalAccountsMainWindow() throws {
        let value = try report()
        XCTAssertEqual(value.groups?.first?.hash, "remote")
        XCTAssertEqual(value.groups?.last?.label, "Local login")
        XCTAssertEqual(value.accounts?.count, 0)
        let estimate = try XCTUnwrap(value.estimate(for: snapshot(), settings: nil))
        XCTAssertEqual(estimate.windowLabel, "7d")
        XCTAssertEqual(estimate.tokens, 172_000_000)
        XCTAssertEqual(estimate.availableCostMicros, 88_000_000)
        XCTAssertEqual(estimate.fullCostMicros, 142_000_000)
        XCTAssertEqual(estimate.planName, "Default mix")
        XCTAssertEqual(estimate.models.map(\.label), ["Opus", "Sonnet"])
        XCTAssertEqual(estimate.models.map(\.tokens), [65_000_000, 107_000_000])

        let short = try XCTUnwrap(value.estimate(for: snapshot(), settings: settings(order: "shortFirst")))
        XCTAssertEqual(short.windowLabel, "5h")
        XCTAssertEqual(short.tokens, 5_000_000)
        XCTAssertNil(short.comparison)
        XCTAssertNil(value.estimate(for: snapshot(), settings: try settings(showPlan: false)))
        XCTAssertNotNil(value.estimate(for: snapshot(), settings: try settings(showPlan: true)))
        XCTAssertNil(value.estimate(
            for: snapshot(), settings: nil, now: Date(timeIntervalSince1970: 4_103_000_000)
        ))
    }

    func testAlignedFourRoundComparisonMatchesDesktopFilteringAndThreshold() throws {
        let expected: [(segment: Double, delta: Double, shrink: Bool)] = [
            (86, -14, true), (90, -10, true), (91, -9, false), (102, 2, false)
        ]
        for scenario in expected {
            let report = try report(segment: scenario.segment)
            let comparison = try XCTUnwrap(report.estimate(for: snapshot(), settings: nil)?.comparison)
            XCTAssertEqual(comparison.referenceRounds, 4)
            XCTAssertEqual(comparison.deltaPercent, scenario.delta, accuracy: 0.000001)
            XCTAssertEqual(comparison.isShrink, scenario.shrink)
        }
        let unmatched = #"{"samples":[{"from":5,"to":10,"costMicros":100},{"from":15,"to":20,"costMicros":100}]}"#
        let insufficient = try report(earlier: [unmatched])
        XCTAssertNil(insufficient.estimate(for: snapshot(), settings: nil)?.comparison)
        let zero = #"{"samples":[{"from":0,"to":5,"costMicros":0},{"from":5,"to":10,"costMicros":0}]}"#
        let noBaseline = try report(previous: zero, earlier: [zero, zero, zero])
        XCTAssertNil(noBaseline.estimate(for: snapshot(), settings: nil)?.comparison)
    }

    func testShiftedQuotaRoundsWeightPartialOverlapsAndClassifyTheDelta() throws {
        let previous = cycle(start: 0.41746, costs: [80, 110, 120])
        let earlier = cycle(start: 1.25, costs: [70, 100, 150])
        // Each historical round overlaps a different length (14.58254 and 13.75).
        // The overlap drops the earliest part of current and the latest part of each reference.
        let cases: [(multiplier: Double, delta: Double, shrink: Bool, stable: Bool)] = [
            (0.85, -12.4104762854, true, false),
            (1, 3.0464984878, false, true),
            (1.2, 23.6557981853, false, false)
        ]
        for scenario in cases {
            let current = cycle(start: 0, costs: [60, 100, 150].map { $0 * scenario.multiplier })
            let basis = PopoverQuotaReport.Basis(current: current, previous: previous, earlier: [earlier])
            let comparison = try XCTUnwrap(PopoverQuotaComparison(basis: basis))
            XCTAssertEqual(comparison.referenceRounds, 2)
            XCTAssertEqual(comparison.deltaPercent, scenario.delta, accuracy: 0.000001)
            XCTAssertEqual(comparison.isShrink, scenario.shrink)
            XCTAssertEqual(comparison.isStable, scenario.stable)
        }
    }

    func testQuotaRoundNeedsTwoStepsOfOverlapWithinTolerance() throws {
        let current = cycle(start: 0, costs: [120, 120, 120])
        let previous = cycle(start: 0, costs: [100, 100])
        let withinTolerance = cycle(start: 5.0000005, costs: [100, 100])
        let belowTolerance = cycle(start: 5.000002, costs: [1_000, 1_000])
        let basis = PopoverQuotaReport.Basis(
            current: current, previous: previous, earlier: [withinTolerance, belowTolerance]
        )
        let comparison = try XCTUnwrap(PopoverQuotaComparison(basis: basis))
        XCTAssertEqual(comparison.referenceRounds, 2)
        XCTAssertEqual(comparison.deltaPercent, 20, accuracy: 0.000001)

        let insufficient = PopoverQuotaReport.Basis(current: current, previous: previous, earlier: [belowTolerance])
        XCTAssertNil(PopoverQuotaComparison(basis: insufficient))
    }

    func testZeroCostReferenceDoesNotCountAsAComparableRound() throws {
        let current = cycle(start: 0, costs: [120, 120, 120])
        let valid = cycle(start: 0, costs: [100, 100, 100])
        let zero = cycle(start: 0, costs: [0, 0, 0])
        let basis = PopoverQuotaReport.Basis(current: current, previous: valid, earlier: [zero, valid])
        let comparison = try XCTUnwrap(PopoverQuotaComparison(basis: basis))
        XCTAssertEqual(comparison.referenceRounds, 2)
        XCTAssertEqual(comparison.deltaPercent, 20, accuracy: 0.000001)

        let insufficient = PopoverQuotaReport.Basis(current: current, previous: valid, earlier: [zero])
        XCTAssertNil(PopoverQuotaComparison(basis: insufficient))
    }

    func testExhaustedWindowUsesValuedCreditsFromTheSameAccount() throws {
        let unusedCredits = #"{"amount":"15","isCredit":true}"#
        let wallet = #"{"amount":"100","unit":"USD","valuation":{"costMicros":999000000}}"#
        let positiveCredits = #"""
        {"amount":"1,250.5","unit":"Credits","isCredit":true,"valuation":{"costMicros":61000000,"tokens":70000000},
         "modelPlan":{"name":"Credit plan","totalCostMicros":122000000,"totalTokens":200000000,
            "allocations":[{"label":"GPT-6.2-Sol","tokens":0},{"label":"Gemini","tokens":200000000}]}}
        """#
        let value = try report(remaining: 0, balances: [unusedCredits, wallet, positiveCredits])
        let estimate = try XCTUnwrap(value.estimate(for: snapshot(remaining: 0), settings: nil))
        XCTAssertEqual(estimate.source, .credits)
        XCTAssertEqual(estimate.tokens, 100_000_000)
        XCTAssertEqual(estimate.availableCostMicros, 61_000_000)
        XCTAssertEqual(estimate.fullCostMicros, 142_000_000)
        XCTAssertEqual(estimate.planName, "Credit plan")
        XCTAssertEqual(estimate.models.map(\.label), ["Gemini"])
        XCTAssertEqual(estimate.models.map(\.tokens), [100_000_000])
        XCTAssertEqual(estimate.comparison?.referenceRounds, 4)

        let creditsByUnit = #"{"amount":"5","unit":"points","valuation":{"tokens":2000000}}"#
        let withObservedTokens = try report(remaining: 0, balances: [creditsByUnit])
        let observed = try XCTUnwrap(withObservedTokens.estimate(for: snapshot(remaining: 0), settings: nil))
        XCTAssertEqual(observed.source, .credits)
        XCTAssertEqual(observed.tokens, 2_000_000)
        XCTAssertNil(observed.availableCostMicros)
        XCTAssertTrue(observed.models.isEmpty)
    }

    func testExhaustedWindowOnlyKeepsFullEstimateAndTrendWithoutValuedCredits() throws {
        let unusableBalances = [
            #"{"amount":"50","unit":"credits"}"#,
            #"{"amount":"0","isCredit":true,"valuation":{"costMicros":999000000}}"#,
            #"{"amount":"-20","isCredit":true,"valuation":{"tokens":99000000}}"#,
            #"{"amount":"50","unit":"credits","isCredit":false,"valuation":{"tokens":99000000}}"#,
            #"{"amount":"18","isCredit":true,"valuation":{"costMicros":0,"tokens":0}}"#
        ]
        for balances in [[], unusableBalances] {
            let value = try report(remaining: -1, balances: balances)
            let estimate = try XCTUnwrap(value.estimate(for: snapshot(), settings: nil))
            XCTAssertEqual(estimate.source, .exhausted)
            XCTAssertNil(estimate.tokens)
            XCTAssertNil(estimate.availableCostMicros)
            XCTAssertNil(estimate.planName)
            XCTAssertTrue(estimate.models.isEmpty)
            XCTAssertEqual(estimate.fullCostMicros, 142_000_000)
            XCTAssertTrue(estimate.comparison?.isShrink == true)
        }
    }

    func testNewlyExhaustedSnapshotDoesNotShowStaleIncludedQuotaEstimate() throws {
        let value = try report()
        let estimate = try XCTUnwrap(value.estimate(for: snapshot(remaining: 0), settings: nil))
        XCTAssertEqual(estimate.source, .exhausted)
        XCTAssertNil(estimate.availableCostMicros)
        XCTAssertTrue(estimate.models.isEmpty)
    }

    @MainActor
    func testQuotaCardReservesSpaceForEstimateOnlyWhenExpanded() throws {
        let quota = snapshot()
        let estimate = try XCTUnwrap(report().estimate(for: quota, settings: nil))
        func height(expanded: Bool, estimate: PopoverQuotaEstimate?) -> CGFloat {
            let card = QuotaGroupView(
                snapshot: quota, strings: .chinese, isExpanded: expanded, estimate: estimate,
                displayCurrency: .cny, usdToCny: 7, onToggleExpanded: {}, onRetry: {}
            )
            return NSHostingView(rootView: card.frame(width: 345)).fittingSize.height
        }
        XCTAssertEqual(height(expanded: false, estimate: estimate), height(expanded: false, estimate: nil), accuracy: 0.5)
        XCTAssertGreaterThan(height(expanded: true, estimate: estimate), height(expanded: true, estimate: nil))
    }

    func testBilingualEstimateLabels() throws {
        let shrinking = try XCTUnwrap(report().estimate(for: snapshot(), settings: nil)?.comparison)
        let stable = try XCTUnwrap(report(segment: 102).estimate(for: snapshot(), settings: nil)?.comparison)
        let higher = try XCTUnwrap(report(segment: 112.1).estimate(for: snapshot(), settings: nil)?.comparison)
        let upperThreshold = try XCTUnwrap(report(segment: 110).estimate(for: snapshot(), settings: nil)?.comparison)
        let belowThreshold = try XCTUnwrap(report(segment: 109).estimate(for: snapshot(), settings: nil)?.comparison)
        let english = MenuBarStrings(language: .en)
        let chinese = MenuBarStrings(language: .zhCN)
        XCTAssertEqual(english(.quotaEstimate), "Est.")
        XCTAssertEqual(english(.fullWindow), "Full")
        XCTAssertEqual(chinese(.quotaEstimate), "预计")
        XCTAssertEqual(chinese(.fullWindow), "整窗")
        XCTAssertEqual(english.quotaComparison(shrinking), "-14% vs 4-round avg.")
        XCTAssertEqual(chinese.quotaComparison(shrinking), "较近 4 轮 -14%")
        XCTAssertEqual(english.quotaComparison(stable), "Stable +2%")
        XCTAssertEqual(chinese.quotaComparison(stable), "稳定 +2%")
        XCTAssertEqual(english.quotaComparison(higher), "+12.1% vs 4-round avg.")
        XCTAssertEqual(chinese.quotaComparison(higher), "较近 4 轮 +12.1%")
        XCTAssertEqual(english.quotaComparison(upperThreshold), "+10% vs 4-round avg.")
        XCTAssertEqual(english.quotaComparison(belowThreshold), "Stable +9%")
        XCTAssertFalse(higher.isShrink)
        XCTAssertEqual(chinese(.quotaExhausted), "已用尽")
        XCTAssertEqual(english(.quotaExhausted), "Used up")
        XCTAssertEqual(chinese(.quotaCredits), "积分")
        XCTAssertEqual(english(.quotaCredits), "Credits")
        XCTAssertEqual(chinese(.remaining), "剩余")
        XCTAssertEqual(english(.remaining), "Remaining")
    }

    func testCLIReadsLargeReportAndBoundsTimeout() async throws {
        let home = try makeHome()
        let feed = try makeFeed(in: home)
        let padding = String(repeating: "a", count: 128 * 1024)
        try Data(reportJSON(ignored: padding).utf8).write(to: home.appendingPathComponent("report.json"))
        let report = try await feed.readQuotaReport()
        XCTAssertEqual(report.estimate(for: snapshot(), settings: nil)?.tokens, 172_000_000)
        try Data().write(to: home.appendingPathComponent("slow"))
        do {
            _ = try await feed.readQuotaReport(timeout: 0.1)
            XCTFail("Expected CLI timeout")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("超时"))
        }
    }

    @MainActor
    func testSettingsReloadImmediatelyHidesCachedEstimateAndFailedRefreshKeepsIt() async throws {
        let home = try makeHome()
        let feed = try makeFeed(in: home)
        let data = home.appendingPathComponent("report.json")
        try Data(reportJSON().utf8).write(to: data)
        let databaseURL = home.appendingPathComponent("tokenmeter.sqlite")
        let store = ProviderStore(
            config: ProviderConfigLoader.defaultConfig(), databaseURL: databaseURL, accountFeed: feed
        )
        let native = snapshot()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: feed.snapshotURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoder.encode([native]).write(to: feed.snapshotURL)
        await store.reloadAccountSnapshots()
        for _ in 0..<60 where store.quotaEstimate(for: native) == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(store.quotaEstimate(for: native)?.tokens, 172_000_000)
        let settings = SettingsStore(database: try SQLiteDatabase(path: databaseURL.path))
        try settings.setShowPlanInPopover(false, for: "codex", updatedBy: .electron)
        try Data("{".utf8).write(to: data)
        try store.reloadSettings(expectedVersion: settings.snapshot().version)
        XCTAssertNil(store.quotaEstimate(for: native))
        try settings.setShowPlanInPopover(true, for: "codex", updatedBy: .electron)
        try store.reloadSettings(expectedVersion: settings.snapshot().version)
        let calls = home.appendingPathComponent("requests")
        for _ in 0..<60 where requestCount(calls) < 3 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(requestCount(calls), 3)
        XCTAssertEqual(store.quotaEstimate(for: native)?.tokens, 172_000_000)
        XCTAssertEqual(store.providerSnapshots.first, native)
        store.refreshQuotaReport()
        XCTAssertEqual(requestCount(calls), 3)
    }

    private func requestCount(_ file: URL) -> Int {
        (try? String(contentsOf: file, encoding: .utf8).split(separator: "\n").count) ?? 0
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        return home
    }

    private func makeFeed(in home: URL) throws -> DesktopAccountFeed {
        let executable = home.appendingPathComponent("token-meter")
        let script = #"""
        #!/bin/sh
        set -eu
        [ "$1" = "--home" ] && [ "$3" = "--state" ]
        [ "$4" = "$2/.token-meter/node" ] && [ "$5" = "_quota-report" ]
        echo report >> "$2/requests"
        if [ -f "$2/slow" ]; then exec /bin/sleep 30; fi
        exec /bin/cat "$2/report.json"
        """#
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return DesktopAccountFeed(home: home, executable: executable)
    }

    private func settings(order: String = "longFirst", showPlan: Bool? = nil) throws -> SettingsSnapshot {
        let field = showPlan.map { ",\"showPlanInPopover\":\($0)" } ?? ""
        let json = """
        {"version":1,"providerOverrides":[{"providerId":"codex"\(field)}],
         "menuBarAppearance":{"windowOrder":"\(order)"}}
        """
        return try JSONDecoder().decode(SettingsSnapshot.self, from: Data(json.utf8))
    }

    private func cycle(start: Double, costs: [Double]) -> PopoverQuotaReport.Cycle {
        PopoverQuotaReport.Cycle(samples: costs.enumerated().map { index, cost in
            let from = start + Double(index) * 5
            return PopoverQuotaReport.Sample(from: from, to: from + 5, costMicros: cost, costExcluded: nil)
        })
    }

    private func snapshot(remaining: Double = 62) -> ProviderUsageSnapshot {
        let metrics = [("codex-5h", 300), ("codex-7d", 10_080)].map { id, duration in
            let left = id == "codex-7d" ? remaining : 62
            return UsageMetric(id: id, label: id, kind: .quota, usedPercent: 100 - left, remainingPercent: left,
                               resetText: nil, status: .ok, detail: nil, windowDurationMinutes: duration)
        }
        return ProviderUsageSnapshot(
            providerId: "codex", displayName: "Codex", status: .ok, fetchedAt: Date(timeIntervalSince1970: 1),
            summary: nil, message: nil, groups: [UsageGroup(id: "codex", title: "Codex", subtitle: nil, items: metrics)]
        )
    }

    private func report(segment: Double = 86, previous: String = reference,
                        earlier: [String] = [reference, reference, reference, overflow],
                        remaining: Double = 62, balances: [String] = []) throws -> PopoverQuotaReport {
        try JSONDecoder().decode(
            PopoverQuotaReport.self, from: Data(reportJSON(
                segment: segment, previous: previous, earlier: earlier, remaining: remaining, balances: balances
            ).utf8)
        )
    }

    private static let reference = #"{"samples":[{"from":0,"to":5,"costMicros":100},{"from":5,"to":10,"costMicros":100},{"from":10,"to":15,"costMicros":100},{"from":15,"to":20,"costMicros":999999},{"from":20,"to":25,"costMicros":999999}]}"#
    private static let overflow = #"{"samples":[{"from":0,"to":5,"costMicros":999999},{"from":5,"to":10,"costMicros":999999}]}"#

    private func reportJSON(
        segment: Double = 86, previous: String = reference, earlier: [String] = [reference, reference, reference, overflow],
        remaining: Double = 62, balances: [String] = [], ignored: String = ""
    ) -> String {
        """
        {
          "localDevice":"mac", "accounts":[], "ignored":"\(ignored)",
          "groups":[
            {"provider":"codex","label":"Remote login","hash":"remote","devices":[{"id":"other"}],
             "balances":[{"amount":"99","isCredit":true,"valuation":{"tokens":999000000}}],
             "windows":[{"id":"codex-7d","label":"7d","valuation":{"tokens":800000000}}]},
            {"provider":"codex","label":"Local login","hash":"local","devices":[{"id":"mac"}],
             "balances":[\(balances.joined(separator: ","))],
             "windows":[
              {"id":"codex-5h","label":"5h","resetAt":"2099-12-08T00:00:00Z","valuation":{"tokens":5000000}},
              {"id":"codex-7d","label":"7d","remainingPercent":\(remaining),"resetAt":"2099-12-09T00:00:00Z",
               "valuation":{"costMicros":\(remaining > 0 ? 88_000_000 : 0),"fullCostMicros":142000000,
                            "tokens":\(remaining > 0 ? 123_000_000 : 0)},
               "modelPlan":{"name":"Default mix","id":"default","totalCostMicros":176000000,"totalTokens":344000000,
                 "allocations":[{"label":"Sonnet","tokens":214000000,"costMicros":76000000},
                                {"label":"Opus","tokens":130000000,"costMicros":100000000}]},
               "basis":{"current":{"samples":[
                 {"from":0,"to":5,"costMicros":\(segment)}, {"from":5,"to":10,"costMicros":\(segment)},
                 {"from":10,"to":15,"costMicros":\(segment)}, {"from":15,"to":20,"costMicros":9000,"costExcluded":true},
                 {"from":20,"to":24,"costMicros":9000}, {"from":25,"to":30}, {"from":30,"to":35,"costMicros":-1}
               ]},"previous":\(previous),"earlier":[\(earlier.joined(separator: ","))]}}
            ]}
          ]
        }
        """
    }
}
