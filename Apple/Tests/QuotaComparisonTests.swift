import Foundation

@main
struct QuotaComparisonTests {
    static func main() {
        let current = samples([100, 200, 300])
        let shifted = samples([180, 120, 240], startingAt: 0.417)
        let comparison = compare(current, history: [shifted, Array(shifted.reversed())])
        let overlap = 15 - 0.417
        let expectedCurrent = (600 - 100 * 0.417 / 5) * 100 / overlap
        let expectedReference = (540 - 240 * 0.417 / 5) * 100 / overlap
        expect(comparison?.referenceRounds == 2, "Both offset rounds are comparable")
        expect(close(comparison?.currentMicros, to: expectedCurrent), "Current estimate weights the overlapped fractions")
        expect(close(comparison?.referenceMicros, to: expectedReference), "Reference estimate weights the overlapped fractions")
        expect(close(comparison?.deltaPercent, to: (expectedCurrent / expectedReference - 1) * 100), "Offset delta")

        let twoSegments = Array(current.prefix(2))
        let aligned = samples([100, 100])
        expect(compare(twoSegments, history: [shifted, shifted]) == nil, "Two shifted samples with under 10% overlap are insufficient")
        expect(compare(current, history: [shifted]) == nil, "At least two comparable rounds are required")
        expect(compare(current, history: [shifted, samples([0, 0, 0])]) == nil, "A zero-price reference round is invalid")
        expect(compare(current, history: [shifted, [shifted[0], sample(from: 5.417, to: 10.417, cost: 100, excluded: true), shifted[2]]]) == nil,
               "Excluded pricing does not count toward overlap")
        expect(compare(twoSegments, history: [aligned, aligned])?.referenceMicros == 2_000, "Exactly 10% aligned overlap is sufficient")

        let prior = [aligned, aligned, aligned, aligned, samples([1_000, 1_000])]
        let shrink = compare(samples([90, 90]), history: prior)
        expect(shrink?.referenceRounds == 4 && shrink?.isShrink == true, "Use at most four rounds and keep the -10% threshold")
        expect(compare(samples([91, 91]), history: prior)?.isStable == true, "Amounts inside ±10% are stable")
        expect(compare(samples([110, 110]), history: prior)?.isStable == false, "Keep the +10% threshold")
        print("PASS quota comparison: fractional overlap, coverage minimum, exclusions, four-round cap and thresholds")
        testSampleModelCacheHitRate()
        testQuotaLabels()
    }

    private static func testSampleModelCacheHitRate() {
        func sampleModels(_ rates: [Double?]) -> [QuotaWindowUsage.Model]? {
            let samples = rates.enumerated().map { index, rate in
                let from = Double(index * 5)
                return QuotaValuation.Sample(
                    from: from, to: from + 5, fromAt: "2026-12-09T08:00:00Z", toAt: "2026-12-09T09:00:00Z",
                    costMicros: 10, tokens: 100, costExcluded: nil, tokenExcluded: nil, historical: nil, cacheHitRate: nil,
                    models: [.init(model: "claude-opus", tokens: 100, costMicros: 10, unknownCost: nil, cacheHitRate: rate)]
                )
            }
            let intervals = QuotaSampleInterval.intervals(samples)
            expect(intervals.count == 1, "Adjacent samples with the same observations merge")
            return intervals.first?.models
        }
        expect(sampleModels([0.912])?.first?.cacheHitRate == 0.912, "One sample preserves the model cache hit rate")
        expect(sampleModels([0])?.first?.cacheHitRate == 0, "A measured zero is preserved")
        let merged = sampleModels([0.912, 0.9120002])?.first
        expect(merged?.cacheHitRate == 0.912 && merged?.tokens == 200 && merged?.costMicros == 20,
               "Matching cache rates are preserved alongside merged usage")
        expect(sampleModels([0.912, 0.910])?.first?.cacheHitRate == nil, "Different rates stay unknown")
        expect(sampleModels([0.912, nil])?.first?.cacheHitRate == nil, "Missing input leaves the merged rate unknown")
        expect(sampleModels([1.01])?.first?.cacheHitRate == nil, "Invalid rates are ignored")
        expect(sampleModels([0.912, 0.9120008, 0.9119992])?.first?.cacheHitRate == nil,
               "The full span of rates must agree across multiple samples")
        print("PASS sample model cache rates: single, matching, mixed, missing and invalid slices")
    }

    private static func testQuotaLabels() {
        let first = UsageReport.Quota(provider: "codex", account: "a", observedAt: "", suppliedLabel: "first@example.invalid")
        let second = UsageReport.Quota(provider: "codex", account: "b", observedAt: "", suppliedLabel: "second@example.invalid")
        let alias = UsageReport.Quota(provider: "codex", account: "c", observedAt: "", suppliedLabel: "主账号")
        let report = UsageReport(devices: [], agents: [], quotas: [first, second, alias],
                                 tokens: 0, costMicros: 0, unknownCost: 0, unknownTokens: 0)
        expect(report.quotaLabel(first, among: [first]) == nil, "A single Codex email has no visible label")
        expect(report.quotaLabel(first, among: [second, first]) == tr("账号 \(String(describing: 1))"), "First email uses a compact ordinal")
        expect(report.quotaLabel(second, among: [second, first]) == tr("账号 \(String(describing: 2))"), "Second email uses a distinct ordinal")
        expect(report.quotaLabel(alias, among: [alias]) == "主账号", "A single alias is preserved")
        expect(report.quotaLabel(alias, among: [first, alias]) == "主账号", "An alias still identifies an account among peers")
        print("PASS quota labels: single email hidden, multiple email ordinals and custom aliases")
    }

    private static func compare(_ current: [QuotaValuation.Sample], history: [[QuotaValuation.Sample]]) -> QuotaComparison? {
        QuotaComparison(.init(current: .init(readings: [], samples: current),
                              previous: history.first.map { .init(readings: [], samples: $0) },
                              earlier: history.dropFirst().map { .init(from: "", through: "", samples: $0) }))
    }

    private static func samples(_ costs: [Int64], startingAt start: Double = 0) -> [QuotaValuation.Sample] {
        costs.enumerated().map { index, cost in
            let lower = start + Double(index) * 5
            return sample(from: lower, to: lower + 5, cost: cost)
        }
    }

    private static func sample(from: Double, to: Double, cost: Int64, excluded: Bool? = nil) -> QuotaValuation.Sample {
        .init(from: from, to: to, fromAt: nil, toAt: nil, costMicros: cost, tokens: nil,
              costExcluded: excluded, tokenExcluded: nil, historical: nil, cacheHitRate: nil, models: nil)
    }

    private static func close(_ actual: Double?, to expected: Double) -> Bool {
        actual.map { abs($0 - expected) < 0.000001 } ?? false
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            print("FAIL: \(message)")
            exit(1)
        }
    }
}
