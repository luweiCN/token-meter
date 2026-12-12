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
    }

    struct Valuation: Decodable {
        let costMicros: Int64?
        let fullCostMicros: Int64?
        let tokens: Int64?
        let fullTokens: Int64?
        let samples: [Sample]?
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
                  window.conflict != true,
                  let percent = window.remainingPercent, abs(percent - remaining) < 0.000001 else { return nil }
            if let localDevice, account.devices?.contains(where: { $0.id == localDevice }) != true { return nil }
            if let accountHash, account.hash != accountHash { return nil }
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

struct PopoverQuotaComparison: Equatable {
    let deltaPercent: Double
    let referenceRounds: Int

    private static let step = 5.0
    private static let epsilon = 0.000001
    var isShrink: Bool { deltaPercent <= -10 + Self.epsilon }
    var isStable: Bool { !isShrink && deltaPercent < 10 - Self.epsilon }

    // Same segment selection and per-round weighting as the desktop quota card.
    init?(basis: PopoverQuotaReport.Basis?) {
        guard let basis else { return nil }
        let current = Self.pricedSegments(basis.current)
        let historical = ([basis.previous] + (basis.earlier ?? []).map(Optional.some)).prefix(4)
        let comparable: [(now: Double, reference: Double)] = historical.compactMap { round in
            let reference = Self.pricedSegments(round)
            var overlapWeight = 0.0
            var currentCost = 0.0
            var referenceCost = 0.0
            for currentSegment in current {
                for referenceSegment in reference {
                    let overlap = min(currentSegment.to, referenceSegment.to) - max(currentSegment.from, referenceSegment.from)
                    guard overlap > Self.epsilon else { continue }
                    let share = overlap / Self.step
                    overlapWeight += overlap
                    currentCost += currentSegment.cost * share
                    referenceCost += referenceSegment.cost * share
                }
            }
            guard overlapWeight >= 2 * Self.step - Self.epsilon, referenceCost > 0 else { return nil }
            let scale = 100 / overlapWeight
            return (currentCost * scale, referenceCost * scale)
        }
        guard comparable.count >= 2 else { return nil }
        let reference = comparable.reduce(0) { $0 + $1.reference } / Double(comparable.count)
        guard reference > 0 else { return nil }
        let now = comparable.reduce(0) { $0 + $1.now } / Double(comparable.count)
        deltaPercent = (now / reference - 1) * 100
        referenceRounds = comparable.count
    }

    private static func pricedSegments(_ cycle: PopoverQuotaReport.Cycle?) -> [(from: Double, to: Double, cost: Double)] {
        (cycle?.samples ?? []).compactMap { sample in
            guard sample.historical != true, sample.costExcluded != true, sample.from >= 0, sample.to <= 100 + epsilon,
                  abs(sample.to - sample.from - step) < epsilon,
                  let cost = sample.costMicros, cost.isFinite, cost >= 0 else { return nil }
            return (sample.from, sample.to, cost)
        }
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
    let comparison: PopoverQuotaComparison?
    let source: Source
    private let projection: Projection?

    var availableCostMicros: Int64? { projection?.availableCostMicros }
    var tokens: Int64? { projection?.tokens }
    var planName: String? { projection?.planName }
    var models: [Model] { projection?.models ?? [] }

    init?(
        window: PopoverQuotaReport.Window, label: String, exhausted: Bool, account: PopoverQuotaReport.Account,
        fresh: Bool, shortWindow: Bool
    ) {
        let context = window.estimateContext
        let value = context == nil || context?.kind == "current" || context?.kind == "historical" ? window.valuation : nil
        windowTokens = value?.tokens
        windowCostMicros = value?.costMicros
        fullTokens = value?.fullTokens
        fullCostMicros = value?.fullCostMicros
        let hasEstimate = windowTokens != nil || windowCostMicros != nil || fullTokens != nil || fullCostMicros != nil
        let samples = value?.samples ?? window.basis?.current.samples ?? []
        let borrowed = samples.filter(\.usedHistory)
        historical = hasEstimate && (context?.kind == "historical" || (context == nil && !borrowed.isEmpty))
        let dates = [context?.from, context?.through].compactMap(PopoverQuotaReport.timestamp)
        historyDates = dates.isEmpty
            ? borrowed.flatMap { [$0.fromAt, $0.toAt] }.compactMap(PopoverQuotaReport.timestamp).sorted() : dates
        self.shortWindow = shortWindow
        unknownPrice = value?.costMicros == nil && samples.contains { sample in
            sample.models?.contains { ($0.unknownCost ?? 0) > 0 } == true
        }
        let lastReading = context == nil ? window.basis?.previous?.readings?.last : context?.previous
        previous = hasEstimate ? nil : lastReading
        collecting = fresh && context?.kind == "first" && window.incomplete != true &&
            window.valuation == nil && previous == nil && window.basis?.previous == nil &&
            window.basis?.earlier?.isEmpty != false && !unknownPrice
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
        guard exhausted || hasEstimate || collecting || unknownPrice ||
                PopoverQuotaReport.timestamp(previous?.at) != nil else { return nil }
        windowLabel = label
        comparison = historical ? nil : PopoverQuotaComparison(basis: window.basis)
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
