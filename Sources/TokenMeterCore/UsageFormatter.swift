import Foundation

public struct QuotaSegmentComparison: Codable, Equatable, Sendable {
    public let previousFullCostMicros: Int64
    public let deltaPercent: Double

    public var isValid: Bool { previousFullCostMicros > 0 && deltaPercent.isFinite }
    public var isDecrease: Bool { deltaPercent < 0 }

    public func formattedDelta(locale: Locale) -> String {
        (deltaPercent / 100).formatted(
            .percent.precision(.fractionLength(0...2)).sign(strategy: .always(includingZero: false)).locale(locale)
        )
    }
}

public struct QuotaEstimateBasis {
    public struct Sample: Equatable {
        let from: Double
        let to: Double
        let start: Date?
        let end: Date?
        let costMicros: Int64?
        let tokens: Int64?

        public init(from: Double, to: Double, fromAt: String?, toAt: String?, costMicros: Int64?, tokens: Int64?) {
            self.from = from
            self.to = to
            self.start = QuotaEstimateBasis.timestamp(fromAt)
            self.end = QuotaEstimateBasis.timestamp(toAt)
            self.costMicros = costMicros
            self.tokens = tokens
        }

        var span: Double { to - from }
    }

    private static let fullStep = 5.0
    private static let tolerance = 0.000001
    private let step: Double
    private let latestComplete: Sample?
    private let costSample: Sample?
    private let tokenSample: Sample?

    public init?(step: Double?, from: String?, through: String?, costMicros: Int64?, tokens: Int64?, samples: [Sample]) {
        guard let step, step > 0, step <= Self.fullStep + Self.tolerance,
              let start = Self.timestamp(from), let end = Self.timestamp(through), start <= end else { return nil }
        self.step = step

        let complete = samples.filter { abs($0.span - Self.fullStep) < Self.tolerance }
        latestComplete = complete.last
        let eligible: [Sample]
        if abs(step - Self.fullStep) < Self.tolerance {
            eligible = complete
        } else {
            guard samples.count == 1 else { return nil }
            eligible = samples.filter { abs($0.span - step) < Self.tolerance }
        }
        let candidates = eligible.filter { sample in
            guard let first = sample.start, let last = sample.end else { return false }
            return sample.from >= 0 && sample.to <= 100 + Self.tolerance &&
                start <= first && first <= last && last <= end
        }
        let cost = costMicros == nil ? nil : candidates.last { $0.costMicros != nil }
        let token = tokens == nil ? nil : candidates.last { $0.tokens != nil }
        let used = [cost, token].compactMap { $0 }
        // Confirm the amounts and the combined range reported by the source before naming any sample.
        guard cost?.costMicros == costMicros, token?.tokens == tokens,
              used.compactMap(\.start).min() == start, used.compactMap(\.end).max() == end else { return nil }
        costSample = cost
        tokenSample = token
    }

    public func labels(chinese: Bool, locale: Locale, money: (Int64) -> String, tokens: (Int64) -> String) -> [String] {
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0...2)).locale(locale)
        func formatPercent(_ value: Double) -> String { (value / 100).formatted(percent) }
        func range(_ sample: Sample) -> String { formatPercent(sample.from) + "–" + formatPercent(sample.to) }

        if let costSample, let amount = costSample.costMicros {
            if let tokenSample, tokenSample != costSample, let count = tokenSample.tokens {
                return [
                    (chinese ? "费用依据 " : "Cost basis ") + range(costSample) + " · " + money(amount),
                    (chinese ? "Token 依据 " : "Token basis ") + range(tokenSample) + " · " + tokens(count)
                ]
            }
            let label: String
            if step < Self.fullStep - Self.tolerance {
                label = (chinese ? "初估依据 " : "Initial estimate basis ") + formatPercent(step)
            } else if costSample == latestComplete {
                label = chinese ? "最近 5%" : "Latest 5%"
            } else {
                label = (chinese ? "费用依据 " : "Cost basis ") + range(costSample)
            }
            return [label + " · " + money(amount)]
        }
        if let tokenSample, let count = tokenSample.tokens {
            let label = step < Self.fullStep - Self.tolerance
                ? (chinese ? "Token 初估依据 " : "Initial token estimate basis ") + formatPercent(step)
                : (chinese ? "Token 依据 " : "Token basis ") + range(tokenSample)
            return [label + " · " + tokens(count)]
        }
        return []
    }

    private static func timestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle().parse(value))
            ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
    }
}

public enum QuotaEstimateIssue: String {
    case syncGap, scanFailed, dayBoundary, bucketBoundary, unassigned, missingPrice, missingUsage, multiStep, readingConflict

    private static let actionableFaults: [Self] = [.readingConflict, .syncGap, .scanFailed]
    private static let noEstimateReasons: [Self] = [.unassigned, .missingUsage]

    public static func isActionableFault(_ code: String) -> Bool {
        actionableFaults.contains { $0.rawValue == code }
    }

    public static func summaryCodes(from codes: [String], hasEstimate: Bool) -> [String] {
        let issues = Set(codes)
        let faults = actionableFaults.map(\.rawValue).filter(issues.contains)
        if hasEstimate { return faults }

        // Pricing is shown alongside amounts. Boundary and apportionment notes belong to the samples.
        let reason = faults.first ?? noEstimateReasons.map(\.rawValue).first(where: issues.contains)
            ?? codes.first { Self(rawValue: $0) == nil }
        return reason.map { [$0] } ?? []
    }

    public static func labels(for codes: [String], chinese: Bool) -> [String] {
        var seen = Set<String>()
        return codes.compactMap { code in
            let label = caption(for: Self(rawValue: code), chinese: chinese)
            return seen.insert(label).inserted ? label : nil
        }
    }

    public static func costMayBePartial(_ codes: [String], costExcluded: Bool) -> Bool {
        codes.contains(Self.missingPrice.rawValue) || (costExcluded && codes.contains {
            let issue = Self(rawValue: $0)
            return issue != .multiStep && issue != .dayBoundary
        })
    }

    private static func caption(for issue: Self?, chinese: Bool) -> String {
        let labels: (zh: String, en: String) = switch issue {
        case .syncGap: ("同步不全", "Sync incomplete")
        case .scanFailed: ("来源扫描失败", "Source scan failed")
        case .dayBoundary: ("旧记录日期边界不明", "Older record date boundary uncertain")
        case .bucketBoundary: ("边界五分钟用量归属待确认", "Five-minute boundary usage attribution uncertain")
        case .unassigned: ("账号归属不明", "Account attribution uncertain")
        case .missingPrice: ("缺少价格", "Missing price")
        case .missingUsage: ("缺少用量", "Missing usage")
        case .multiStep: ("一次读数跨多段", "One reading spans multiple segments")
        case .readingConflict: ("额度待核对", "Quota readings need review")
        case nil: ("待核对", "Needs review")
        }
        return chinese ? labels.zh : labels.en
    }
}

public enum UsageFormatter {
    /// 单日用量在百万以上用 M，低于百万按 K 或整数显示。
    public static func compactTokens(_ value: Int64) -> String {
        guard value >= 1_000_000 else { return compactTokensAggregated(value) }
        return (Double(value) / 1_000_000).formatted(
            .number.grouping(.never).precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX"))
        ) + "M"
    }

    /// 多天聚合口径（总计/本月/本周卡片，与主界面 formatTokens 非单日分支一致）：
    /// ≥10 亿用 B（两位小数），百万级保留两位小数——总 token 上百亿时不再挂一大串 M。
    public static func compactTokensAggregated(_ value: Int64) -> String {
        let v = Double(value)
        if v >= 1_000_000_000_000 { return String(format: "%.2fT", v / 1_000_000_000_000) }
        if v >= 1_000_000_000 { return String(format: "%.2fB", v / 1_000_000_000) }
        if v >= 1_000_000 { return String(format: "%.2fM", v / 1_000_000) }
        if v >= 1_000 { return String(format: "%.2fK", v / 1_000) }
        return String(value)
    }

    public static func isCreditUnit(_ unit: String?) -> Bool {
        ["credit", "credits", "point", "points", "积分"].contains(unit?.lowercased() ?? "")
    }

    public static func creditAmount(_ raw: String) -> String? {
        Decimal(string: raw.replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX"))
            .map(creditAmount)
    }

    public static func creditAmount(_ value: Decimal) -> String {
        if value != 0 && value.magnitude < Decimal(1) / 100 {
            return value < 0 ? ">-0.01" : "<0.01"
        }
        return value.formatted(.number.precision(.fractionLength(0...2))
            .rounded(rule: .toNearestOrAwayFromZero).locale(Locale(identifier: "en_US")))
    }

    public static func numberText(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }

        return String(format: "%.1f", value)
    }
}
