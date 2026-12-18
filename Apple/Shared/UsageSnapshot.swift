import Foundation

struct UsageReport: Codable, Sendable {
    struct Device: Codable, Identifiable, Sendable {
        let id: String
        let name: String
        let os: String
        let observed: TimeInterval
        let tokens: Int64
        let costMicros: Int64
        let unknownCost: Int64
        let unknownTokens: Int64
        let partialSources: Int?
        var activity: Activity? = nil

        var observedAt: Date { Date(timeIntervalSince1970: observed) }
    }

    struct Activity: Codable, Sendable {
        struct Group: Codable, Identifiable, Sendable {
            let name: String
            let conversations: Int

            var id: String { name }
        }

        let from: String
        let to: String
        let projectCount: Int
        let agentCount: Int
        let conversationCount: Int
        let byAgent: [Group]
        let byProject: [Group]
        var partial: Bool? = nil
    }

    struct Model: Codable, Equatable, Identifiable, Sendable {
        let agent: String
        let model: String
        let input: Int64
        let output: Int64
        let cacheRead: Int64
        let cacheWrite: Int64
        let unknownTokens: Int64
        let costMicros: Int64
        let unknownCost: Int64

        var id: String { agent + "\u{0}" + model }
        var tokens: Int64 { input + output + cacheRead + cacheWrite }
    }

    struct Quota: Codable, Identifiable, Sendable {
        struct Window: Codable, Equatable, Identifiable, Sendable {
            let id: String
            let label: String
            let remainingPercent: Double?
            let resetAt: String?
            let usedAmount: String?
            let remainingAmount: String?
            let totalAmount: String?
            let unit: String?
            var observedAt: String? = nil
            var reviewedThrough: String? = nil
            var estimate: QuotaValuation? = nil
            var estimateStatus: String? = nil
            var estimateContext: QuotaEstimateContext? = nil
            var previousResetAt: String? = nil
            var recordedUsage: QuotaWindowUsage? = nil
            var basis: QuotaWindowBasis? = nil

            var resetDate: Date? { resetAt.flatMap(UsageDay.timestamp) }
            var observation: Date? { observedAt.flatMap(UsageDay.timestamp) }
            var reviewCutoff: Date? { reviewedThrough.flatMap(UsageDay.timestamp) }

            func matchesAntigravityReset(_ other: Date?) -> Bool {
                guard let resetDate, let other else { return false }
                return abs(resetDate.timeIntervalSince(other)) < 60
            }

            func hasReset(at date: Date) -> Bool {
                resetDate.map { $0 <= date } ?? false
            }
        }

        let provider: String
        let account: String
        var observedAt: String
        var windows: [Window]?
        var balance: String?
        var balanceUnit: String?
        var suppliedLabel: String? = nil
        var legacyAccounts: [String]? = nil
        var balanceEstimate: QuotaValuation? = nil
        var todayUsage: UsageTotals? = nil

        private enum CodingKeys: String, CodingKey {
            case provider, account, observedAt, windows, balance, balanceUnit, legacyAccounts, balanceEstimate, todayUsage
            case suppliedLabel = "accountLabel"
        }

        var id: String { identifier(for: account) }
        var name: String { ProviderNames.label(provider) }
        var observation: Date? { UsageDay.timestamp(observedAt) }

        var accountLabel: String? {
            if let suppliedLabel, !suppliedLabel.isEmpty { return suppliedLabel }
            if account.isEmpty || (account.count == 64 && account.allSatisfy(\.isHexDigit)) {
                return nil
            }
            return account
        }

        func matches(_ identifier: String) -> Bool {
            id == identifier || legacyAccounts?.contains { self.identifier(for: $0) == identifier } == true
        }

        private func identifier(for account: String) -> String {
            "\(provider.utf8.count):\(provider)\(account)"
        }
    }

    struct CodexWeekReplica: Codable, Equatable, Sendable {
        let account: String
        let codexAccount: String
        let codexWindowID: String
        let matchedResetAt: String
        let matchedObservedAt: String
        let matchedRemaining: Double
        var supersededAt: String? = nil
    }

    struct CodexReplicaState: Codable, Equatable, Sendable {
        var hiddenAccounts: [String]
        var conflictedAccounts: [String]
        var fingerprints: [CodexWeekReplica]
    }

    let devices: [Device]
    let agents: [Model]
    var quotas: [Quota]
    let tokens: Int64
    let costMicros: Int64
    let unknownCost: Int64
    let unknownTokens: Int64
    var quotaDetails: [Quota]? = nil
    var planningProviders: [String]? = nil
    var timePrecision: String? = nil
    // Local-only decision & evidence carried by UsageSnapshot; omitted from UsageReport.CodingKeys so remote reports cannot set it.
    var codexReplicaState: CodexReplicaState? = nil
    var quotaDetailsFromCache: Bool = false

    private enum CodingKeys: String, CodingKey {
        case devices, agents, quotas, tokens, costMicros, unknownCost, unknownTokens
        case quotaDetails, planningProviders, timePrecision
    }

    var hasLiveQuotaDetails: Bool { quotaDetails != nil && !quotaDetailsFromCache }
    var quotaAccounts: [Quota] { displayQuotaAccounts() }

    var hasUsageReadings: Bool {
        !agents.isEmpty || tokens > 0 || costMicros > 0 || unknownCost > 0 || unknownTokens > 0
    }

    static func upcomingResets(in quotas: [Quota], at date: Date) -> [(quota: Quota, window: Quota.Window, reset: Date)] {
        quotas.flatMap { quota in
            (quota.windows ?? []).compactMap { window in
                window.resetDate.flatMap { $0 > date ? (quota, window, $0) : nil }
            }
        }.sorted { $0.reset < $1.reset }
    }
}

struct QuotaEstimateContext: Codable, Equatable, Sendable {
    struct Previous: Codable, Equatable, Sendable {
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

struct QuotaWindowBasis: Codable, Equatable, Sendable {
    struct Cycle: Codable, Equatable, Sendable {
        let readings: [Observation]
        let samples: [QuotaValuation.Sample]?
    }

    struct Observation: Codable, Equatable, Sendable {
        let at: String
        let remainingPercent: Double
    }

    struct CycleSummary: Codable, Equatable, Sendable {
        let from: String
        let through: String
        let samples: [QuotaValuation.Sample]?
    }

    let current: Cycle
    let previous: Cycle?
    let earlier: [CycleSummary]?
}

struct QuotaValuation: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Identifiable, Sendable {
        let from: Double
        let to: Double
        let fromAt: String?
        let toAt: String?
        let costMicros: Int64?
        let tokens: Int64?
        let costExcluded: Bool?
        let tokenExcluded: Bool?
        let historical: Bool?
        let cacheHitRate: Double?
        let models: [QuotaWindowUsage.Model]?
        var issues: [String]? = nil

        var id: String { "\(fromAt ?? "")/\(toAt ?? "")/\(from)/\(to)" }
    }

    let step: Double
    let stepCostMicros: Int64?
    let stepTokens: Int64?
    let costMicros: Int64?
    let tokens: Int64?
    let fullCostMicros: Int64?
    let fullTokens: Int64?
    let samples: [Sample]
    var segmentComparison: QuotaSegmentComparison? = nil
}

struct QuotaWindowUsage: Codable, Equatable, Sendable {
    struct Model: Codable, Equatable, Identifiable, Sendable {
        let model: String
        let tokens: Int64
        let costMicros: Int64
        let unknownCost: Int64?
        let cacheHitRate: Double?

        var id: String { model }
    }

    let from: String
    let through: String
    let partial: Bool?
    let models: [Model]
}

struct UsageSnapshot: Codable, Sendable {
    let sourceID: String
    let sourceName: String
    let day: String
    let receivedAt: Date
    var requestedAt: Date? = nil
    var isQuotaOverlay: Bool = false
    var quotaDetailsRequestedAt: Date? = nil
    var report: UsageReport
    var offlineSince: Date? = nil
    var dailyReadings: [UsageDayReading]? = nil
    var historyReadAt: Date? = nil

    private enum CodingKeys: String, CodingKey {
        case sourceID, sourceName, day, receivedAt, requestedAt, isQuotaOverlay, report, offlineSince, dailyReadings, historyReadAt
        case codexReplicaState, quotaDetailsFromCache, quotaDetailsRequestedAt
    }

    static let staleInterval: TimeInterval = 20 * 60

    func isToday(at time: Date) -> Bool { UsageDay.key(at: time) == day }

    func isStale(at time: Date) -> Bool {
        offlineSince != nil || !isToday(at: time) || time.timeIntervalSince(receivedAt) >= Self.staleInterval
    }

    var displayDay: String { UsageDay.display(day) }

    var liveQuotaDetailsRequestedAt: Date? {
        report.hasLiveQuotaDetails ? quotaDetailsRequestedAt : nil
    }

    func hasFresherQuotaDetails(than other: Self) -> Bool {
        guard let requestedAt = liveQuotaDetailsRequestedAt else { return false }
        return requestedAt > (other.liveQuotaDetailsRequestedAt ?? .distantPast)
    }
}

extension UsageSnapshot {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try container.decode(String.self, forKey: .sourceID)
        sourceName = try container.decode(String.self, forKey: .sourceName)
        day = try container.decode(String.self, forKey: .day)
        receivedAt = try container.decode(Date.self, forKey: .receivedAt)
        requestedAt = try container.decodeIfPresent(Date.self, forKey: .requestedAt)
        isQuotaOverlay = try container.decodeIfPresent(Bool.self, forKey: .isQuotaOverlay) ?? false
        quotaDetailsRequestedAt = try container.decodeIfPresent(Date.self, forKey: .quotaDetailsRequestedAt)
        var decodedReport = try container.decode(UsageReport.self, forKey: .report)
        decodedReport.codexReplicaState = try container.decodeIfPresent(
            UsageReport.CodexReplicaState.self, forKey: .codexReplicaState
        )
        decodedReport.quotaDetailsFromCache = try container.decodeIfPresent(
            Bool.self, forKey: .quotaDetailsFromCache
        ) ?? false
        report = decodedReport
        offlineSince = try container.decodeIfPresent(Date.self, forKey: .offlineSince)
        dailyReadings = try container.decodeIfPresent([UsageDayReading].self, forKey: .dailyReadings)
        historyReadAt = try container.decodeIfPresent(Date.self, forKey: .historyReadAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceID, forKey: .sourceID)
        try container.encode(sourceName, forKey: .sourceName)
        try container.encode(day, forKey: .day)
        try container.encode(receivedAt, forKey: .receivedAt)
        try container.encodeIfPresent(requestedAt, forKey: .requestedAt)
        if isQuotaOverlay {
            try container.encode(true, forKey: .isQuotaOverlay)
        }
        try container.encodeIfPresent(quotaDetailsRequestedAt, forKey: .quotaDetailsRequestedAt)
        try container.encode(report, forKey: .report)
        try container.encodeIfPresent(offlineSince, forKey: .offlineSince)
        try container.encodeIfPresent(dailyReadings, forKey: .dailyReadings)
        try container.encodeIfPresent(historyReadAt, forKey: .historyReadAt)
        try container.encodeIfPresent(report.codexReplicaState, forKey: .codexReplicaState)
        if report.quotaDetailsFromCache {
            try container.encode(true, forKey: .quotaDetailsFromCache)
        }
    }
}

enum UsageDay {
    static var displayLocale: Locale { MobileStrings.locale }

    static func key(at date: Date) -> String {
        dayFormatter().string(from: date)
    }

    static func display(_ key: String) -> String {
        guard let date = date(key) else { return key }
        return date.formatted(.dateTime.month(.wide).day().locale(displayLocale))
    }

    static func date(_ key: String) -> Date? { dayFormatter().date(from: key) }

    static func timestamp(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}

enum ProviderNames {
    private struct Catalog: Decodable {
        struct Item: Decodable {
            let id: String
            let displayName: String
        }

        let providers: [Item]
    }

    private static let labels: [String: String] = {
        guard let url = Bundle.main.url(forResource: "account-providers", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { return [:] }
        return catalog.providers.reduce(into: [:]) { $0[$1.id] = $1.displayName }
    }()

    static func label(_ id: String) -> String {
        id == "antigravity" || id == "antigravity-cli" ? "Antigravity" : shortLabel(id)
    }

    static func shortLabel(_ id: String) -> String {
        if id == "hermes" { return "Hermes Agent" }
        return labels[id] ?? id
    }
}

enum UsageText {
    static func tokens(_ value: Int64, unknown: Int64 = 0, singleDay: Bool = false) -> String {
        guard value != 0 || unknown == 0 else { return "—" }
        return singleDay ? UsageFormatter.compactTokens(value) : UsageFormatter.compactTokensAggregated(value)
    }

    static func dollars(_ micros: Int64, unknown: Int64, fractionDigits: ClosedRange<Int> = 2...2) -> String {
        if micros == 0 && unknown > 0 { return "—" }
        if (1..<10_000).contains(micros) { return "<$0.01" }
        let amount = (Double(micros) / 1_000_000).formatted(
            .number.precision(.fractionLength(fractionDigits)).locale(MobileStrings.locale)
        )
        return "$\(amount)"
    }

    static func estimate(_ micros: Int64, unknown: Int64 = 0, fractionDigits: ClosedRange<Int> = 2...2) -> String {
        let amount = dollars(micros, unknown: unknown, fractionDigits: fractionDigits)
        return amount == "—" || amount.hasPrefix("<") ? amount : "≈ " + amount
    }

    static func cacheHitRate(_ agents: [UsageReport.Model]) -> Double? {
        let input = agents.reduce(0.0) { $0 + Double($1.input) + Double($1.cacheRead) + Double($1.cacheWrite) }
        guard input > 0 else { return nil }
        return agents.reduce(0.0) { $0 + Double($1.cacheRead) } / input
    }

    static func cacheHit(_ agents: [UsageReport.Model]) -> String? {
        cacheHitRate(agents)?.formatted(.percent.precision(.fractionLength(1)).locale(MobileStrings.locale))
    }

    static func unpriced(_ count: Int64) -> String {
        tr("† \(String(describing: count)) 条未知价格")
    }

    static func quota(_ window: UsageReport.Quota.Window) -> String {
        if let percent = window.remainingPercent {
            return (percent / 100).formatted(.percent.precision(.fractionLength(0...1)))
        }
        guard let remaining = window.remainingAmount else { return "" }
        let credit = UsageFormatter.isCreditUnit(window.unit) ? UsageFormatter.creditAmount(remaining) : nil
        return [credit ?? remaining, window.unit].compactMap { $0 }.joined(separator: " ")
    }
}
