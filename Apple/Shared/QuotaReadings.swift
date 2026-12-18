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
    static let legacyResetTolerance: TimeInterval = 2
    // Matches Go windowusage.crossDeviceResetTolerance / zeroResetMinShift so 4s reset jitter stays in-window.
    static let codexResetTolerance: TimeInterval = 59
    static let codexNewWindowShift: TimeInterval = 60
    static let weekDurationSeconds: Int64 = 7 * 86_400
    static let percentTolerance = 0.000001

    let pool: String
    let reset: Date
    let remaining: Double
    let observed: Date?

    init(pool: String, reset: Date, remaining: Double, observed: Date?) {
        self.pool = pool
        self.reset = reset
        self.remaining = remaining
        self.observed = observed
    }

    init?(_ window: UsageReport.Quota.Window, pool: String, observed: Date?) {
        guard let reset = window.resetDate, let remaining = window.remainingPercent else { return nil }
        self.init(pool: pool, reset: reset, remaining: remaining, observed: observed)
    }

    func hasSameReset(as other: Self) -> Bool {
        pool == other.pool && abs(reset.timeIntervalSince(other.reset)) <= Self.legacyResetTolerance
    }

    func matchesReset(_ other: Date, tolerance: TimeInterval) -> Bool {
        abs(reset.timeIntervalSince(other)) <= tolerance
    }

    static func wholeSecond(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970))
    }

    static func isInWeekWindow(_ observed: Date, reset: Date) -> Bool {
        let obsSec = wholeSecond(observed), resetSec = wholeSecond(reset)
        return obsSec >= resetSec - weekDurationSeconds && obsSec < resetSec
    }

    static func isMonotonicallyConsistent(
        lhsSec: Int64, lhsRemaining: Double,
        rhsSec: Int64, rhsRemaining: Double
    ) -> Bool {
        if abs(lhsRemaining - rhsRemaining) < percentTolerance { return true }
        if lhsSec == rhsSec { return false }
        return lhsSec > rhsSec ? lhsRemaining < rhsRemaining : rhsRemaining < lhsRemaining
    }

    func isExactSameReading(as other: Self) -> Bool {
        guard let lhs = observed, let rhs = other.observed else { return false }
        return Self.wholeSecond(lhs) == Self.wholeSecond(rhs) &&
            Self.wholeSecond(reset) == Self.wholeSecond(other.reset) &&
            abs(remaining - other.remaining) < Self.percentTolerance
    }

    func isMonotonicallyConsistent(with other: Self) -> Bool {
        if abs(remaining - other.remaining) < Self.percentTolerance { return true }
        guard let lhs = observed, let rhs = other.observed else { return false }
        return Self.isMonotonicallyConsistent(
            lhsSec: Self.wholeSecond(lhs), lhsRemaining: remaining,
            rhsSec: Self.wholeSecond(rhs), rhsRemaining: other.remaining
        )
    }

    func isEqualOrAhead(of mirror: Self) -> Bool {
        if abs(remaining - mirror.remaining) < Self.percentTolerance { return true }
        guard let lhs = observed, let rhs = mirror.observed else { return false }
        return Self.wholeSecond(lhs) > Self.wholeSecond(rhs) && remaining < mirror.remaining
    }

    func matchesDisputedReading(_ disputed: Self) -> Bool {
        guard Self.wholeSecond(reset) == Self.wholeSecond(disputed.reset) else { return false }
        switch (observed, disputed.observed) {
        case (let lhs?, let rhs?):
            return Self.wholeSecond(lhs) <= Self.wholeSecond(rhs)
        case (nil, nil):
            return abs(remaining - disputed.remaining) < Self.percentTolerance
        default:
            return false
        }
    }
}

private struct CodexPrimaryWeek {
    let quota: UsageReport.Quota
    let window: UsageReport.Quota.Window
    let isVerified: Bool
    let reading: QuotaWindowReading
}

private enum OpenClawReplicaDecision {
    case keep(retainedFingerprint: UsageReport.CodexWeekReplica?, conflicted: Bool)
    case hide(fingerprint: UsageReport.CodexWeekReplica?)
}

private enum SameWindowEvidence {
    case verified, unbracketed, conflicted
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

    @discardableResult
    mutating func preserveNewerQuotaReadings(from previous: Self, sameDay: Bool = true, at now: Date = .now) -> Bool {
        let rawBeforeMerge = quotas
        let rawMerge = Self.mergeQuotaRows(
            quotas,
            with: previous.quotas,
            sameDay: sameDay,
            allowOmittedDetails: quotaDetails == nil && previous.quotaDetails == nil,
            allowExtraWindows: quotaDetails == nil,
            at: now
        )
        quotas = rawMerge.rows
        var changed = rawMerge.changed
        if Self.mergeAntigravityReviews(into: &quotas, from: quotaDetails ?? []) { changed = true }
        if Self.mergeAntigravityReviews(into: &quotas, from: previous.quotaDetails ?? []) { changed = true }

        if let currentDetails = quotaDetails {
            let detailMerge = Self.mergeQuotaRows(
                currentDetails,
                with: previous.quotaDetails ?? previous.quotas,
                sameDay: sameDay,
                allowOmittedDetails: false,
                allowExtraWindows: quotaDetailsFromCache,
                at: now
            )
            var details = detailMerge.rows
            if Self.mergeAntigravityReviews(into: &details, from: quotas) { changed = true }
            quotaDetails = details
            if detailMerge.changed { changed = true }
            if planningProviders == nil, quotaDetailsFromCache {
                planningProviders = previous.planningProviders
            }
            return changed
        }

        guard !rawBeforeMerge.isEmpty, let priorDetails = previous.quotaDetails, !priorDetails.isEmpty else {
            return changed
        }

        var combinedDetails: [Quota] = []
        var carriedAnyDetails = false
        var seenProviders = Set<String>()
        for provider in rawBeforeMerge.map(\.provider) where seenProviders.insert(provider).inserted {
            let incomingRows = rawBeforeMerge.filter { $0.provider == provider }
            let mergedRawRows = quotas.filter { $0.provider == provider }
            let priorRawRows = previous.quotas.filter { $0.provider == provider }
            let providerPriorDetails = priorDetails.filter { $0.provider == provider }
            if let carried = Self.carryCachedQuotaDetails(
                provider: provider,
                incomingRows: incomingRows,
                priorRawRows: priorRawRows,
                priorDetailRows: providerPriorDetails,
                sameDay: sameDay
            ) {
                combinedDetails += carried
                carriedAnyDetails = true
            } else {
                combinedDetails += mergedRawRows
            }
        }
        if carriedAnyDetails {
            quotaDetails = combinedDetails
            quotaDetailsFromCache = true
            if planningProviders == nil {
                planningProviders = previous.planningProviders
            }
            changed = true
        }
        return changed
    }

    private static func mergeQuotaRows(
        _ currentRows: [Quota],
        with priorRows: [Quota],
        sameDay: Bool,
        allowOmittedDetails: Bool,
        allowExtraWindows: Bool,
        at now: Date
    ) -> (rows: [Quota], changed: Bool) {
        var changed = false
        let rows = currentRows.map { current -> Quota in
            // A legacy device alias can name successive logins. Only the exact owner can carry a projection.
            guard let prior = priorRows.first(where: { current.id == $0.id }) else { return current }
            var row = current
            let older = (current.observation ?? .distantPast) < (prior.observation ?? .distantPast)
            if older {
                changed = true
                row.observedAt = prior.observedAt
                row.balance = prior.balance
                row.balanceUnit = prior.balanceUnit
                row.balanceEstimate = prior.balanceEstimate
                if row.suppliedLabel == nil { row.suppliedLabel = prior.suppliedLabel }
                if sameDay, row.todayUsage == nil, let priorToday = prior.todayUsage { row.todayUsage = priorToday }
            } else if allowOmittedDetails, let currentObserved = current.observation,
                      currentObserved == prior.observation {
                if current.balance == prior.balance, current.balanceUnit == prior.balanceUnit,
                   current.balanceEstimate == nil, let savedBalanceEstimate = prior.balanceEstimate {
                    changed = true
                    row.balanceEstimate = savedBalanceEstimate
                }
                if row.suppliedLabel == nil { row.suppliedLabel = prior.suppliedLabel }
                if sameDay, row.todayUsage == nil { row.todayUsage = prior.todayUsage }
            }

            var windows = current.windows?.map { received -> Quota.Window in
                guard let saved = prior.windows?.first(where: { $0.id == received.id }) else {
                    var window = received
                    window.observedAt = received.observedAt ?? current.observedAt
                    return window
                }
                let receivedObserved = current.observed(received)
                let savedObserved = prior.observed(saved)
                let receivedAt = receivedObserved ?? .distantPast
                if prefersQuotaWindow(saved, in: prior, over: received, in: current, at: now) {
                    changed = true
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
                if allowOmittedDetails, let receivedObserved, let savedObserved, receivedObserved == savedObserved,
                   !(current.provider == "antigravity" && window.reviewCutoff != nil),
                   windowsAgree(received, saved),
                   received.estimate == nil, received.estimateStatus == nil, received.estimateContext == nil {
                    if saved.basis != nil || saved.estimate != nil || saved.estimateContext != nil || saved.recordedUsage != nil {
                        changed = true
                    }
                    window.estimate = saved.estimate
                    window.estimateContext = saved.estimateContext
                    window.estimateStatus = saved.estimateStatus
                    window.recordedUsage = saved.recordedUsage
                    window.basis = saved.basis
                }
                return window
            } ?? []
            if allowExtraWindows, let previousWindows = prior.windows {
                let extra = previousWindows.filter { saved in
                    guard !windows.contains(where: { $0.id == saved.id }) else { return false }
                    if older { return true }
                    if let savedObs = prior.observed(saved), let currentObs = current.observation {
                        return savedObs > currentObs
                    }
                    return false
                }.map { saved -> Quota.Window in
                    var copy = saved
                    copy.observedAt = saved.observedAt ?? prior.observedAt
                    return copy
                }
                if !extra.isEmpty {
                    changed = true
                    windows += extra
                }
            }
            row.windows = windows
            return row
        }
        return (rows, changed)
    }

    @discardableResult
    mutating func mergeStrictlyNewerQuotaObservations(
        from incoming: Self,
        sameDay: Bool = true,
        at now: Date = .now
    ) -> Bool {
        if let baseDetails = quotaDetails {
            guard let incomingDetails = incoming.quotaDetails else {
                var details = baseDetails
                guard Self.mergeAntigravityReviews(into: &details, from: incoming.quotas) else { return false }
                quotaDetails = details
                _ = Self.mergeAntigravityReviews(into: &quotas, from: details)
                return true
            }
            let detailMerge = mergeNewerObservations(
                into: baseDetails,
                from: incomingDetails,
                incomingReport: incoming,
                requireConfirmedMatch: true,
                sameDay: sameDay,
                at: now
            )
            var details = detailMerge.rows
            let reviewedDetailsChanged = Self.mergeAntigravityReviews(into: &details, from: quotas)
            guard detailMerge.changed || reviewedDetailsChanged else { return false }
            quotaDetails = details
            let rawMerge = mergeNewerObservations(
                into: quotas,
                from: incoming.quotas,
                incomingReport: incoming,
                requireConfirmedMatch: false,
                sameDay: sameDay,
                at: now
            )
            if rawMerge.changed { quotas = rawMerge.rows }
            _ = Self.mergeAntigravityReviews(into: &quotas, from: details)
            return true
        }
        let rawMerge = mergeNewerObservations(
            into: quotas,
            from: incoming.quotas,
            incomingReport: incoming,
            requireConfirmedMatch: false,
            sameDay: sameDay,
            at: now
        )
        var rows = rawMerge.rows
        let reviewedRowsChanged = Self.mergeAntigravityReviews(into: &rows, from: incoming.quotaDetails ?? [])
        guard rawMerge.changed || reviewedRowsChanged else { return false }
        quotas = rows
        return true
    }

    private func mergeNewerObservations(
        into baseRows: [Quota],
        from candidateRows: [Quota],
        incomingReport: Self,
        requireConfirmedMatch: Bool,
        sameDay: Bool,
        at now: Date
    ) -> (rows: [Quota], changed: Bool) {
        var changed = false
        let rows = baseRows.map { current -> Quota in
            guard let candidate = candidateRows.first(where: { current.id == $0.id }) else { return current }
            if requireConfirmedMatch, isConfirmedQuotaAccount(current),
               !incomingReport.isConfirmedQuotaAccount(candidate) {
                return current
            }
            var row = current
            if let candObs = candidate.observation, candObs > (current.observation ?? .distantPast) {
                changed = true
                row.observedAt = candidate.observedAt
                row.balance = candidate.balance
                row.balanceUnit = candidate.balanceUnit
                row.balanceEstimate = candidate.balanceEstimate
                if let label = candidate.suppliedLabel { row.suppliedLabel = label }
                if sameDay, row.todayUsage == nil, let today = candidate.todayUsage { row.todayUsage = today }
            }
            if let currentWindows = current.windows {
                row.windows = currentWindows.map { curWindow -> Quota.Window in
                    guard let candWindow = candidate.windows?.first(where: { $0.id == curWindow.id }),
                          Self.prefersQuotaWindow(candWindow, in: candidate, over: curWindow, in: current, at: now) else {
                        return curWindow
                    }
                    changed = true
                    var newer = candWindow
                    newer.observedAt = candWindow.observedAt ?? candidate.observedAt
                    newer.previousResetAt = candWindow.previousResetAt ?? curWindow.previousResetAt
                    if let oldReset = curWindow.resetDate, let newReset = candWindow.resetDate,
                       let candObs = candidate.observed(candWindow), newReset > oldReset, candObs >= oldReset,
                       oldReset > (newer.previousResetAt.flatMap(UsageDay.timestamp) ?? .distantPast) {
                        newer.previousResetAt = curWindow.resetAt
                    }
                    return newer
                }
            }
            return row
        }
        return (rows, changed)
    }

    private static func prefersQuotaWindow(
        _ candidate: Quota.Window, in candidateRow: Quota,
        over current: Quota.Window, in currentRow: Quota, at now: Date
    ) -> Bool {
        if let order = antigravityReviewOrder(candidate, in: candidateRow, over: current, in: currentRow) {
            return order == .orderedDescending
        }
        return (candidateRow.observed(candidate) ?? .distantPast) > (currentRow.observed(current) ?? .distantPast) &&
            !isOlderResetCycle(candidate, than: current) &&
            !(candidate.hasReset(at: now) && !current.hasReset(at: now))
    }

    // An omitted details list can leave an exact account in the raw list, with no review metadata of its own.
    private static func mergeAntigravityReviews(into rows: inout [Quota], from candidates: [Quota]) -> Bool {
        var changed = false
        for index in rows.indices where rows[index].provider == "antigravity" {
            let current = rows[index]
            guard let candidate = candidates.first(where: { $0.id == current.id }) else { continue }
            rows[index].windows = current.windows?.map { window in
                guard var replacement = candidate.windows?.first(where: { $0.id == window.id }),
                      antigravityReviewOrder(replacement, in: candidate, over: window, in: current) == .orderedDescending
                else { return window }
                changed = true
                replacement.observedAt = replacement.observedAt ?? candidate.observedAt
                return replacement
            }
        }
        return changed
    }

    private static func antigravityReviewOrder(
        _ candidate: Quota.Window, in candidateRow: Quota,
        over current: Quota.Window, in currentRow: Quota
    ) -> ComparisonResult? {
        guard candidateRow.id == currentRow.id, currentRow.provider == "antigravity",
              candidate.id == current.id, candidate.matchesAntigravityReset(current.resetDate) else { return nil }
        let candidateReview = candidate.reviewCutoff
        let currentReview = current.reviewCutoff
        guard candidateReview != nil || currentReview != nil else { return nil }
        let candidateAt = candidateRow.observed(candidate) ?? .distantPast
        let currentAt = currentRow.observed(current) ?? .distantPast
        // The cutoff participates only in merge ordering. Display keeps the original observation.
        let candidateThrough = max(candidateAt, candidateReview ?? .distantPast)
        let currentThrough = max(currentAt, currentReview ?? .distantPast)
        if candidateThrough != currentThrough { return candidateThrough.compare(currentThrough) }
        if candidateReview == nil { return .orderedAscending }
        if currentReview == nil { return .orderedDescending }
        return candidateAt.compare(currentAt)
    }

    private static func isOlderResetCycle(_ candidate: Quota.Window, than current: Quota.Window) -> Bool {
        guard let currentReset = current.resetDate else { return false }
        guard let candidateReset = candidate.resetDate else { return true }
        return candidateReset.timeIntervalSince(currentReset) < -QuotaWindowReading.codexResetTolerance
    }

    private static func carryCachedQuotaDetails(
        provider: String,
        incomingRows: [Quota],
        priorRawRows: [Quota],
        priorDetailRows: [Quota],
        sameDay: Bool
    ) -> [Quota]? {
        guard !incomingRows.isEmpty, !priorDetailRows.isEmpty, !priorRawRows.isEmpty else { return nil }
        for incoming in incomingRows {
            guard let priorRaw = priorRawRows.first(where: { $0.id == incoming.id }) else { return nil }
            let matchingDetails = priorDetailRows.filter { detail in
                detail.account == incoming.account || detail.legacyAccounts?.contains(incoming.account) == true
            }
            guard matchingDetails.count <= 1 else { return nil }
            let rawMatches = quotaRowIsNotNewerAndNonConflicting(incoming, comparedTo: priorRaw)
            if let detail = matchingDetails.first {
                guard quotaRowIsNotNewerAndNonConflicting(incoming, comparedTo: detail, requireReview: !rawMatches)
                else { return nil }
            } else if !rawMatches {
                return nil
            }
        }
        let incomingIDs = Set(incomingRows.map(\.id))
        let priorRawIDs = Set(priorRawRows.map(\.id))
        let kept: [Quota]
        if incomingIDs == priorRawIDs {
            kept = priorDetailRows
        } else if provider == "antigravity" {
            // Antigravity omits legacyAccounts because a device alias cannot identify a login.
            return nil
        } else {
            let incomingAccounts = Set(incomingRows.map(\.account))
            kept = priorDetailRows.filter { detail in
                incomingAccounts.contains(detail.account) ||
                    detail.legacyAccounts?.contains(where: { incomingAccounts.contains($0) }) == true
            }
            guard !kept.isEmpty else { return nil }
        }
        return kept.map { detail in
            var copy = detail
            if !sameDay { copy.todayUsage = nil }
            return copy
        }
    }

    private static func quotaRowIsNotNewerAndNonConflicting(
        _ incoming: Quota, comparedTo prior: Quota, requireReview: Bool = false
    ) -> Bool {
        let incomingObs = incoming.observation
        let priorObs = prior.observation
        var hasReviewedWindow = false
        if incomingObs == priorObs,
           incoming.balance != prior.balance || incoming.balanceUnit != prior.balanceUnit {
            return false
        }
        for window in incoming.windows ?? [] {
            guard let saved = prior.windows?.first(where: { $0.id == window.id }) else { return false }
            if let order = antigravityReviewOrder(window, in: incoming, over: saved, in: prior) {
                if order == .orderedDescending { return false }
                hasReviewedWindow = true
                continue
            }
            let incomingWinObs = incoming.observed(window)
            let savedWinObs = prior.observed(saved)
            let incomingAt = incomingWinObs ?? .distantPast
            let savedAt = savedWinObs ?? .distantPast
            if incomingAt > savedAt { return false }
            if incomingWinObs == savedWinObs {
                guard windowsAgree(window, saved) else { return false }
            } else if let incomingReset = window.resetDate, let savedReset = saved.resetDate, incomingReset > savedReset {
                return false
            }
        }
        if hasReviewedWindow {
            return incoming.balance == prior.balance && incoming.balanceUnit == prior.balanceUnit
        }
        return !requireReview && (incomingObs ?? .distantPast) <= (priorObs ?? .distantPast)
    }

    private static func windowsAgree(_ lhs: Quota.Window, _ rhs: Quota.Window) -> Bool {
        lhs.resetAt == rhs.resetAt &&
            lhs.remainingPercent == rhs.remainingPercent &&
            lhs.remainingAmount == rhs.remainingAmount &&
            lhs.usedAmount == rhs.usedAmount &&
            lhs.totalAmount == rhs.totalAmount &&
            lhs.unit == rhs.unit
    }

    mutating func reconcileCodexWeekReplicas(preservingFrom newestPrior: Self? = nil) {
        let authority = newestPrior ?? self
        let priorFingerprints: [CodexWeekReplica]
        if let state = authority.codexReplicaState {
            priorFingerprints = state.fingerprints
        } else if let newestPrior {
            // Only an un-reconciled legacy cache (codexReplicaState == nil) may derive direct matches from itself.
            priorFingerprints = newestPrior.evaluateCodexReplicas(priorFingerprints: [], priorConflicted: [:]).fingerprints
        } else {
            priorFingerprints = []
        }
        let priorConflicted = authority.conflictedOpenClawReadings()
        codexReplicaState = evaluateCodexReplicas(priorFingerprints: priorFingerprints, priorConflicted: priorConflicted)
    }

    func displayQuotaAccounts() -> [Quota] {
        applyDisplayQuotaFilter().accounts
    }

    func quotaAccount(matching id: String) -> Quota? {
        let filtered = applyDisplayQuotaFilter()
        if let visible = filtered.accounts.first(where: { $0.matches(id) }) { return visible }
        guard let raw = (quotaDetails ?? quotas).first(where: { $0.matches(id) }),
              !filtered.suppressedCodexReplicas.contains(raw.id) else { return nil }
        return raw
    }

    func isConfirmedQuotaAccount(_ quota: Quota) -> Bool {
        guard !quota.account.isEmpty,
              let details = quotaDetails,
              details.contains(where: { $0.id == quota.id }) else { return false }
        if devices.contains(where: { $0.id == quota.account }) { return false }
        if quotas.contains(where: { $0.provider == quota.provider && $0.account == quota.account }) { return false }
        return true
    }

    private func applyDisplayQuotaFilter() -> (accounts: [Quota], suppressedCodexReplicas: Set<String>) {
        let rows = sortedQuotaRows()
        let devicesByID = Dictionary(devices.map { ($0.id, $0.name) }, uniquingKeysWith: { name, _ in name })
        let state = codexReplicaState ?? evaluateCodexReplicas(
            priorFingerprints: [], priorConflicted: [:], rows: rows, devicesByID: devicesByID
        )
        let hiddenOpenClaw = Set(state.hiddenAccounts)
        let conflictedOpenClaw = Set(state.conflictedAccounts)

        var legacyReadings: [QuotaWindowReading] = []
        var legacyBalances = Set<[String]>()
        var suppressedCodexReplicas = Set<String>()

        let accounts: [Quota] = rows.compactMap { input in
            var row = input
            let legacyDevice = devicesByID[row.account]
            if row.suppliedLabel == nil { row.suppliedLabel = legacyDevice }
            guard let legacyDevice else { return row }
            let original = row.windows ?? []
            var suppressedByCodex = false
            row.windows = original.filter { window in
                if row.provider == "openai", window.id == "168h", legacyDevice.lowercased().contains("openclaw") {
                    if hiddenOpenClaw.contains(row.account) {
                        suppressedByCodex = true
                        return false
                    }
                    if conflictedOpenClaw.contains(row.account) {
                        return true
                    }
                }
                let pool = row.provider + "/" + window.id + "/" + row.displayName(for: window)
                guard let replica = QuotaWindowReading(window, pool: pool, observed: input.observed(window)) else { return true }
                if legacyReadings.contains(where: { $0.hasSameReset(as: replica) && $0.remaining == replica.remaining }) { return false }
                legacyReadings.append(replica)
                return true
            }
            let balanceKey = row.balance.map { [row.provider, row.balanceUnit ?? "", $0] }
            let keepBalance = suppressedByCodex
                ? (row.balance?.isEmpty == false)
                : (balanceKey.map { legacyBalances.insert($0).inserted } ?? false)
            if !original.isEmpty, row.windows?.isEmpty == true, !keepBalance {
                if suppressedByCodex { suppressedCodexReplicas.insert(row.id) }
                return nil
            }
            return row
        }
        return (accounts, suppressedCodexReplicas)
    }

    private func sortedQuotaRows() -> [Quota] {
        (quotaDetails ?? quotas).sorted {
            let a = $0.observation ?? .distantPast, b = $1.observation ?? .distantPast
            return a == b ? $0.id < $1.id : a > b
        }
    }

    private func conflictedOpenClawReadings() -> [String: QuotaWindowReading] {
        guard let accounts = codexReplicaState?.conflictedAccounts, !accounts.isEmpty else { return [:] }
        let wanted = Set(accounts)
        var readings: [String: QuotaWindowReading] = [:]
        for row in (quotaDetails ?? quotas) where row.provider == "openai" && wanted.contains(row.account) {
            guard let window = (row.windows ?? []).first(where: { $0.id == "168h" }),
                  let reading = QuotaWindowReading(window, pool: "week", observed: row.observed(window)) else { continue }
            readings[row.account] = reading
        }
        return readings
    }

    private func evaluateCodexReplicas(
        priorFingerprints: [CodexWeekReplica],
        priorConflicted: [String: QuotaWindowReading],
        rows inputRows: [Quota]? = nil,
        devicesByID inputDevices: [String: String]? = nil
    ) -> CodexReplicaState {
        let rows = inputRows ?? sortedQuotaRows()
        let devicesByID = inputDevices ?? Dictionary(devices.map { ($0.id, $0.name) }, uniquingKeysWith: { name, _ in name })
        let priorByAccount = Self.indexCodexReplicaLinks(priorFingerprints)
        let openClawRows = rows.filter {
            $0.provider == "openai" && devicesByID[$0.account]?.lowercased().contains("openclaw") == true &&
            ($0.windows ?? []).contains { $0.id == "168h" }
        }
        guard !openClawRows.isEmpty || !priorByAccount.isEmpty else {
            return CodexReplicaState(hiddenAccounts: [], conflictedAccounts: [], fingerprints: [])
        }

        let codexWeeks = codexPrimaryWeeks(in: rows, devicesByID: devicesByID)
        let allCodexReadings = allCodexPrimaryWeekReadings(codexWeeks: codexWeeks)
        var hidden = Set<String>()
        var conflicted = Set<String>()
        var activeFingerprints: [String: CodexWeekReplica] = [:]
        var presentOpenClaw = Set<String>()

        for row in openClawRows {
            guard let window = (row.windows ?? []).first(where: { $0.id == "168h" }),
                  let replica = QuotaWindowReading(window, pool: "week", observed: row.observed(window)) else { continue }
            presentOpenClaw.insert(row.account)
            switch evaluateOpenClawReplica(
                account: row.account, window: window, replica: replica, codexWeeks: codexWeeks,
                allCodexReadings: allCodexReadings, priorLink: priorByAccount[row.account],
                priorConflicted: priorConflicted[row.account]
            ) {
            case .hide(let fingerprint):
                hidden.insert(row.account)
                if let fingerprint { activeFingerprints[row.account] = fingerprint }
            case .keep(let retained, let isConflicted):
                if isConflicted { conflicted.insert(row.account) }
                if let retained { activeFingerprints[row.account] = retained }
            }
        }

        for (account, link) in priorByAccount where !presentOpenClaw.contains(account) && devicesByID[account] != nil {
            if let retained = retainAbsentLink(link, codexWeeks: codexWeeks, allCodexReadings: allCodexReadings) {
                activeFingerprints[account] = retained
            }
        }
        return CodexReplicaState(
            hiddenAccounts: hidden.sorted(),
            conflictedAccounts: conflicted.sorted(),
            fingerprints: activeFingerprints.values.sorted { $0.account < $1.account }
        )
    }

    private func evaluateOpenClawReplica(
        account: String,
        window: Quota.Window,
        replica: QuotaWindowReading,
        codexWeeks: [CodexPrimaryWeek],
        allCodexReadings: [QuotaWindowReading],
        priorLink: CodexWeekReplica?,
        priorConflicted: QuotaWindowReading?
    ) -> OpenClawReplicaDecision {
        // Keep a previously persisted rejection idempotent for the exact same (or older) disputed reading.
        if let disputed = priorConflicted, replica.matchesDisputedReading(disputed) {
            return .keep(retainedFingerprint: nil, conflicted: true)
        }

        let priorForWindow: (link: CodexWeekReplica, fp: QuotaWindowReading)? = priorLink.flatMap { link in
            guard let fp = Self.fingerprintReading(link),
                  replica.matchesReset(fp.reset, tolerance: QuotaWindowReading.legacyResetTolerance) else { return nil }
            return (link, fp)
        }

        // Without live quotaDetails: never create links or hide across resets; only hold valid prior evidence unless contradicted.
        guard hasLiveQuotaDetails else {
            var priorConflictedNow = false
            let retained: CodexWeekReplica? = priorForWindow.flatMap { prior in
                let peers = allCodexReadings.filter {
                    $0.matchesReset(prior.fp.reset, tolerance: QuotaWindowReading.codexResetTolerance) ||
                    $0.matchesReset(replica.reset, tolerance: QuotaWindowReading.codexResetTolerance)
                }
                if Self.hasResetConflict(readings: [prior.fp, replica] + peers) {
                    priorConflictedNow = true
                    return nil
                }
                return prior.link
            }
            let matching = codexWeeks.filter { $0.reading.matchesReset(replica.reset, tolerance: QuotaWindowReading.legacyResetTolerance) }
            guard !matching.isEmpty else { return .keep(retainedFingerprint: retained, conflicted: priorConflictedNow) }
            let peers = allCodexReadings.filter { $0.matchesReset(replica.reset, tolerance: QuotaWindowReading.legacyResetTolerance) }
            guard !priorConflictedNow, !Self.hasResetConflict(readings: [replica] + peers) else {
                return .keep(retainedFingerprint: nil, conflicted: true)
            }
            return matching.contains { $0.reading.isEqualOrAhead(of: replica) }
                ? .hide(fingerprint: retained)
                : .keep(retainedFingerprint: retained, conflicted: false)
        }

        let sameWindow = codexWeeks.filter { $0.reading.matchesReset(replica.reset, tolerance: QuotaWindowReading.codexResetTolerance) }
        if !sameWindow.isEmpty {
            guard sameWindow.count == 1, let target = sameWindow.first, target.isVerified else {
                return .keep(retainedFingerprint: nil, conflicted: true)
            }
            var retained: CodexWeekReplica? = nil
            if let prior = priorForWindow {
                guard prior.link.codexAccount == target.quota.account,
                      prior.link.codexWindowID == target.window.id else {
                    return .keep(retainedFingerprint: nil, conflicted: true)
                }
                var kept = prior.link
                kept.supersededAt = nil
                retained = kept
            }
            let peers = allCodexReadings.filter { $0.matchesReset(replica.reset, tolerance: QuotaWindowReading.codexResetTolerance) }
            switch Self.verifySameWindowEvidence(
                target: target, replica: replica, peers: peers, priorFingerprint: priorForWindow?.fp
            ) {
            case .conflicted:
                return .keep(retainedFingerprint: nil, conflicted: true)
            case .verified:
                if let resetAt = window.resetAt, let observed = replica.observed {
                    let link = CodexWeekReplica(
                        account: account, codexAccount: target.quota.account, codexWindowID: target.window.id,
                        matchedResetAt: resetAt, matchedObservedAt: Self.isoTimestamp(observed),
                        matchedRemaining: replica.remaining
                    )
                    return target.reading.isEqualOrAhead(of: replica)
                        ? .hide(fingerprint: link)
                        : .keep(retainedFingerprint: link, conflicted: false)
                }
            case .unbracketed:
                break
            }
            // Keep baseline 2s tolerance for unlinked same-window dedup; never widen initial pairing to 59s.
            guard retained != nil || target.reading.matchesReset(replica.reset, tolerance: QuotaWindowReading.legacyResetTolerance) else {
                return .keep(retainedFingerprint: nil, conflicted: false)
            }
            return target.reading.isEqualOrAhead(of: replica)
                ? .hide(fingerprint: retained)
                : .keep(retainedFingerprint: retained, conflicted: false)
        }

        // Cross-reset suppression requires an existing same-window fingerprint for this exact old window.
        guard let observed = replica.observed, let prior = priorForWindow else {
            return .keep(retainedFingerprint: nil, conflicted: false)
        }
        let targets = codexWeeks.filter {
            $0.isVerified && $0.quota.account == prior.link.codexAccount && $0.window.id == prior.link.codexWindowID
        }
        guard targets.count == 1, let target = targets.first else {
            return .keep(retainedFingerprint: nil, conflicted: true)
        }
        guard let targetObserved = target.reading.observed, targetObserved > observed,
              target.reading.reset.timeIntervalSince(prior.fp.reset) >= QuotaWindowReading.codexNewWindowShift,
              target.reading.reset.timeIntervalSince(replica.reset) >= QuotaWindowReading.codexNewWindowShift else {
            return .keep(retainedFingerprint: nil, conflicted: false)
        }
        let peers = allCodexReadings.filter {
            $0.matchesReset(prior.fp.reset, tolerance: QuotaWindowReading.codexResetTolerance) ||
            $0.matchesReset(replica.reset, tolerance: QuotaWindowReading.codexResetTolerance)
        }
        guard !Self.hasResetConflict(readings: [prior.fp, replica] + peers) else {
            return .keep(retainedFingerprint: nil, conflicted: true)
        }
        let start = Self.codexCycleStart(target.quota, target.window, recorded: prior.link.supersededAt.flatMap(UsageDay.timestamp))
        guard let start, observed < start else { return .keep(retainedFingerprint: nil, conflicted: false) }
        var updated = prior.link
        updated.supersededAt = Self.isoTimestamp(start)
        return .hide(fingerprint: updated)
    }

    private func codexPrimaryWeeks(in rows: [Quota], devicesByID: [String: String]) -> [CodexPrimaryWeek] {
        rows.flatMap { quota -> [CodexPrimaryWeek] in
            guard quota.provider == "codex" else { return [] }
            let verified = hasLiveQuotaDetails && Self.isLowercaseSHA256Hex(quota.account) &&
                devicesByID[quota.account] == nil &&
                !quotas.contains { $0.provider == "codex" && $0.account == quota.account }
            return (quota.windows ?? []).compactMap { window in
                guard Self.isCodexPrimaryWeekWindow(quota, window),
                      let reading = QuotaWindowReading(window, pool: "week", observed: quota.observed(window)) else { return nil }
                return CodexPrimaryWeek(quota: quota, window: window, isVerified: verified, reading: reading)
            }
        }
    }

    private func allCodexPrimaryWeekReadings(codexWeeks: [CodexPrimaryWeek]) -> [QuotaWindowReading] {
        var readings = codexWeeks.map(\.reading)
        guard quotaDetails != nil else { return readings }
        for quota in quotas where quota.provider == "codex" {
            for window in quota.windows ?? [] where Self.isCodexPrimaryWeekWindow(quota, window) {
                if let reading = QuotaWindowReading(window, pool: "week", observed: quota.observed(window)) {
                    readings.append(reading)
                }
            }
        }
        return readings
    }

    private func retainAbsentLink(
        _ link: CodexWeekReplica,
        codexWeeks: [CodexPrimaryWeek],
        allCodexReadings: [QuotaWindowReading]
    ) -> CodexWeekReplica? {
        guard let fp = Self.fingerprintReading(link) else { return nil }
        let peers = allCodexReadings.filter { $0.matchesReset(fp.reset, tolerance: QuotaWindowReading.codexResetTolerance) }
        guard !Self.hasResetConflict(readings: [fp] + peers) else { return nil }
        guard hasLiveQuotaDetails else { return link }
        let matching = codexWeeks.filter {
            $0.isVerified && $0.quota.account == link.codexAccount && $0.window.id == link.codexWindowID
        }
        let competing = codexWeeks.contains {
            ($0.quota.account != link.codexAccount || $0.window.id != link.codexWindowID) &&
            $0.reading.matchesReset(fp.reset, tolerance: QuotaWindowReading.codexResetTolerance)
        }
        guard matching.count == 1, let target = matching.first, !competing,
              target.reading.reset.timeIntervalSince(fp.reset) >= -QuotaWindowReading.legacyResetTolerance else { return nil }
        var retained = link
        if target.reading.reset.timeIntervalSince(fp.reset) >= QuotaWindowReading.codexNewWindowShift,
           let start = Self.codexCycleStart(target.quota, target.window, recorded: link.supersededAt.flatMap(UsageDay.timestamp)) {
            retained.supersededAt = Self.isoTimestamp(start)
        }
        return retained
    }

    // Unified same-window check: stream-merges sorted basis.current.readings with small sorted extra points
    // (target, replica, raw peers, prior fingerprint). Raw peers and prior fingerprint only veto; only target
    // and basis.current.readings can supply asynchronous before/after bracket evidence.
    private static func verifySameWindowEvidence(
        target: CodexPrimaryWeek,
        replica: QuotaWindowReading,
        peers: [QuotaWindowReading],
        priorFingerprint: QuotaWindowReading?
    ) -> SameWindowEvidence {
        let vetoReadings = peers + (priorFingerprint.map { [$0] } ?? [])
        guard target.reading.remaining.isFinite, (0...100).contains(target.reading.remaining),
              replica.remaining.isFinite, (0...100).contains(replica.remaining) else {
            return .conflicted
        }
        guard let targetObserved = target.reading.observed, let replicaObserved = replica.observed else {
            return hasResetConflict(readings: [target.reading, replica] + vetoReadings) ? .conflicted : .unbracketed
        }
        let resetSec = QuotaWindowReading.wholeSecond(target.reading.reset)
        let exactReset = resetSec == QuotaWindowReading.wholeSecond(replica.reset)
        let inWindow = QuotaWindowReading.isInWeekWindow(targetObserved, reset: target.reading.reset) &&
            QuotaWindowReading.isInWeekWindow(replicaObserved, reset: replica.reset)
        let exactMainMatch = exactReset && inWindow && target.reading.isExactSameReading(as: replica)
        let windowStartSec = resetSec - QuotaWindowReading.weekDurationSeconds
        let basisLowerSec = windowStartSec - Int64(QuotaWindowReading.codexResetTolerance)
        let targetSec = QuotaWindowReading.wholeSecond(targetObserved)
        let replicaSec = QuotaWindowReading.wholeSecond(replicaObserved)
        let eps = QuotaWindowReading.percentTolerance

        var extras: [(sec: Int64, remaining: Double, canBracket: Bool)] = [
            (targetSec, target.reading.remaining, true),
            (replicaSec, replica.remaining, false)
        ]
        var untimedRemainings: [Double] = []
        for r in vetoReadings {
            guard r.remaining.isFinite, (0...100).contains(r.remaining) else { return .conflicted }
            if let obs = r.observed {
                extras.append((QuotaWindowReading.wholeSecond(obs), r.remaining, false))
            } else {
                untimedRemainings.append(r.remaining)
            }
        }
        extras.sort { $0.sec < $1.sec }

        let basisReadings = target.window.basis?.current.readings ?? []
        var bi = 0
        var ei = 0
        var nextBasis: (sec: Int64, remaining: Double)? = nil
        var allBasisValid = true
        var isBasisOrdered = true
        var prevBasisSec: Int64? = nil
        var prevSec: Int64? = nil
        var prevRemaining: Double = 0
        var nearestBefore: (sec: Int64, remaining: Double)? = nil
        var nearestAfter: (sec: Int64, remaining: Double)? = nil

        func advanceBasis() {
            nextBasis = nil
            while bi < basisReadings.count {
                let item = basisReadings[bi]
                bi += 1
                guard item.remainingPercent.isFinite, (0...100).contains(item.remainingPercent),
                      let date = UsageDay.timestamp(item.at) else {
                    allBasisValid = false
                    continue
                }
                let sec = QuotaWindowReading.wholeSecond(date)
                guard sec >= basisLowerSec && sec < resetSec else {
                    allBasisValid = false
                    continue
                }
                nextBasis = (sec, item.remainingPercent)
                return
            }
        }

        advanceBasis()
        while nextBasis != nil || ei < extras.count {
            let cur: (sec: Int64, remaining: Double, canBracket: Bool)
            let fromBasis: Bool
            if let b = nextBasis, ei >= extras.count || b.sec <= extras[ei].sec {
                cur = (b.sec, b.remaining, true)
                fromBasis = true
                advanceBasis()
            } else {
                cur = extras[ei]
                fromBasis = false
                ei += 1
            }

            if fromBasis {
                if let prevBasisSec, cur.sec < prevBasisSec { isBasisOrdered = false }
                prevBasisSec = cur.sec
            }
            if untimedRemainings.contains(where: { abs($0 - cur.remaining) >= eps }) {
                return .conflicted
            }
            if let prevSec {
                if cur.sec < prevSec {
                    if !QuotaWindowReading.isMonotonicallyConsistent(
                        lhsSec: cur.sec, lhsRemaining: cur.remaining,
                        rhsSec: prevSec, rhsRemaining: prevRemaining
                    ) {
                        return .conflicted
                    }
                } else if cur.sec == prevSec {
                    if abs(cur.remaining - prevRemaining) >= eps { return .conflicted }
                } else if cur.remaining > prevRemaining + eps {
                    return .conflicted
                }
            }
            if prevSec == nil || cur.sec >= prevSec! {
                prevSec = cur.sec
                prevRemaining = cur.remaining
            }

            if cur.canBracket, cur.sec >= windowStartSec && cur.sec < resetSec {
                if cur.sec <= replicaSec, nearestBefore.map({ cur.sec >= $0.sec }) ?? true {
                    nearestBefore = (cur.sec, cur.remaining)
                }
                if cur.sec >= replicaSec, nearestAfter.map({ cur.sec <= $0.sec }) ?? true {
                    nearestAfter = (cur.sec, cur.remaining)
                }
            }
        }

        guard exactReset && inWindow && allBasisValid && isBasisOrdered else { return .unbracketed }
        if exactMainMatch { return .verified }
        guard !basisReadings.isEmpty, let before = nearestBefore, let after = nearestAfter else { return .unbracketed }
        return abs(before.remaining - replica.remaining) < eps && abs(after.remaining - replica.remaining) < eps
            ? .verified : .unbracketed
    }

    private static func isCodexPrimaryWeekWindow(_ quota: Quota, _ window: Quota.Window) -> Bool {
        quota.provider == "codex" &&
        (window.id == "codex-primary" || window.id == "codex-secondary") &&
        quota.shortWindow(window) == "7d"
    }

    private static func isLowercaseSHA256Hex(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    private static func fingerprintReading(_ link: CodexWeekReplica) -> QuotaWindowReading? {
        guard isLowercaseSHA256Hex(link.codexAccount),
              link.codexWindowID == "codex-primary" || link.codexWindowID == "codex-secondary",
              let reset = UsageDay.timestamp(link.matchedResetAt),
              let observed = UsageDay.timestamp(link.matchedObservedAt) else { return nil }
        return QuotaWindowReading(pool: "week", reset: reset, remaining: link.matchedRemaining, observed: observed)
    }

    private static func hasResetConflict(readings: [QuotaWindowReading]) -> Bool {
        readings.indices.contains { i in
            readings[(i + 1)...].contains { !readings[i].isMonotonicallyConsistent(with: $0) }
        }
    }

    private static func codexCycleStart(_ quota: Quota, _ window: Quota.Window, recorded: Date? = nil) -> Date? {
        let basisStart = window.basis?.current.readings.compactMap { UsageDay.timestamp($0.at) }.min()
        return [basisStart, recorded, quota.observed(window)].compactMap { $0 }.min()
    }

    private static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func indexCodexReplicaLinks(_ links: [CodexWeekReplica]) -> [String: CodexWeekReplica] {
        var byAccount: [String: CodexWeekReplica] = [:]
        var ambiguous = Set<String>()
        for link in links where fingerprintReading(link) != nil {
            if byAccount[link.account] != nil {
                ambiguous.insert(link.account)
            } else {
                byAccount[link.account] = link
            }
        }
        for account in ambiguous { byAccount.removeValue(forKey: account) }
        return byAccount
    }
}
