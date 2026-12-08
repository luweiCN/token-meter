import Foundation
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

    func testFourRoundComparisonMatchesDesktopFilteringAndThreshold() throws {
        let expected: [(segment: Int, delta: Double, shrink: Bool)] = [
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

    func testBilingualEstimateLabels() throws {
        let shrinking = try XCTUnwrap(report().estimate(for: snapshot(), settings: nil)?.comparison)
        let stable = try XCTUnwrap(report(segment: 102).estimate(for: snapshot(), settings: nil)?.comparison)
        let english = MenuBarStrings(language: .en)
        let chinese = MenuBarStrings(language: .zhCN)
        XCTAssertEqual(english(.quotaEstimate), "Est.")
        XCTAssertEqual(english(.fullWindow), "Full")
        XCTAssertEqual(chinese(.quotaEstimate), "预计")
        XCTAssertEqual(chinese(.fullWindow), "整窗")
        XCTAssertEqual(english.quotaComparison(shrinking), "-14% vs 4-round avg.")
        XCTAssertEqual(chinese.quotaComparison(shrinking), "较近4轮 -14%")
        XCTAssertEqual(english.quotaComparison(stable), "Stable +2%")
        XCTAssertEqual(chinese.quotaComparison(stable), "稳定 +2%")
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

    private func snapshot() -> ProviderUsageSnapshot {
        let metrics = [("codex-5h", 300), ("codex-7d", 10_080)].map { id, duration in
            UsageMetric(id: id, label: id, kind: .quota, usedPercent: 38, remainingPercent: 62,
                        resetText: nil, status: .ok, detail: nil, windowDurationMinutes: duration)
        }
        return ProviderUsageSnapshot(
            providerId: "codex", displayName: "Codex", status: .ok, fetchedAt: Date(timeIntervalSince1970: 1),
            summary: nil, message: nil, groups: [UsageGroup(id: "codex", title: "Codex", subtitle: nil, items: metrics)]
        )
    }

    private func report(segment: Int = 86, previous: String = reference,
                        earlier: [String] = [reference, reference, reference, overflow]) throws -> PopoverQuotaReport {
        try JSONDecoder().decode(
            PopoverQuotaReport.self, from: Data(reportJSON(segment: segment, previous: previous, earlier: earlier).utf8)
        )
    }

    private static let reference = #"{"samples":[{"from":0,"to":5,"costMicros":100},{"from":5,"to":10,"costMicros":100},{"from":10,"to":15,"costMicros":100},{"from":15,"to":20,"costMicros":999999},{"from":20,"to":25,"costMicros":999999}]}"#
    private static let overflow = #"{"samples":[{"from":0,"to":5,"costMicros":999999},{"from":5,"to":10,"costMicros":999999}]}"#

    private func reportJSON(segment: Int = 86, previous: String = reference,
                            earlier: [String] = [reference, reference, reference, overflow], ignored: String = "") -> String {
        """
        {
          "localDevice":"mac", "accounts":[], "ignored":"\(ignored)",
          "groups":[
            {"provider":"codex","label":"Remote login","hash":"remote","devices":[{"id":"other"}],
             "windows":[{"id":"codex-7d","label":"7d","valuation":{"tokens":800000000}}]},
            {"provider":"codex","label":"Local login","hash":"local","devices":[{"id":"mac"}],
             "windows":[
              {"id":"codex-5h","label":"5h","resetAt":"2099-12-08T00:00:00Z","valuation":{"tokens":5000000}},
              {"id":"codex-7d","label":"7d","remainingPercent":62,"resetAt":"2099-12-09T00:00:00Z",
               "valuation":{"costMicros":88000000,"fullCostMicros":142000000,"tokens":123000000},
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
