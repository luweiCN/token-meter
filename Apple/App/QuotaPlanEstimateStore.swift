import Foundation

struct QuotaPlanEstimateKey: Codable, Hashable, Sendable {
    let sourceID: String
    let planID: UUID
    let planName: String
    let provider: String
    let account: String
    let pool: String?
    let windowID: String?
    let isBalance: Bool
    let entries: [LocalQuotaPlan.Entry]
    let resetAt: String?
    let balance: String?
    let balanceUnit: String?

    static func make(
        sourceID: String,
        plan: LocalQuotaPlan,
        configuration: LocalQuotaPlan.Configuration,
        report: UsageReport,
        quota: UsageReport.Quota?,
        window: UsageReport.Quota.Window?,
        allowUnconfirmed: Bool = false
    ) -> Self? {
        guard plan.source == sourceID, !configuration.entries.isEmpty else { return nil }
        let target = configuration.target
        if target.isProviderOnly {
            guard target.window == nil else { return nil }
            return Self(
                sourceID: sourceID,
                planID: plan.id,
                planName: plan.name,
                provider: target.provider,
                account: "",
                pool: nil,
                windowID: nil,
                isBalance: false,
                entries: configuration.entries,
                resetAt: nil,
                balance: nil,
                balanceUnit: nil
            )
        }
        guard let quota, quota.provider == target.provider, quota.account == target.account else { return nil }
        guard allowUnconfirmed || report.isConfirmedQuotaAccount(quota) else { return nil }
        if let windowID = target.window {
            guard let window, window.id == windowID else { return nil }
            let pool = target.provider == "antigravity" ? AntigravityQuotaPool(window: windowID)?.rawValue : nil
            if target.provider == "antigravity", pool == nil { return nil }
            return Self(
                sourceID: sourceID,
                planID: plan.id,
                planName: plan.name,
                provider: target.provider,
                account: quota.account,
                pool: pool,
                windowID: window.id,
                isBalance: false,
                entries: configuration.entries,
                resetAt: window.resetAt,
                balance: nil,
                balanceUnit: nil
            )
        }
        guard let balance = quota.balance, !balance.isEmpty else { return nil }
        return Self(
            sourceID: sourceID,
            planID: plan.id,
            planName: plan.name,
            provider: target.provider,
            account: quota.account,
            pool: nil,
            windowID: nil,
            isBalance: true,
            entries: configuration.entries,
            resetAt: nil,
            balance: balance,
            balanceUnit: quota.balanceUnit
        )
    }
}

struct QuotaPlanRequestKey: Hashable, Sendable {
    let cacheKey: QuotaPlanEstimateKey
    let snapshotReceivedAt: Date
    let readingObservedAt: Date?
    let reviewCutoff: Date?
    let budgetMicros: Int64?
}

enum QuotaPlanLiveResult: Sendable {
    case estimate(QuotaModelPlan)
    case invalidated(String)
    case transientFailure(String)
}

struct QuotaPlanDisplayState: Sendable {
    let result: QuotaPlanPreviewResult?
    let cachedAt: Date?
    let matchesCurrentReading: Bool
    let needsRefresh: Bool
}

struct CachedQuotaPlanEstimate: Codable, Sendable {
    private static let percentTolerance = 0.000001

    let key: QuotaPlanEstimateKey
    let estimate: QuotaModelPlan
    let estimatedAt: Date
    let snapshotReceivedAt: Date
    let readingObservedAt: Date?
    let readingRemainingPercent: Double?
    let budgetMicros: Int64?
    var isFromDiskCache: Bool

    private enum CodingKeys: String, CodingKey {
        case key, estimate, estimatedAt, snapshotReceivedAt, readingObservedAt, readingRemainingPercent, budgetMicros
    }

    init(
        key: QuotaPlanEstimateKey,
        estimate: QuotaModelPlan,
        estimatedAt: Date,
        snapshotReceivedAt: Date,
        readingObservedAt: Date?,
        readingRemainingPercent: Double? = nil,
        budgetMicros: Int64?,
        isFromDiskCache: Bool = false
    ) {
        self.key = key
        self.estimate = estimate
        self.estimatedAt = estimatedAt
        self.snapshotReceivedAt = snapshotReceivedAt
        self.readingObservedAt = readingObservedAt
        self.readingRemainingPercent = readingRemainingPercent
        self.budgetMicros = budgetMicros
        self.isFromDiskCache = isFromDiskCache
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(QuotaPlanEstimateKey.self, forKey: .key)
        estimate = try container.decode(QuotaModelPlan.self, forKey: .estimate)
        estimatedAt = try container.decode(Date.self, forKey: .estimatedAt)
        snapshotReceivedAt = try container.decode(Date.self, forKey: .snapshotReceivedAt)
        readingObservedAt = try container.decodeIfPresent(Date.self, forKey: .readingObservedAt)
        readingRemainingPercent = try container.decodeIfPresent(Double.self, forKey: .readingRemainingPercent)
        budgetMicros = try container.decodeIfPresent(Int64.self, forKey: .budgetMicros)
        isFromDiskCache = true
    }

    var displayTimestamp: Date { readingObservedAt ?? estimatedAt }

    static func isUsableEstimate(_ estimate: QuotaModelPlan, entries: [LocalQuotaPlan.Entry]) -> Bool {
        guard estimate.error == nil else { return false }
        if entries.contains(where: { $0.mode == .share }) {
            guard let budget = estimate.budgetMicros, budget > 0 else { return false }
            return estimate.totalTokens != nil || estimate.totalCostMicros != nil
        }
        return estimate.totalTokens != nil || estimate.totalCostMicros != nil ||
            estimate.allocations.contains { $0.tokens != nil || $0.costMicros != nil }
    }

    func isValid(
        in snapshot: UsageSnapshot,
        quota: UsageReport.Quota?,
        window: UsageReport.Quota.Window?,
        configuration: LocalQuotaPlan.Configuration,
        at now: Date
    ) -> Bool {
        guard snapshot.sourceID == key.sourceID,
              Self.isUsableEstimate(estimate, entries: configuration.entries) else { return false }
        let needsBudget = configuration.entries.contains { $0.mode == .share }
        if !key.account.isEmpty {
            guard let quota, snapshot.report.isConfirmedQuotaAccount(quota) else { return false }
        }
        if key.windowID != nil {
            guard let quota, let window,
                  quota.provider == key.provider, quota.account == key.account,
                  window.id == key.windowID, !window.hasReset(at: now),
                  window.resetAt == key.resetAt else { return false }
            let currentObs = quota.observed(window)
            if let cachedObs = readingObservedAt, let currentObs {
                if cachedObs > currentObs { return false }
                // Same-second conflict with a different remaining reading must not reuse the cached estimate.
                if cachedObs == currentObs,
                   let cachedRemaining = readingRemainingPercent,
                   let currentRemaining = window.remainingPercent,
                   abs(cachedRemaining - currentRemaining) >= Self.percentTolerance {
                    return false
                }
            }
            if window.resetAt == nil, readingObservedAt != currentObs { return false }
            if snapshot.report.hasLiveQuotaDetails || (key.provider == "antigravity" && window.reviewCutoff != nil),
               window.projection?.fullCostMicros == nil,
               needsBudget || estimate.budgetMicros != nil || budgetMicros != nil {
                return false
            }
            return true
        }
        if key.isBalance {
            guard let quota,
                  quota.provider == key.provider, quota.account == key.account,
                  let currentBalance = quota.balance, !currentBalance.isEmpty,
                  currentBalance == key.balance, quota.balanceUnit == key.balanceUnit else { return false }
            if let cachedObs = readingObservedAt, let currentObs = quota.observation, cachedObs > currentObs {
                return false
            }
            if snapshot.report.hasLiveQuotaDetails,
               quota.balanceEstimate?.costMicros == nil,
               needsBudget || estimate.budgetMicros != nil || budgetMicros != nil {
                return false
            }
            return true
        }
        return key.account.isEmpty && !key.isBalance && key.windowID == nil
    }

    func isWithdrawn(in snapshot: UsageSnapshot) -> Bool {
        guard snapshot.sourceID == key.sourceID,
              snapshot.report.hasLiveQuotaDetails || (key.provider == "antigravity" && key.windowID != nil)
        else { return false }
        let usesBudget = key.entries.contains { $0.mode == .share } || estimate.budgetMicros != nil || budgetMicros != nil
        if let windowID = key.windowID {
            guard let quota = snapshot.report.quotaAccounts.first(where: {
                $0.provider == key.provider && $0.account == key.account
            }), snapshot.report.isConfirmedQuotaAccount(quota),
                  let window = quota.windows?.first(where: { $0.id == windowID }) else { return false }
            if key.provider == "antigravity", let cutoff = window.reviewCutoff,
               window.matchesAntigravityReset(key.resetAt.flatMap(UsageDay.timestamp)) {
                if let cachedObs = readingObservedAt, cachedObs > cutoff { return false }
                if usesBudget, window.projection?.fullCostMicros == nil { return true }
                if let cachedObs = readingObservedAt, let trustedAt = quota.observed(window), cachedObs > trustedAt {
                    return true
                }
            }
            guard snapshot.report.hasLiveQuotaDetails, window.resetAt == key.resetAt else { return false }
            if usesBudget, window.projection?.fullCostMicros == nil {
                return true
            }
            if let cachedObs = readingObservedAt, let currentObs = quota.observed(window),
               cachedObs == currentObs,
               let cachedRemaining = readingRemainingPercent,
               let currentRemaining = window.remainingPercent,
               abs(cachedRemaining - currentRemaining) >= Self.percentTolerance {
                return true
            }
            return false
        }
        if key.isBalance {
            guard snapshot.report.hasLiveQuotaDetails, let quota = snapshot.report.quotaAccounts.first(where: {
                $0.provider == key.provider && $0.account == key.account
            }), snapshot.report.isConfirmedQuotaAccount(quota),
                  quota.balance == key.balance, quota.balanceUnit == key.balanceUnit else { return false }
            return usesBudget && quota.balanceEstimate?.costMicros == nil
        }
        return false
    }

    func isFresh(
        in snapshot: UsageSnapshot,
        readingObservedAt: Date?,
        readingRemainingPercent: Double?,
        budgetMicros: Int64?,
        at now: Date
    ) -> Bool {
        guard !isFromDiskCache, snapshot.offlineSince == nil, !snapshot.isStale(at: now),
              snapshot.sourceID == key.sourceID,
              snapshotReceivedAt == snapshot.receivedAt,
              self.readingObservedAt == readingObservedAt else { return false }
        if let currentRem = readingRemainingPercent, let cachedRem = self.readingRemainingPercent,
           abs(currentRem - cachedRem) >= Self.percentTolerance {
            return false
        }
        if let budgetMicros, self.budgetMicros != budgetMicros { return false }
        return true
    }

    func matchesReading(observedAt: Date?, remainingPercent: Double?, budgetMicros: Int64?) -> Bool {
        guard self.readingObservedAt == observedAt else { return false }
        if let remainingPercent, let cachedRem = self.readingRemainingPercent,
           abs(remainingPercent - cachedRem) >= Self.percentTolerance {
            return false
        }
        if let budgetMicros, let cachedBudget = self.budgetMicros, budgetMicros != cachedBudget {
            return false
        }
        return true
    }
}

enum QuotaPlanPreviewError: LocalizedError, Sendable {
    case invalidated(String)
    case transient(String)

    var errorDescription: String? {
        switch self {
        case .invalidated(let message), .transient(let message): message
        }
    }
}

struct QuotaPlanEstimateStore: Sendable {
    private struct FilePayload: Codable, Sendable {
        let version: Int
        let entries: [CachedQuotaPlanEstimate]
    }

    private static let currentVersion = 1
    private static let maxAge: TimeInterval = 30 * 86_400
    private static let maxEntries = 64

    let file: URL

    static let application = Self(file: URL.applicationSupportDirectory.appending(path: "quota-plan-estimates.json"))

    func load(now: Date = .now) -> [QuotaPlanEstimateKey: CachedQuotaPlanEstimate] {
        guard let data = try? Data(contentsOf: file),
              let payload = try? JSONDecoder().decode(FilePayload.self, from: data),
              payload.version == Self.currentVersion else { return [:] }
        var map: [QuotaPlanEstimateKey: CachedQuotaPlanEstimate] = [:]
        for entry in payload.entries where Self.shouldRetain(entry, at: now) {
            if Self.shouldAccept(entry, over: map[entry.key]) {
                map[entry.key] = entry
            }
        }
        return map
    }

    func save(_ entries: [QuotaPlanEstimateKey: CachedQuotaPlanEstimate], now: Date = .now) throws {
        let retained = entries.values
            .filter { Self.shouldRetain($0, at: now) }
            .sorted { $0.estimatedAt > $1.estimatedAt }
            .prefix(Self.maxEntries)
        if retained.isEmpty {
            do {
                try FileManager.default.removeItem(at: file)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                return
            }
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = FilePayload(version: Self.currentVersion, entries: Array(retained))
        try JSONEncoder().encode(payload).write(
            to: file,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    static func shouldAccept(_ incoming: CachedQuotaPlanEstimate, over existing: CachedQuotaPlanEstimate?) -> Bool {
        guard let existing else { return true }
        if let incomingObs = incoming.readingObservedAt, let existingObs = existing.readingObservedAt {
            if incomingObs < existingObs { return false }
            if incomingObs > existingObs { return true }
        }
        if incoming.snapshotReceivedAt < existing.snapshotReceivedAt { return false }
        if incoming.snapshotReceivedAt == existing.snapshotReceivedAt,
           incoming.estimatedAt < existing.estimatedAt {
            return false
        }
        return true
    }

    static func matchesAnyPlan(
        _ key: QuotaPlanEstimateKey,
        in plans: [LocalQuotaPlan],
        snapshot: UsageSnapshot?,
        allowUnconfirmed: Bool = false
    ) -> Bool {
        guard let plan = plans.first(where: {
            $0.id == key.planID && $0.source == key.sourceID && $0.name == key.planName
        }) else { return false }
        return plan.configurations.contains { config in
            let target = config.target
            guard target.provider == key.provider,
                  config.entries == key.entries else { return false }
            let targetIsBalance = target.window == nil && !target.account.isEmpty
            guard targetIsBalance == key.isBalance else { return false }
            let keyIsProviderOnly = key.account.isEmpty && !key.isBalance && key.windowID == nil
            guard target.isProviderOnly == keyIsProviderOnly else { return false }
            let targetPool = target.provider == "antigravity" ? AntigravityQuotaPool(window: target.window)?.rawValue : nil
            guard targetPool == key.pool else { return false }
            if target.isProviderOnly { return true }
            if target.account == key.account {
                guard !allowUnconfirmed, let snapshot, snapshot.sourceID == key.sourceID else { return true }
                if snapshot.report.devices.contains(where: { $0.id == key.account }) ||
                    snapshot.report.quotas.contains(where: { $0.provider == key.provider && $0.account == key.account }) {
                    return false
                }
                return true
            }
            guard let snapshot, snapshot.sourceID == key.sourceID else { return false }
            let providerAccounts = snapshot.report.quotaAccounts.filter { $0.provider == key.provider }
            // Never silently rebind to a lone account when the saved account does not match.
            guard !providerAccounts.contains(where: { $0.account == target.account }) else { return false }
            let legacyMatches = providerAccounts.filter { $0.legacyAccounts?.contains(target.account) == true }
            guard legacyMatches.count == 1, let matched = legacyMatches.first, matched.account == key.account else {
                return false
            }
            return allowUnconfirmed || snapshot.report.isConfirmedQuotaAccount(matched)
        }
    }

    private static func shouldRetain(_ entry: CachedQuotaPlanEstimate, at now: Date) -> Bool {
        guard CachedQuotaPlanEstimate.isUsableEstimate(entry.estimate, entries: entry.key.entries),
              now.timeIntervalSince(entry.estimatedAt) <= Self.maxAge else { return false }
        if entry.key.windowID != nil, let resetAt = entry.key.resetAt,
           let resetDate = UsageDay.timestamp(resetAt), resetDate <= now {
            return false
        }
        return true
    }
}
