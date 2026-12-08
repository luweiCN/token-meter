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
    }

    struct Device: Decodable {
        let id: String?
    }

    struct Window: Decodable {
        let id: String
        let label: String
        let remainingPercent: Double?
        let resetAt: String?
        let valuation: Valuation?
        let modelPlan: ModelPlan?
        let basis: Basis?
    }

    struct Valuation: Decodable {
        let costMicros: Int64?
        let fullCostMicros: Int64?
        let tokens: Int64?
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
    }

    struct Sample: Decodable {
        let from: Double
        let to: Double
        let costMicros: Double?
        let costExcluded: Bool?
    }

    func estimate(
        for snapshot: ProviderUsageSnapshot, settings: SettingsSnapshot?, now: Date = Date()
    ) -> PopoverQuotaEstimate? {
        guard settings?.providerOverrides.first(where: { $0.providerId == snapshot.providerId })?
            .showPlanInPopover != false else { return nil }
        let primary = snapshot.groups.first {
            switch snapshot.providerId {
            case "codex": return $0.id == "codex"
            case AntigravityQuota.providerID: return $0.id == "gemini"
            default: return $0.title == snapshot.displayName
            }
        } ?? snapshot.groups.first
        let order = settings?.menuBarAppearance.windowOrder ?? .longFirst
        let metrics = primary?.items.filter {
            $0.kind == .quota && ($0.remainingPercent != nil || $0.usedPercent != nil)
        } ?? []
        guard let metric = metrics.min(by: { priority($0, order: order) < priority($1, order: order) }),
              let window = currentWindow(for: snapshot.providerId, metric: metric, now: now) else { return nil }
        return PopoverQuotaEstimate(window: window, label: QuotaDisplayModel.shortWindowLabel(metric))
    }

    private func priority(_ metric: UsageMetric, order: MenuBarWindowOrder) -> Int {
        guard let duration = metric.windowDurationMinutes, duration > 0 else { return Int.max }
        if order == .shortFirst { return duration }
        let week = 7 * 24 * 60
        return duration <= week ? week - duration : duration
    }

    private func currentWindow(for provider: String, metric: UsageMetric, now: Date) -> Window? {
        let source = groups ?? accounts ?? []
        let candidates = source.filter { $0.provider == provider }
        let localAccounts = candidates.filter { account in
            guard let localDevice else { return false }
            return account.devices?.contains { $0.id == localDevice } == true
        }
        let accounts = localAccounts.isEmpty ? candidates : localAccounts
        let windows = accounts.compactMap { $0.windows?.first { $0.id == metric.id } }
        let formatter = ISO8601DateFormatter()
        let current = windows.filter { window in
            guard let resetText = window.resetAt else { return true }
            guard let reset = formatter.date(from: resetText), reset > now else { return false }
            return metric.resetAt.map { abs($0.timeIntervalSince(reset)) <= 1 } ?? true
        }
        if current.count == 1 { return current.first }
        guard let remaining = metric.remainingPercent ?? metric.usedPercent.map({ 100 - $0 }) else { return nil }
        let matchingReadings = current.filter {
            $0.remainingPercent.map { abs($0 - remaining) < 0.000001 } ?? false
        }
        return matchingReadings.count == 1 ? matchingReadings.first : nil
    }
}

struct PopoverQuotaComparison: Equatable {
    let deltaPercent: Double
    let referenceRounds: Int

    private static let step = 5.0
    private static let epsilon = 0.000001
    var isShrink: Bool { deltaPercent <= -10 + Self.epsilon }

    // Same segment selection and per-round weighting as the desktop quota card.
    init?(basis: PopoverQuotaReport.Basis?) {
        guard let basis else { return nil }
        let current = Self.pricedSegments(basis.current)
        let historical = ([basis.previous] + (basis.earlier ?? []).map(Optional.some)).prefix(4)
        let comparable: [(now: Double, reference: Double)] = historical.compactMap { round in
            let matched = Self.pricedSegments(round).compactMap { segment -> (Double, Double)? in
                guard let now = current.first(where: { abs($0.from - segment.from) < Self.epsilon }) else { return nil }
                return (now.cost, segment.cost)
            }
            guard matched.count >= 2 else { return nil }
            let scale = 100 / (Self.step * Double(matched.count))
            return (matched.reduce(0) { $0 + $1.0 } * scale, matched.reduce(0) { $0 + $1.1 } * scale)
        }
        guard comparable.count >= 2 else { return nil }
        let reference = comparable.reduce(0) { $0 + $1.reference } / Double(comparable.count)
        guard reference > 0 else { return nil }
        let now = comparable.reduce(0) { $0 + $1.now } / Double(comparable.count)
        deltaPercent = (now / reference - 1) * 100
        referenceRounds = comparable.count
    }

    private static func pricedSegments(_ cycle: PopoverQuotaReport.Cycle?) -> [(from: Double, cost: Double)] {
        (cycle?.samples ?? []).compactMap { sample in
            guard sample.costExcluded != true, sample.from >= 0, sample.to <= 100 + epsilon,
                  abs(sample.to - sample.from - step) < epsilon,
                  let cost = sample.costMicros, cost.isFinite, cost >= 0 else { return nil }
            return (sample.from, cost)
        }
    }
}

struct PopoverQuotaEstimate {
    struct Model {
        let label: String
        let tokens: Int64
    }

    let windowLabel: String
    let availableCostMicros: Int64?
    let fullCostMicros: Int64?
    let tokens: Int64?
    let planName: String?
    let models: [Model]
    let comparison: PopoverQuotaComparison?

    init?(window: PopoverQuotaReport.Window, label: String) {
        guard let valuation = window.valuation else { return nil }
        let plan = window.modelPlan
        let factor: Double?
        if let available = valuation.costMicros, let cost = plan?.totalCostMicros,
           available >= 0, cost > 0, plan?.error?.isEmpty != false {
            factor = Double(available) / Double(cost)
        } else {
            factor = nil
        }
        // The CLI prices the plan. Scale its quantities to the remaining share of that budget.
        let modeledTokens = Self.remainingTokens(plan?.totalTokens, factor: factor)
        tokens = plan == nil ? valuation.tokens : modeledTokens
        availableCostMicros = valuation.costMicros
        fullCostMicros = valuation.fullCostMicros
        guard tokens != nil || availableCostMicros != nil || fullCostMicros != nil else { return nil }
        windowLabel = label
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
        comparison = PopoverQuotaComparison(basis: window.basis)
    }

    private static func remainingTokens(_ count: Int64?, factor: Double?) -> Int64? {
        guard let count, let factor else { return nil }
        return Int64(exactly: (Double(count) * factor).rounded())
    }
}
