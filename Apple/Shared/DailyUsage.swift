import Foundation

struct UsageTotals: Codable, Equatable, Sendable {
    static let zero = Self(tokens: 0, costMicros: 0, unknownTokens: 0, unknownCost: 0)
    let tokens: Int64
    let costMicros: Int64
    let unknownTokens: Int64
    let unknownCost: Int64

    init(_ report: UsageReport) {
        self.init(tokens: report.tokens, costMicros: report.costMicros,
                  unknownTokens: report.unknownTokens, unknownCost: report.unknownCost)
    }

    init(tokens: Int64, costMicros: Int64, unknownTokens: Int64, unknownCost: Int64) {
        self.tokens = tokens
        self.costMicros = costMicros
        self.unknownTokens = unknownTokens
        self.unknownCost = unknownCost
    }

    func adding(_ other: Self) -> Self {
        Self(tokens: tokens + other.tokens, costMicros: costMicros + other.costMicros,
             unknownTokens: unknownTokens + other.unknownTokens, unknownCost: unknownCost + other.unknownCost)
    }

}

struct UsageDayReading: Codable, Identifiable, Sendable {
    let day: String
    let totals: UsageTotals

    var id: String { day }
}

struct UsageMonth {
    static var weekdays: [String] {
        MobileLanguage.current.isChinese ? ["一", "二", "三", "四", "五", "六", "日"] : ["M", "T", "W", "T", "F", "S", "S"]
    }

    let title: String
    let days: [String]
    let leadingDays: Int

    init?(through day: String) {
        guard let end = UsageDay.date(day) else { return nil }
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        guard let month = calendar.dateInterval(of: .month, for: end),
              let range = calendar.range(of: .day, in: .month, for: end) else { return nil }
        let dates = (0..<range.count).compactMap {
            calendar.date(byAdding: .day, value: $0, to: month.start)
        }
        guard dates.count == range.count else { return nil }
        days = dates.map(UsageDay.key)
        leadingDays = (calendar.component(.weekday, from: month.start) + 5) % 7
        title = end.formatted(.dateTime.year().month(.wide).locale(UsageDay.displayLocale))
    }
}

struct UsageYear {
    let days: [String]
    let leadingDays: Int

    init?(through day: String) {
        guard let end = UsageDay.date(day) else { return nil }
        let calendar = Calendar(identifier: .iso8601)
        let dates = (-364...0).compactMap { calendar.date(byAdding: .day, value: $0, to: end) }
        guard let start = dates.first, dates.count == 365 else { return nil }
        days = dates.map(UsageDay.key)
        leadingDays = (calendar.component(.weekday, from: start) + 5) % 7
    }
}

enum HeatmapReading {
    case future, unread, unknown, zero, known(Int64)

    init(day: String, today: String, totals: UsageTotals?) {
        if day > today {
            self = .future
        } else if let totals {
            if totals.tokens > 0 {
                self = .known(totals.tokens)
            } else {
                self = totals.unknownTokens > 0 ? .unknown : .zero
            }
        } else {
            self = .unread
        }
    }
}

enum DailyUsage {
    static func totals(for days: [String], readings: [String: UsageTotals]) -> (value: UsageTotals?, readDays: Int) {
        let rows = days.compactMap { readings[$0] }
        func sum(_ key: KeyPath<UsageTotals, Int64>) -> Int64? {
            var value: Int64 = 0
            for row in rows {
                let (next, overflow) = value.addingReportingOverflow(row[keyPath: key])
                guard !overflow else { return nil }
                value = next
            }
            return value
        }
        guard !rows.isEmpty, let tokens = sum(\.tokens), let cost = sum(\.costMicros),
              let unknownTokens = sum(\.unknownTokens), let unknownCost = sum(\.unknownCost) else {
            return (nil, rows.count)
        }
        return (UsageTotals(tokens: tokens, costMicros: cost, unknownTokens: unknownTokens, unknownCost: unknownCost), rows.count)
    }

    static func readings(for snapshot: UsageSnapshot, history: [UsageDayReading]) -> [String: UsageTotals] {
        var readings = history.reduce(into: [String: UsageTotals]()) { $0[$1.day] = $1.totals }
        readings[snapshot.day] = UsageTotals(snapshot.report)
        return readings
    }

    static func highestDays(in snapshot: UsageSnapshot) -> [UsageDayReading] {
        guard let end = UsageDay.date(snapshot.day),
              let start = Calendar.current.date(byAdding: .day, value: -6, to: end) else { return [] }
        let first = UsageDay.key(at: start)
        let history = (snapshot.dailyReadings ?? []).filter { $0.day >= first && $0.day <= snapshot.day }
        return readings(for: snapshot, history: history)
            .filter { $0.value.tokens > 0 || $0.value.unknownTokens == 0 }
            .map { UsageDayReading(day: $0.key, totals: $0.value) }
            .sorted { lhs, rhs in
                if lhs.totals.tokens != rhs.totals.tokens { return lhs.totals.tokens > rhs.totals.tokens }
                return lhs.day > rhs.day
            }
    }
}
