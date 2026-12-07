import Foundation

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
            return label.isEmpty ? window.label : label
        }
        if let match = Self.periodExpression(in: label) {
            label.removeSubrange(match)
            label = label.trimmingCharacters(in: separators)
        }
        if label.isEmpty || ["额度", "窗口", "套餐"].contains(label) { return period }
        return label + " · " + period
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
        Self.period(in: window.label) ?? Self.period(in: window.id) ?? window.label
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
        if let label = quota.accountLabel, !devices.contains(label), UUID(uuidString: label) == nil,
           peers.filter({ $0.accountLabel == label }).count <= 1 {
            return label
        }
        return Self.quotaOrdinal(quota, among: peers)
    }

    static func quotaOrdinal(_ quota: Quota, among accounts: [Quota]) -> String? {
        let peers = accounts.filter { $0.provider == quota.provider }.sorted { $0.id < $1.id }
        guard peers.count > 1, let index = peers.firstIndex(where: { $0.id == quota.id }) else { return nil }
        return "账号 \(index + 1)"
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
            guard let prior = priorRows.first(where: { current.matches($0.id) || $0.matches(current.id) }) else { return current }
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
                    window.estimate = received.estimate ?? saved.estimate
                    window.estimateStatus = received.estimateStatus ?? saved.estimateStatus
                    window.recordedUsage = received.recordedUsage ?? saved.recordedUsage
                    window.basis = received.basis ?? saved.basis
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
