import Charts
import SwiftUI

enum UsageMetric: CaseIterable, Hashable {
    case tokens, cost

    var label: String { self == .tokens ? "Token" : "估算费用" }
    var ink: Color { self == .tokens ? MeterColors.token : MeterColors.cost }
    var fill: Color { self == .tokens ? MeterColors.tokenBar : MeterColors.costBar }

    func value(_ totals: UsageTotals) -> Int64? {
        let number = self == .tokens ? totals.tokens : totals.costMicros
        let unknown = self == .tokens ? totals.unknownTokens : totals.unknownCost
        return number == 0 && unknown > 0 ? nil : number
    }

    func display(_ totals: UsageTotals, singleDay: Bool = false) -> String {
        switch self {
        case .tokens:
            let compact = UsageText.tokens(totals.tokens, unknown: totals.unknownTokens, singleDay: singleDay)
            return compact == "—" ? "Token 未知" : compact + " Token"
        case .cost:
            return UsageText.dollars(totals.costMicros, unknown: totals.unknownCost)
        }
    }
}

struct UsageTrends: View {
    let snapshot: UsageSnapshot
    let history: [UsageDayReading]
    @Binding var day: String?
    @Binding var metric: UsageMetric

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dates: [String] { InsightDates(day: snapshot.day)?.days.map(\.from) ?? [snapshot.day] }
    private var readings: [String: UsageTotals] { DailyUsage.readings(for: snapshot, history: history) }
    private var selectedDay: String {
        if let day, dates.contains(day) { day } else { snapshot.day }
    }
    private var amount: String { readings[selectedDay].map { metric.display($0, singleDay: true) } ?? "未读取" }

    var body: some View {
        let summary = DailyUsage.totals(for: dates, readings: readings)
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    MeterMeta("近 7 天合计")
                    Spacer(minLength: 0)
                    selector.frame(maxWidth: 155)
                }
                VStack(alignment: .leading, spacing: 4) {
                    MeterMeta("近 7 天合计")
                    selector
                }
            }
            if let totals = summary.value {
                UsageMetrics(totals)
                    .accessibilityIdentifier("recent-usage-totals")
            } else {
                MeterMeta(summary.readDays == 0 ? "暂无读数" : "汇总超出显示范围")
            }
            if summary.readDays < dates.count {
                MeterMeta("已读取 \(summary.readDays) / \(dates.count) 天")
            }
            MeterDivider()
            chart
            if day != nil { caption }
        }
        .modifier(MeterCard())
        .accessibilityIdentifier("overview-trend")
    }

    private var caption: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            MeterMeta(UsageDay.display(selectedDay))
            Spacer(minLength: 4)
            Text(amount).foregroundStyle(metric.ink)
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .modifier(MeterNumberMotion(value: amount))
        }
        .accessibilityElement(children: .combine)
    }

    private var selector: some View {
        MeterChoice(title: "趋势口径", choices: UsageMetric.allCases, selection: $metric, label: \.label, compact: true)
    }

    private var chart: some View {
        let dayReadings = readings
        let divisor = metric == .cost ? 1_000_000.0 : 1.0
        let selection = Binding<String?>(get: { selectedDay }, set: { if let value = $0 { day = value } })
        return Chart(dates, id: \.self) { key in
            let totals = dayReadings[key]
            let value = totals.flatMap(metric.value)
            BarMark(x: .value("日期", key), y: .value(metric.label, Double(value ?? 0) / divisor), width: .ratio(0.52))
                .cornerRadius(4)
                .foregroundStyle(key == selectedDay ? metric.ink : metric.fill)
                .accessibilityLabel(UsageDay.display(key))
                .accessibilityValue(totals.map { metric.display($0, singleDay: true) } ?? "未读取")
        }
        .chartXSelection(value: selection)
        .chartPlotStyle { $0.modifier(MeterChartReveal()) }
        .chartXAxis {
            AxisMarks(values: dates) { value in
                AxisValueLabel {
                    if let key = value.as(String.self) {
                        Text(UsageDay.date(key)?.formatted(.dateTime.day().locale(Locale(identifier: "en_US_POSIX"))) ?? "")
                            .foregroundStyle(MeterColors.muted)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(MeterColors.line)
                AxisValueLabel {
                    if let amount = value.as(Double.self), amount >= 0, amount < Double(Int64.max) {
                        Text(metric == .tokens ? UsageText.tokens(Int64(amount), singleDay: true) : amount.formatted(.number.precision(.fractionLength(0...1))))
                            .foregroundStyle(MeterColors.muted)
                    }
                }
            }
        }
        .frame(height: type.isAccessibilitySize ? 148 : 77)
        .animation(reduceMotion ? nil : .smooth(duration: 0.58), value: metric)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selectedDay)
        .accessibilityLabel("近七日\(metric.label)趋势")
        .accessibilityAdjustableAction { direction in
            guard let index = dates.firstIndex(of: selectedDay) else { return }
            switch direction {
            case .increment: if index < dates.count - 1 { day = dates[index + 1] }
            case .decrement: if index > 0 { day = dates[index - 1] }
            @unknown default: break
            }
        }
    }
}
