import Foundation
import TokenMeterCore

struct PopoverQuotaReport: Decodable {
    let localDevice: String?
    let groups: [Account]?
    let accounts: [Account]?

    struct Account: Decodable {
        let provider: String
        let hash: String?
        let label: String
        let devices: [Device]?
        let windows: [Window]?
        let balances: [Balance]?
    }

    struct Balance: Decodable {
        let label: String?
        let amount: String
        let unit: String?
        let isCredit: Bool?
        let valuation: Valuation?
        let modelPlan: ModelPlan?

        func hasCredits(for provider: String) -> Bool {
            let unit = unit?.trimmingCharacters(in: .whitespacesAndNewlines)
            let credit = isCredit ?? (UsageFormatter.isCreditUnit(unit)
                || (provider == "codex" && label == "余额" && (unit ?? "").isEmpty))
            guard credit, let quantity = Double(amount.replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
            return quantity.isFinite && quantity > 0
        }
    }

    struct Device: Decodable {
        let id: String?
    }

    struct Window: Decodable {
        let id: String
        let label: String
        let remainingPercent: Double?
        let resetAt: String?
        let readingAt: String?
        let conflict: Bool?
        let incomplete: Bool?
        let estimateContext: EstimateContext?
        let valuation: Valuation?
        let modelPlan: ModelPlan?
        let basis: Basis?
        var coalesced: Bool? = nil
    }

    struct EstimateContext: Decodable {
        struct Previous: Decodable {
            let at: String
            let remainingPercent: Double?
            let adjacent: Bool?
        }
        let kind: String
        let from: String?
        let through: String?
        let previous: Previous?
        var issues: [String]? = nil
    }

    struct Valuation: Decodable {
        let costMicros: Int64?
        let fullCostMicros: Int64?
        let tokens: Int64?
        let fullTokens: Int64?
        let samples: [Sample]?
        var step: Double? = nil
        var stepCostMicros: Int64? = nil
        var stepTokens: Int64? = nil
        var segmentComparison: QuotaSegmentComparison? = nil
    }

    struct ModelPlan: Decodable {
        let name: String
        let totalTokens: Int64?
        let totalCostMicros: Int64?
        let allocations: [Allocation]?
        let error: String?
    }

    struct Allocation: Decodable {
        let label: String
        let tokens: Int64?
        let costMicros: Int64?
    }

    struct Basis: Decodable {
        let current: Cycle
        let previous: Cycle?
        let earlier: [Cycle]?
    }

    struct Cycle: Decodable {
        let samples: [Sample]?
        var readings: [EstimateContext.Previous]?
    }

    struct Sample: Decodable {
        struct Model: Decodable {
            let unknownCost: Int64?
        }
        let from: Double
        let to: Double
        let costMicros: Double?
        let costExcluded: Bool?
        var tokens: Int64?
        var tokenExcluded: Bool?
        var historical: Bool?
        var fromAt: String?
        var toAt: String?
        var models: [Model]?
        var issues: [String]? = nil

        var usedHistory: Bool {
            historical == true && ((costMicros != nil && costExcluded != true) || (tokens != nil && tokenExcluded != true))
        }
    }

    static func timestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle().parse(value))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
    }

    func estimate(
        for snapshot: ProviderUsageSnapshot, settings: SettingsSnapshot?, now: Date = Date(),
        accountHash: String? = nil, pool: String? = nil
    ) -> PopoverQuotaEstimate? {
        guard snapshot.status != .error, settings?.providerOverrides.first(where: { $0.providerId == snapshot.providerId })?
            .showPlanInPopover != false else { return nil }
        let isAGY = snapshot.providerId == AntigravityQuota.providerID
        let primary = snapshot.groups.first {
            switch snapshot.providerId {
            case "codex": return $0.id == "codex"
            case AntigravityQuota.providerID: return $0.id == (pool ?? "gemini")
            default: return $0.title == snapshot.displayName
            }
        } ?? (isAGY ? nil : snapshot.groups.first)
        let order = settings?.menuBarAppearance.windowOrder ?? .longFirst
        let metrics = primary?.items.filter {
            $0.kind == .quota && ($0.remainingPercent != nil || $0.usedPercent != nil)
        } ?? []
        guard let primary, let metric = metrics.min(by: { priority($0, order: order) < priority($1, order: order) }),
              let match = currentWindow(for: snapshot, accountHash: accountHash, metric: metric, now: now) else { return nil }
        let label = QuotaDisplayModel.shortWindowLabel(metric)
        let poolName = primary.id == "gemini" ? "Gemini" : primary.title
        return PopoverQuotaEstimate(
            window: match.window, label: isAGY ? poolName + " · " + label : label,
            exhausted: QuotaDisplayModel.remainingPercent(metric) <= 0, account: match.account,
            fresh: now.timeIntervalSince(snapshot.fetchedAt) < QuotaDisplayModel.staleInterval && snapshot.status == .ok,
            shortWindow: (metric.windowDurationMinutes ?? 0) < 24 * 60
        )
    }

    private func priority(_ metric: UsageMetric, order: MenuBarWindowOrder) -> Int {
        guard let duration = metric.windowDurationMinutes, duration > 0 else { return Int.max }
        if order == .shortFirst { return duration }
        let week = 7 * 24 * 60
        return duration <= week ? week - duration : duration
    }

    private func currentWindow(
        for snapshot: ProviderUsageSnapshot, accountHash: String?, metric: UsageMetric, now: Date
    ) -> (account: Account, window: Window)? {
        guard let remaining = metric.remainingPercent ?? metric.usedPercent.map({ 100 - $0 }),
              metric.resetAt.map({ $0 > now }) != false else { return nil }
        let matches = (groups ?? accounts ?? []).compactMap { account -> (Account, Window)? in
            guard account.provider == snapshot.providerId,
                  let window = account.windows?.first(where: { $0.id == metric.id }),
                  let percent = window.remainingPercent, percent.isFinite, remaining.isFinite else { return nil }
            if let localDevice, account.devices?.contains(where: { $0.id == localDevice }) != true { return nil }
            if let accountHash, account.hash != accountHash { return nil }
            if abs(percent - remaining) >= 0.000001 {
                guard snapshot.providerId == "antigravity", window.coalesced == true,
                      localDevice != nil, accountHash?.isEmpty == false,
                      abs(percent - remaining) <= 0.5 + 0.000001,
                      let stamp = Self.timestamp(window.readingAt),
                      floor(stamp.timeIntervalSince1970) == floor(snapshot.fetchedAt.timeIntervalSince1970),
                      let reset = Self.timestamp(window.resetAt), reset == metric.resetAt else { return nil }
            }
            if let text = window.readingAt {
                // The local snapshot can lag a multi-device report, even with an identical reset date.
                guard let stamp = Self.timestamp(text), abs(stamp.timeIntervalSince(snapshot.fetchedAt)) < 1 else { return nil }
            } else if window.estimateContext != nil {
                return nil
            }
            if window.resetAt != nil || metric.resetAt != nil {
                guard let reset = Self.timestamp(window.resetAt), reset > now,
                      let expected = metric.resetAt, abs(expected.timeIntervalSince(reset)) <= 1 else { return nil }
            }
            return (account, window)
        }
        return matches.count == 1 ? matches.first : nil
    }
}

struct PopoverQuotaEstimate {
    enum Source {
        case window, credits, exhausted
    }

    struct Model {
        let label: String
        let tokens: Int64
    }

    let windowLabel: String
    let fullTokens: Int64?
    let fullCostMicros: Int64?
    let windowTokens: Int64?
    let windowCostMicros: Int64?
    let historical: Bool
    let historyDates: [Date]
    let shortWindow: Bool
    let previous: PopoverQuotaReport.EstimateContext.Previous?
    let collecting: Bool
    let unknownPrice: Bool
    let unknownTokens: Bool
    let issueCodes: [String]
    let summaryIssueCodes: [String]
    let stepBasis: QuotaEstimateBasis?
    let comparison: QuotaSegmentComparison?
    let source: Source
    private let projection: Projection?

    var availableCostMicros: Int64? { projection?.availableCostMicros }
    var tokens: Int64? { projection?.tokens }
    var planName: String? { projection?.planName }
    var models: [Model] { projection?.models ?? [] }
    var isMutedSummaryIssue: Bool { !summaryIssueCodes.contains(where: QuotaEstimateIssue.isActionableFault) }

    init?(
        window: PopoverQuotaReport.Window, label: String, exhausted: Bool, account: PopoverQuotaReport.Account,
        fresh: Bool, shortWindow: Bool
    ) {
        let context = window.estimateContext
        let conflict = window.conflict == true || context?.issues?.contains(QuotaEstimateIssue.readingConflict.rawValue) == true
        let estimated = context == nil || context?.kind == "current" || context?.kind == "historical"
        let value = estimated && !conflict ? window.valuation : nil
        windowTokens = value?.tokens
        windowCostMicros = value?.costMicros
        fullTokens = value?.fullTokens
        fullCostMicros = value?.fullCostMicros
        let hasEstimate = windowTokens != nil || windowCostMicros != nil || fullTokens != nil || fullCostMicros != nil
        let samples = value?.samples ?? window.basis?.current.samples ?? []
        let borrowed = samples.filter(\.usedHistory)
        let usesHistory = hasEstimate && (context?.kind == "historical" || (context == nil && !borrowed.isEmpty))
        historical = usesHistory
        let dates = [context?.from, context?.through].compactMap(PopoverQuotaReport.timestamp)
        historyDates = dates.isEmpty
            ? borrowed.flatMap { [$0.fromAt, $0.toAt] }.compactMap(PopoverQuotaReport.timestamp).sorted() : dates
        self.shortWindow = shortWindow
        let issues = context?.issues ?? window.basis?.current.samples?.flatMap { $0.issues ?? [] } ?? []
        issueCodes = conflict ? issues + [QuotaEstimateIssue.readingConflict.rawValue] : issues
        summaryIssueCodes = QuotaEstimateIssue.summaryCodes(from: issueCodes, hasEstimate: hasEstimate)
        let missingPrice = QuotaEstimateIssue.missingPrice.rawValue
        let hasMissingPrice = issues.contains(missingPrice) || samples.contains { sample in
            sample.issues?.contains(missingPrice) == true || sample.models?.contains { ($0.unknownCost ?? 0) > 0 } == true
        }
        unknownPrice = value?.costMicros == nil && hasMissingPrice && (hasEstimate || summaryIssueCodes.isEmpty)
        let missingUsage = QuotaEstimateIssue.missingUsage.rawValue
        unknownTokens = value != nil && windowTokens == nil && (value?.samples ?? []).contains { sample in
            guard (sample.historical == true) == usesHistory, sample.costExcluded != true,
                  let cost = sample.costMicros else { return false }
            if let from = context?.from, let through = context?.through,
               sample.fromAt != from || sample.toAt != through { return false }
            return sample.tokenExcluded == true ? sample.issues?.contains(missingUsage) == true
                : sample.tokens == nil && cost > 0
        }
        let lastReading = context == nil ? window.basis?.previous?.readings?.last : context?.previous
        previous = hasEstimate ? nil : lastReading
        collecting = fresh && !exhausted && context?.kind == "first" && window.incomplete != true &&
            window.valuation == nil && previous == nil && window.basis?.previous == nil &&
            window.basis?.earlier?.isEmpty != false && issueCodes.isEmpty && !unknownPrice
        if exhausted && account.provider != AntigravityQuota.providerID {
            projection = (account.balances ?? []).lazy.filter {
                $0.hasCredits(for: account.provider)
            }.compactMap {
                Projection(valuation: $0.valuation, plan: $0.modelPlan, usesCredits: true)
            }.first
            source = projection == nil ? .exhausted : .credits
        } else {
            projection = Projection(valuation: value, plan: window.modelPlan)
            source = exhausted ? .exhausted : .window
        }
        guard exhausted || hasEstimate || collecting || unknownPrice || !summaryIssueCodes.isEmpty ||
                PopoverQuotaReport.timestamp(previous?.at) != nil else { return nil }
        windowLabel = label
        if let context, context.kind == "current", let value {
            let basisSamples = (value.samples ?? []).filter { $0.historical != true }.map {
                QuotaEstimateBasis.Sample(from: $0.from, to: $0.to, fromAt: $0.fromAt, toAt: $0.toAt,
                                          costMicros: $0.costExcluded == true ? nil : $0.costMicros.flatMap { Int64(exactly: $0) },
                                          tokens: $0.tokenExcluded == true ? nil : $0.tokens)
            }
            stepBasis = QuotaEstimateBasis(step: value.step, from: context.from, through: context.through,
                                          costMicros: value.stepCostMicros, tokens: value.stepTokens, samples: basisSamples)
        } else {
            stepBasis = nil
        }
        if fresh, !historical, fullCostMicros != nil, let candidate = value?.segmentComparison, candidate.isValid {
            comparison = candidate
        } else {
            comparison = nil
        }
    }

    private struct Projection {
        let availableCostMicros: Int64?
        let tokens: Int64?
        let planName: String?
        let models: [Model]

        init?(valuation: PopoverQuotaReport.Valuation?, plan: PopoverQuotaReport.ModelPlan?,
              usesCredits: Bool = false) {
            guard let valuation else { return nil }
            availableCostMicros = valuation.costMicros
            let factor: Double?
            if let availableCostMicros, let cost = plan?.totalCostMicros,
               cost > 0, plan?.error?.isEmpty != false {
                factor = Double(availableCostMicros) / Double(cost)
            } else {
                factor = nil
            }
            // The CLI prices the plan. Scale its quantities to the remaining share of that budget.
            let modeledTokens = Self.remainingTokens(plan?.totalTokens, factor: factor)
            tokens = usesCredits ? modeledTokens ?? valuation.tokens : valuation.tokens
            guard tokens != nil || availableCostMicros != nil else { return nil }
            planName = modeledTokens == nil ? nil : plan?.name
            if let allocations = plan?.allocations, modeledTokens != nil, (1...2).contains(allocations.count) {
                models = allocations.enumerated().sorted {
                    let left = $0.element.costMicros ?? 0
                    let right = $1.element.costMicros ?? 0
                    return left == right ? $0.offset < $1.offset : left > right
                }.compactMap { entry in
                    Self.remainingTokens(entry.element.tokens, factor: factor).map {
                        Model(label: entry.element.label, tokens: $0)
                    }
                }
            } else {
                models = []
            }
        }

        private static func remainingTokens(_ count: Int64?, factor: Double?) -> Int64? {
            guard let count, let factor else { return nil }
            return positive(Int64(exactly: (Double(count) * factor).rounded()))
        }

        private static func positive(_ value: Int64?) -> Int64? {
            guard let value, value > 0 else { return nil }
            return value
        }
    }
}
