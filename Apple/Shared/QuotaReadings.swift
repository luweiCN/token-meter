import Foundation

enum QuotaHealth: Equatable {
    case neutral, danger, warning, success

    init(percent: Double?, expired: Bool) {
        guard !expired, let percent, percent.isFinite else { self = .neutral; return }
        if percent <= 20 { self = .danger }
        else if percent < 45 { self = .warning }
        else { self = .success }
    }

    init(_ window: UsageReport.Quota.Window, at date: Date) {
        self.init(percent: window.remainingPercent, expired: window.hasReset(at: date))
    }
}

extension QuotaValuation.Sample {
    static let percentageStep = 5.0
    static let tolerance = 0.000001

    var measuredStepCost: Int64? {
        guard historical != true, costExcluded != true, from >= 0, to <= 100 + Self.tolerance,
              abs(to - from - Self.percentageStep) < Self.tolerance,
              let costMicros, costMicros >= 0 else { return nil }
        return costMicros
    }
}

struct QuotaComparison {
    let currentMicros: Double
    let referenceMicros: Double
    let referenceRounds: Int
    let progressDifferenceMicros: Int64?

    private static let step = QuotaValuation.Sample.percentageStep
    private static let epsilon = QuotaValuation.Sample.tolerance

    var deltaPercent: Double { (currentMicros / referenceMicros - 1) * 100 }
    var isShrink: Bool { deltaPercent <= -10 + Self.epsilon }
    var isStable: Bool { !isShrink && deltaPercent < 10 - Self.epsilon }

    init?(_ basis: QuotaWindowBasis?, progress: Double? = nil) {
        guard let basis else { return nil }
        let current = Self.priced(basis.current.samples)
        let history = [basis.previous?.samples] + (basis.earlier ?? []).prefix(2).map(\.samples)
        let comparable = history.compactMap { round -> (current: Double, reference: Double, difference: Double?)? in
            var overlap = 0.0
            var currentCost = 0.0
            var referenceCost = 0.0
            var contiguous = true
            for reference in Self.priced(round) {
                for sample in current {
                    let start = max(sample.from, reference.from)
                    let length = min(sample.to, reference.to) - start
                    guard length > Self.epsilon else { continue }
                    if abs(start - overlap) > Self.epsilon { contiguous = false }
                    let fraction = length / Self.step
                    overlap += length
                    currentCost += sample.cost * fraction
                    referenceCost += reference.cost * fraction
                }
            }
            guard overlap >= 2 * Self.step - Self.epsilon, referenceCost > 0 else { return nil }
            let scale = 100 / overlap
            // The progress badge needs continuous measured coverage from 0% to the official reading.
            let covered = contiguous && progress.map { abs(overlap - $0) < Self.epsilon } == true
            return (currentCost * scale, referenceCost * scale, covered ? currentCost - referenceCost : nil)
        }
        guard comparable.count >= 2 else { return nil }
        let count = Double(comparable.count)
        referenceMicros = comparable.reduce(0) { $0 + $1.reference } / count
        currentMicros = comparable.reduce(0) { $0 + $1.current } / count
        referenceRounds = comparable.count
        let differences = comparable.compactMap(\.difference)
        progressDifferenceMicros = differences.count == referenceRounds
            ? Int64(exactly: (differences.reduce(0, +) / count).rounded()) : nil
    }

    private static func priced(_ samples: [QuotaValuation.Sample]?) -> [(from: Double, to: Double, cost: Double)] {
        (samples ?? []).compactMap { sample in
            guard let cost = sample.measuredStepCost else { return nil }
            return (sample.from, sample.to, Double(cost))
        }
    }
}

struct QuotaSampleInterval: Identifiable {
    let id: String
    let start: Date
    let end: Date
    let from: Double
    private(set) var to: Double
    private(set) var tokens: Int64?
    private(set) var costMicros: Int64?
    private(set) var cacheHitRate: Double?
    private(set) var models: [QuotaWindowUsage.Model]?

    private init?(_ sample: QuotaValuation.Sample) {
        guard sample.historical != true, sample.from >= 0, sample.to > sample.from, sample.to <= 100.01,
              let start = sample.fromAt.flatMap(UsageDay.timestamp),
              let end = sample.toAt.flatMap(UsageDay.timestamp), start <= end else { return nil }
        id = sample.id
        self.start = start
        self.end = end
        from = sample.from
        to = min(100, sample.to)
        tokens = sample.tokenExcluded == true ? nil : sample.tokens
        costMicros = sample.costExcluded == true ? nil : sample.costMicros
        cacheHitRate = sample.cacheHitRate.flatMap { (0...1).contains($0) ? $0 : nil }
    }

    static func intervals(_ samples: [QuotaValuation.Sample]) -> [Self] {
        var merged: [(interval: Self, modelPieces: [QuotaWindowUsage.Model]?)] = []
        for sample in samples {
            guard let item = Self(sample) else { continue }
            guard let index = merged.indices.last, merged[index].interval.start == item.start,
                  merged[index].interval.end == item.end, abs(merged[index].interval.to - item.from) < 0.001 else {
                merged.append((item, sample.models))
                continue
            }
            merged[index].interval.merge(item)
            if let pieces = sample.models {
                merged[index].modelPieces?.append(contentsOf: pieces)
            } else {
                merged[index].modelPieces = nil
            }
        }
        return merged.reversed().map { entry in
            var interval = entry.interval
            interval.models = mergeModels(entry.modelPieces)
            return interval
        }
    }

    private mutating func merge(_ other: Self) {
        to = other.to
        tokens = Self.sum(tokens, other.tokens)
        costMicros = Self.sum(costMicros, other.costMicros)
        if cacheHitRate != other.cacheHitRate { cacheHitRate = nil }
    }

    private static func mergeModels(_ modelPieces: [QuotaWindowUsage.Model]?) -> [QuotaWindowUsage.Model]? {
        guard let modelPieces else { return nil }
        let grouped = Dictionary(grouping: modelPieces, by: \.model)
        return grouped.compactMap { model, pieces -> QuotaWindowUsage.Model? in
            let tokens = pieces.reduce(Optional<Int64>(0)) { sum($0, $1.tokens) }
            let cost = pieces.reduce(Optional<Int64>(0)) { sum($0, $1.costMicros) }
            let unknown = pieces.reduce(Optional<Int64>(0)) { sum($0, $1.unknownCost ?? 0) }
            guard let tokens, let cost, let unknown else { return nil }
            return .init(model: model, tokens: tokens, costMicros: cost,
                         unknownCost: unknown, cacheHitRate: agreedCacheHitRate(pieces))
        }.sorted { $0.tokens == $1.tokens ? $0.model < $1.model : $0.tokens > $1.tokens }
    }

    private static func agreedCacheHitRate(_ pieces: [QuotaWindowUsage.Model]) -> Double? {
        let rates = pieces.compactMap(\.cacheHitRate).filter { (0...1).contains($0) }
        guard rates.count == pieces.count, let lowest = rates.min(), let highest = rates.max(),
              highest - lowest < 0.000001 else { return nil }
        return rates.first
    }

    private static func sum(_ lhs: Int64?, _ rhs: Int64?) -> Int64? {
        guard let lhs, let rhs else { return nil }
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : result
    }
}

extension UsageReport.Quota.Window {
    var usedPercent: Double? {
        guard let remainingPercent, (0...100).contains(remainingPercent) else { return nil }
        return 100 - remainingPercent
    }

    var projection: QuotaValuation? {
        if let kind = estimateContext?.kind, kind != "current" && kind != "historical" { return nil }
        guard let estimate, estimate.tokens != nil || estimate.costMicros != nil ||
                estimate.fullTokens != nil || estimate.fullCostMicros != nil else { return nil }
        return estimate
    }

    var usesHistory: Bool {
        guard let projection else { return false }
        if let context = estimateContext { return context.kind == "historical" }
        return projection.samples.contains { $0.historical == true && $0.contributes }
    }

    var historyDates: [Date] {
        guard usesHistory else { return [] }
        let range = [estimateContext?.from, estimateContext?.through].compactMap { $0.flatMap(UsageDay.timestamp) }
        if !range.isEmpty { return range }
        let dates = (projection?.samples ?? []).filter { $0.historical == true && $0.contributes }
            .flatMap { [$0.fromAt, $0.toAt] }.compactMap { $0.flatMap(UsageDay.timestamp) }
        return [dates.min(), dates.max()].compactMap { $0 }
    }

    var previousReading: QuotaEstimateContext.Previous? {
        if let context = estimateContext { return context.previous }
        guard let last = basis?.previous?.readings.last else { return nil }
        return .init(at: last.at, remainingPercent: last.remainingPercent, adjacent: nil)
    }

    var previousMatchesBasis: Bool {
        guard let previousReading, let date = UsageDay.timestamp(previousReading.at),
              let last = basis?.previous?.readings.last, UsageDay.timestamp(last.at) == date,
              let percent = previousReading.remainingPercent else { return false }
        return abs(last.remainingPercent - percent) < 0.000001
    }

    var hasUnknownPrice: Bool {
        let samples = projection?.samples ?? basis?.current.samples ?? []
        return samples.contains { sample in
            sample.models?.contains { ($0.unknownCost ?? 0) > 0 } == true
        }
    }

    var collecting: Bool {
        estimateContext?.kind == "first" && estimate == nil && previousReading == nil &&
            basis?.previous == nil && basis?.earlier?.isEmpty != false && !hasUnknownPrice
    }
}

private extension QuotaValuation.Sample {
    var contributes: Bool {
        (tokens != nil && tokenExcluded != true) || (costMicros != nil && costExcluded != true)
    }
}

enum AntigravityQuotaPool: String, CaseIterable, Hashable {
    case gemini
    case thirdParty = "3p"

    init?(window: String?) {
        switch window {
        case "gemini-5h", "gemini-weekly": self = .gemini
        case "3p-5h", "3p-weekly": self = .thirdParty
        default: return nil
        }
    }

    var title: String { self == .gemini ? "Gemini" : "Claude/GPT" }
}

extension UsageReport.Quota {
    func observed(_ window: Window) -> Date? { window.observation ?? observation }

    var isCreditBalance: Bool {
        let unit = balanceUnit?.lowercased()
        return unit?.contains("credit") == true || (unit?.isEmpty != false && provider == "codex")
    }

    func displayName(for window: Window) -> String {
        if provider == "antigravity", let pool = AntigravityQuotaPool(window: window.id) {
            return pool.title + " · " + shortWindow(window)
        }
        var label = window.label.trimmingCharacters(in: .whitespaces)
        let separators = CharacterSet(charactersIn: " ·-:：")
        let prefixes = provider == "antigravity" ? [name, "Anti Gravity", ProviderNames.shortLabel(provider)]
            : [name, ProviderNames.shortLabel(provider)]
        for prefix in prefixes where label.lowercased().hasPrefix(prefix.lowercased()) {
            label = String(label.dropFirst(prefix.count)).trimmingCharacters(in: separators)
            break
        }

        guard let period = Self.period(in: label) ?? Self.period(in: window.id) else {
            return Self.localizedWindowLabel(label.isEmpty ? window.label : label)
        }
        if let match = Self.periodExpression(in: label) {
            label.removeSubrange(match)
            label = label.trimmingCharacters(in: separators)
        }
        if label.isEmpty || ["额度", "窗口", "套餐"].contains(label) { return period }
        return Self.localizedWindowLabel(label) + " · " + period
    }

    func preferredWindow(in windows: [Window]) -> Window? {
        let gemini = provider == "antigravity" ? windows.filter { AntigravityQuotaPool(window: $0.id) == .gemini } : []
        let preferred = gemini.isEmpty ? windows : gemini
        return preferred.first { shortWindow($0) == "7d" } ?? preferred.first
    }

    func summaryWindow(at date: Date, in readable: [Window]? = nil) -> Window? {
        let windows = readable ?? windows ?? []
        return preferredWindow(in: windows.filter { !$0.hasReset(at: date) }) ?? preferredWindow(in: windows)
    }

    func shortWindow(_ window: Window) -> String {
        Self.period(in: window.label) ?? Self.period(in: window.id) ?? Self.localizedWindowLabel(window.label)
    }

    private static func localizedWindowLabel(_ label: String) -> String {
        switch label {
        case "额度", "窗口": tr("余量")
        case "用量": tr("用量")
        case "套餐": tr("套餐")
        case "套餐预算": tr("套餐预算")
        case "按量花费": tr("按量花费")
        case "预付余额": tr("预付余额")
        case "余额": tr("余额")
        default: label
        }
    }

    private static let numericPeriod = #/(?i)([0-9]+)\s*(小时|天|h\b|d\b)(?:\s*(?:额度|窗口))?/#
    private static let namedPeriods = [("每周", "7d"), ("七天", "7d"), ("五小时", "5h")]

    private static func period(in value: String) -> String? {
        if let named = namedPeriods.first(where: { value.contains($0.0) }) { return named.1 }
        if value.lowercased().contains("weekly") { return "7d" }
        guard let match = value.firstMatch(of: numericPeriod) else { return nil }
        let hours = match.2.lowercased() == "h" || match.2 == "小时"
        if hours && match.1 == "168" { return "7d" }
        return String(match.1) + (hours ? "h" : "d")
    }

    private static func periodExpression(in value: String) -> Range<String.Index>? {
        if let match = value.firstMatch(of: numericPeriod) { return match.range }
        for (name, _) in namedPeriods {
            if let match = value.range(of: name) {
                let tail = value[match.upperBound...]
                if tail.hasPrefix("额度") || tail.hasPrefix("窗口") {
                    return match.lowerBound..<value.index(match.upperBound, offsetBy: 2)
                }
                return match
            }
        }
        return nil
    }
}

private struct QuotaWindowReading {
    let pool: String
    let reset: Date
    let remaining: Double
    let observed: Date?

    init?(_ window: UsageReport.Quota.Window, pool: String, observed: Date?) {
        guard let reset = window.resetDate, let remaining = window.remainingPercent else { return nil }
        self.pool = pool
        self.reset = reset
        self.remaining = remaining
        self.observed = observed
    }

    func hasSameReset(as other: Self) -> Bool {
        pool == other.pool && abs(reset.timeIntervalSince(other.reset)) <= 2
    }
}

extension UsageReport {
    func widgetQuotaWindow(on date: Date, account: String? = nil, percentOnly: Bool = false)
        -> (quota: Quota, window: Quota.Window)? {
        let accounts = account.map { [quotaAccount(matching: $0)].compactMap { $0 } } ?? quotaAccounts
        let windows = accounts.flatMap { quota -> [(quota: Quota, window: Quota.Window)] in
            let readable = (quota.windows ?? []).filter {
                $0.remainingPercent != nil || (!percentOnly && $0.remainingAmount != nil)
            }
            if quota.provider == "antigravity", let primary = quota.summaryWindow(at: date, in: readable) {
                return [(quota: quota, window: primary)]
            }
            return readable.map { (quota: quota, window: $0) }
        }
        let active = windows.filter { !$0.window.hasReset(at: date) }
        return (active.isEmpty ? windows : active).min {
            ($0.window.remainingPercent ?? .infinity) < ($1.window.remainingPercent ?? .infinity)
        }
    }

    func quotaLabel(_ quota: Quota, among accounts: [Quota]) -> String? {
        let peers = accounts.filter { $0.provider == quota.provider }
        let devices = Set(devices.flatMap { [$0.id, $0.name] })
        if let label = quota.accountLabel, !label.contains("@"), !devices.contains(label), UUID(uuidString: label) == nil,
           peers.filter({ $0.accountLabel == label }).count <= 1 {
            return label
        }
        return Self.quotaOrdinal(quota, among: peers)
    }

    static func quotaOrdinal(_ quota: Quota, among accounts: [Quota]) -> String? {
        let peers = accounts.filter { $0.provider == quota.provider }.sorted { $0.id < $1.id }
        guard peers.count > 1, let index = peers.firstIndex(where: { $0.id == quota.id }) else { return nil }
        return tr("账号 \(String(describing: index + 1))")
    }

    func quotaDeviceName(_ quota: Quota, window: Quota.Window) -> String? {
        let candidates = Set([quota.account] + (quota.legacyAccounts ?? []))
        let observed = quota.observed(window)
        let origin = quotas.first { raw in
            raw.provider == quota.provider && candidates.contains(raw.account) &&
            (raw.windows ?? []).contains { reading in reading.id == window.id && raw.observed(reading) == observed }
        }?.account ?? quota.account
        return devices.first { $0.id == origin }?.name
    }

    mutating func preserveNewerQuotaReadings(from previous: Self) {
        let priorRows = previous.quotaDetails ?? previous.quotas
        let rows = (quotaDetails ?? quotas).map { current -> Quota in
            // A legacy device alias can name successive logins. Only the exact owner can carry a projection.
            guard let prior = priorRows.first(where: { current.id == $0.id }) else { return current }
            var row = current
            let older = (current.observation ?? .distantPast) < (prior.observation ?? .distantPast)
            if older {
                row.observedAt = prior.observedAt
                row.balance = prior.balance
                row.balanceUnit = prior.balanceUnit
                row.balanceEstimate = prior.balanceEstimate
            } else if quotaDetails == nil, current.observedAt == prior.observedAt,
                      current.balance == prior.balance, current.balanceUnit == prior.balanceUnit {
                row.balanceEstimate = prior.balanceEstimate
            }

            var windows = current.windows?.map { received -> Quota.Window in
                guard let saved = prior.windows?.first(where: { $0.id == received.id }) else { return received }
                let receivedAt = current.observed(received) ?? .distantPast
                let savedAt = prior.observed(saved) ?? .distantPast
                if receivedAt < savedAt {
                    var newer = saved
                    newer.observedAt = saved.observedAt ?? prior.observedAt
                    return newer
                }
                var window = received
                window.observedAt = received.observedAt ?? current.observedAt
                window.previousResetAt = received.previousResetAt ?? saved.previousResetAt
                if let oldReset = saved.resetDate, let newReset = received.resetDate,
                   newReset > oldReset, receivedAt >= oldReset,
                   oldReset > (window.previousResetAt.flatMap(UsageDay.timestamp) ?? .distantPast) {
                    window.previousResetAt = saved.resetAt
                }
                if receivedAt == savedAt, quotaDetails == nil, received.resetAt == saved.resetAt,
                   received.remainingPercent == saved.remainingPercent {
                    if received.estimate == nil, received.estimateStatus == nil, received.estimateContext == nil {
                        window.estimate = saved.estimate
                        window.estimateContext = saved.estimateContext
                        window.estimateStatus = saved.estimateStatus
                        window.recordedUsage = saved.recordedUsage
                        window.basis = saved.basis
                    }
                }
                return window
            } ?? []
            if older, let previousWindows = prior.windows {
                windows += previousWindows.filter { saved in !windows.contains { $0.id == saved.id } }
            }
            row.windows = windows
            return row
        }
        if quotaDetails != nil { quotaDetails = rows } else { quotas = rows }
    }

    func displayQuotaAccounts() -> [Quota] {
        let rows = (quotaDetails ?? quotas).sorted {
            let a = $0.observation ?? .distantPast, b = $1.observation ?? .distantPast
            return a == b ? $0.id < $1.id : a > b
        }
        let devicesByID = Dictionary(devices.map { ($0.id, $0.name) }, uniquingKeysWith: { name, _ in name })
        let codexWeeks = rows.filter { $0.provider == "codex" }.flatMap { quota in
            (quota.windows ?? []).compactMap { window in
                quota.shortWindow(window) == "7d"
                    ? QuotaWindowReading(window, pool: "week", observed: quota.observed(window)) : nil
            }
        }
        var legacyReadings: [QuotaWindowReading] = []
        var legacyBalances = Set<[String]>()
        return rows.compactMap { input in
            var row = input
            let legacyDevice = devicesByID[row.account]
            if row.suppliedLabel == nil { row.suppliedLabel = legacyDevice }
            guard legacyDevice != nil else { return row }
            let original = row.windows ?? []
            row.windows = original.filter { window in
                let observed = input.observed(window)
                if row.provider == "openai", window.id == "168h", legacyDevice?.lowercased().contains("openclaw") == true,
                   let replica = QuotaWindowReading(window, pool: "week", observed: observed),
                   codexWeeks.contains(where: { paired in
                       paired.hasSameReset(as: replica) && (paired.remaining == replica.remaining ||
                           ((paired.observed ?? .distantPast) >= (replica.observed ?? .distantFuture) && paired.remaining < replica.remaining))
                   }) { return false }
                let pool = row.provider + "/" + window.id + "/" + row.displayName(for: window)
                guard let replica = QuotaWindowReading(window, pool: pool, observed: observed) else { return true }
                if legacyReadings.contains(where: { $0.hasSameReset(as: replica) && $0.remaining == replica.remaining }) { return false }
                legacyReadings.append(replica)
                return true
            }
            let balanceKey = row.balance.map { [row.provider, row.balanceUnit ?? "", $0] }
            let uniqueBalance = balanceKey.map { legacyBalances.insert($0).inserted } ?? false
            if !original.isEmpty, row.windows?.isEmpty == true, !uniqueBalance { return nil }
            return row
        }
    }

    func quotaAccount(matching id: String) -> Quota? {
        quotaAccounts.first(where: { $0.matches(id) }) ?? (quotaDetails ?? quotas).first(where: { $0.matches(id) })
    }
}
