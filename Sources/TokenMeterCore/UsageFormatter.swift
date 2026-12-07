import Foundation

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
