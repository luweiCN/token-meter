import Foundation

enum MeterDate {
    private static var style: Date.FormatStyle {
        Date.FormatStyle(locale: UsageDay.displayLocale)
    }

    static func clock(_ date: Date) -> String {
        date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    static func stamp(_ date: Date, relativeTo now: Date, includeDay: Bool = false) -> String {
        guard includeDay || !Calendar.current.isDate(date, inSameDayAs: now) else { return clock(date) }
        return date.formatted(style.month(.wide).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    static func absolute(_ date: Date) -> String {
        date.formatted(style.month(.wide).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    static func shortStamp(_ date: Date, relativeTo now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return clock(date) }
        return date.formatted(style.month(.defaultDigits).day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    static func shortDay(_ date: Date) -> String {
        date.formatted(style.month(.defaultDigits).day())
    }

    static func remaining(until target: Date, from now: Date, compact: Bool = false, unitSymbols: Bool = false) -> String {
        let minutes = max(0, Int(target.timeIntervalSince(now) / 60))
        let days = minutes / 1440
        let hours = minutes / 60 % 24
        let rest = minutes % 60
        if unitSymbols || !MobileLanguage.current.isChinese {
            if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
            if hours > 0 { return rest > 0 ? "\(hours)h \(rest)m" : "\(hours)h" }
            return rest > 0 ? "\(rest)m" : "<1m"
        }
        if compact {
            if days > 0 { return hours > 0 ? "\(days)天\(hours)小时" : "\(days)天" }
            if hours > 0 { return rest > 0 ? "\(hours)小时\(rest)分" : "\(hours)小时" }
            return rest > 0 ? "\(rest)分钟" : "不到1分钟"
        }
        if days > 0 { return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天" }
        if hours > 0 { return rest > 0 ? "\(hours) 小时 \(rest) 分" : "\(hours) 小时" }
        return rest > 0 ? "\(rest) 分钟" : "不到 1 分钟"
    }
}
