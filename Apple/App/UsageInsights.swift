import Foundation

extension UsageRange {
    var hasTime: Bool { from.contains("T") }

    var isSingleDay: Bool {
        if hasTime, let start = UsageDay.timestamp(from), let end = UsageDay.timestamp(to) {
            return Calendar.current.isDate(start, inSameDayAs: end)
        }
        return !from.isEmpty && from == to
    }

    var title: String {
        if from.isEmpty { return tr("全部时间") }
        if hasTime, let start = UsageDay.timestamp(from), let end = UsageDay.timestamp(to) {
            return "\(UsageTimeRange.display(start)) – \(UsageTimeRange.display(end))"
        }
        return isSingleDay ? UsageDay.display(from) : "\(UsageDay.display(from)) – \(UsageDay.display(to))"
    }
}

struct UsageTimeRange: Codable, Hashable, Sendable {
    var start: Date
    var end: Date

    var query: UsageRange {
        UsageRange(from: start.ISO8601Format(), to: end.ISO8601Format())
    }

    static func display(_ date: Date) -> String {
        date.formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)/\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                                                locale: UsageDay.displayLocale, timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }
}

enum DeviceUsagePeriod: Codable, Hashable, Sendable {
    case today, yesterday, week, month, year, all
    case custom(UsageTimeRange)

    static let presets: [Self] = [.today, .yesterday, .week, .month, .year, .all]

    static func saved(in data: Data) -> Self? { try? JSONDecoder().decode(Self.self, from: data) }
    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    var title: String {
        switch self {
        case .today: tr("今天")
        case .yesterday: tr("昨天")
        case .week: tr("近 7 天")
        case .month: tr("近 30 天")
        case .year: tr("近 1 年")
        case .all: tr("全部时间")
        case .custom: tr("自选范围")
        }
    }

    func range(through day: String) -> UsageRange? {
        guard let end = UsageDay.date(day) else { return nil }
        let offset: Int
        switch self {
        case .all: return UsageRange(from: "", to: day)
        case .custom(let span): return span.query
        case .today: offset = 0
        case .yesterday:
            guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: end) else { return nil }
            let date = UsageDay.key(at: previous)
            return UsageRange(from: date, to: date)
        case .week: offset = -6
        case .month: offset = -29
        case .year: offset = -364
        }
        guard let start = Calendar.current.date(byAdding: .day, value: offset, to: end) else { return nil }
        return UsageRange(from: UsageDay.key(at: start), to: day)
    }

    func customRange(through day: String, now: Date = .now) -> UsageTimeRange {
        if case .custom(let span) = self { return span }
        let calendar = Calendar.current
        let report = range(through: day)
        let lastDay = report.flatMap { UsageDay.date($0.to) } ?? calendar.startOfDay(for: now)
        let start = report.flatMap { UsageDay.date($0.from) } ?? lastDay
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: lastDay)?.addingTimeInterval(-1) ?? now
        let end = Date(timeIntervalSince1970: min(now, endOfDay).timeIntervalSince1970.rounded(.down))
        return UsageTimeRange(start: start, end: max(start, end))
    }
}

struct InsightDates {
    let days: [UsageRange]
    let week: UsageRange
    let previous: UsageRange

    init?(day: String) {
        guard let end = UsageDay.date(day) else { return nil }
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        func offset(_ days: Int) -> String {
            UsageDay.key(at: calendar.date(byAdding: .day, value: days, to: end) ?? end)
        }
        let weekday = (calendar.component(.weekday, from: end) + 5) % 7
        days = (-6...0).map {
            let day = offset($0)
            return UsageRange(from: day, to: day)
        }
        week = UsageRange(from: offset(-weekday), to: day)
        previous = UsageRange(from: offset(-weekday - 7), to: offset(-7))
    }
}

struct UsageInsights: Codable, Sendable {
    let sourceID: String
    let day: String
    let readAt: Date
    var days: [UsageDayReading]
    let week: UsageRange
    let weeklyReport: UsageReport
    let previousWeek: UsageRange
    let previousTotals: UsageTotals
    var recentModels: [UsageReport.Model]? = nil
}

enum UsageReportPeriod: Hashable, Sendable {
    case weekly, monthly

    var title: String { self == .weekly ? tr("周报") : tr("月报") }
    var currentTitle: String { self == .weekly ? tr("本周至今") : tr("本月至今") }
    var previousTitle: String { self == .weekly ? tr("上周同期") : tr("上月同期") }

    func ranges(through day: String) -> (current: UsageRange, previous: UsageRange)? {
        if self == .weekly {
            return InsightDates(day: day).map { ($0.week, $0.previous) }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let end = UsageDay.date(day), let month = calendar.dateInterval(of: .month, for: end),
              let priorStart = calendar.date(byAdding: .month, value: -1, to: month.start),
              let priorDays = calendar.range(of: .day, in: .month, for: priorStart),
              let priorEnd = calendar.date(byAdding: .day, value: min(calendar.component(.day, from: end), priorDays.count) - 1,
                                           to: priorStart) else { return nil }
        return (UsageRange(from: UsageDay.key(at: month.start), to: day),
                UsageRange(from: UsageDay.key(at: priorStart), to: UsageDay.key(at: priorEnd)))
    }
}

struct UsageComparison: Sendable {
    let period: UsageReportPeriod
    let current: UsageRange
    let report: UsageReport
    let previous: UsageRange
    let previousTotals: UsageTotals?
    var dailyReadings: [UsageDayReading] = []

    var currentTotals: UsageTotals { UsageTotals(report) }

    func change(cost: Bool) -> String? {
        guard let previousTotals else { return nil }
        let current = currentTotals
        guard cost ? current.unknownCost == 0 && previousTotals.unknownCost == 0
                   : current.unknownTokens == 0 && previousTotals.unknownTokens == 0 else { return nil }
        let value = cost ? current.costMicros : current.tokens
        let base = cost ? previousTotals.costMicros : previousTotals.tokens
        guard base != 0, value != base else { return nil }
        return (Double(value) / Double(base) - 1).formatted(
            .percent.precision(.fractionLength(0...1)).sign(strategy: .always())
        )
    }
}
