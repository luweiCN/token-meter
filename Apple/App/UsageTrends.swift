import Charts
import SwiftUI

enum UsageMetric: CaseIterable, Hashable {
    case tokens, cost

    var label: String { self == .tokens ? "Token" : tr("估算费用") }
    var ink: Color { self == .tokens ? MeterColors.token : MeterColors.cost }
    var fill: Color { self == .tokens ? MeterColors.tokenBar : MeterColors.costBar }

    func value(_ totals: UsageTotals) -> Int64? {
        let number = self == .tokens ? totals.tokens : totals.costMicros
        let unknown = self == .tokens ? totals.unknownTokens : totals.unknownCost
        return number == 0 && unknown > 0 ? nil : number
    }

    func display(_ totals: UsageTotals, singleDay: Bool = false, includesUnit: Bool = true) -> String {
        switch self {
        case .tokens:
            let compact = UsageText.tokens(totals.tokens, unknown: totals.unknownTokens, singleDay: singleDay)
            return includesUnit ? (compact == "—" ? tr("Token 未知") : compact + " Token") : compact
        case .cost:
            return UsageText.estimate(totals.costMicros, unknown: totals.unknownCost)
        }
    }
}

struct UsageTrends: View {
    let snapshot: UsageSnapshot
    let history: [UsageDayReading]
    @Binding var day: String?
    @Binding var metric: UsageMetric
    var compact = false
    var showWeekly: (() -> Void)?
    var wide = false

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dates: [String] { InsightDates(day: snapshot.day)?.days.map(\.from) ?? [snapshot.day] }
    private var readings: [String: UsageTotals] { DailyUsage.readings(for: snapshot, history: history) }
    private var selectedDay: String {
        if let day, dates.contains(day) { day } else { snapshot.day }
    }
    private var amount: String { readings[selectedDay].map { metric.display($0, singleDay: true) } ?? tr("未读取") }

    var body: some View {
        let summary = DailyUsage.totals(for: dates, readings: readings)
        VStack(alignment: .leading, spacing: 7) {
            if compact {
                HStack(spacing: 8) {
                    Text(tr("近 7 天脉搏")).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MeterColors.title).accessibilityAddTraits(.isHeader)
                    if let totals = summary.value {
                        HStack(spacing: 4) {
                            Text(UsageText.tokens(totals.tokens, unknown: totals.unknownTokens))
                                .foregroundStyle(MeterColors.token)
                            Text("·").foregroundStyle(MeterColors.muted)
                            Text(UsageText.estimate(totals.costMicros, unknown: totals.unknownCost))
                                .foregroundStyle(MeterColors.cost)
                        }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        if wide && summary.readDays > 0 && totals.unknownTokens == 0 {
                            Text(mobileText("日均 ", "Avg ") + UsageText.tokens(totals.tokens / Int64(summary.readDays)))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(MeterColors.token).lineLimit(1)
                        }
                        if totals.unknownCost > 0 {
                            MeterBadge(title: UsageText.unpriced(totals.unknownCost), tone: .warning, size: 9, radius: 5)
                        }
                    }
                    Spacer(minLength: 0)
                    if let showWeekly {
                        Button(tr("周报"), systemImage: "chevron.right", action: showWeekly)
                            .labelStyle(MeterTrailingIcon())
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MeterColors.token).buttonStyle(.plain)
                    }
                }
            } else {
                HStack {
                    Text(tr("近 7 天趋势")).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MeterColors.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    selector
                }
            }
            if summary.readDays < dates.count {
                MeterMeta(tr("已读取 \(String(describing: summary.readDays)) / \(String(describing: dates.count)) 天"))
            }
            chart
            if day != nil { caption }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .modifier(MeterCard(padding: 0, radius: 14))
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
        MeterChoice(title: tr("趋势口径"), choices: UsageMetric.allCases, selection: $metric, label: { $0 == .tokens ? "Token" : mobileText("花费", "Cost") }, compact: true, styled: true)
    }

    private var chart: some View {
        let dayReadings = readings
        let divisor = metric == .cost ? 1_000_000.0 : 1.0
        let selection = Binding<String?>(get: { selectedDay }, set: { if let value = $0 { day = value } })
        return Chart(dates, id: \.self) { key in
            let totals = dayReadings[key]
            let value = totals.flatMap(metric.value)
            BarMark(x: .value(tr("日期"), key), y: .value(metric.label, Double(value ?? 0) / divisor), width: .ratio(0.62))
                .cornerRadius(4)
                .foregroundStyle(key == (compact ? snapshot.day : selectedDay) ? metric.ink : metric.fill)
                .accessibilityLabel(UsageDay.display(key))
                .accessibilityValue(totals.map { metric.display($0, singleDay: true) } ?? tr("未读取"))
        }
        .chartXSelection(value: selection)
        .chartPlotStyle { $0.modifier(MeterChartReveal()) }
        .chartXAxis {
            AxisMarks(values: dates) { value in
                AxisValueLabel {
                    if let key = value.as(String.self) {
                        let today = key == UsageDay.key(at: .now)
                        Text(today ? mobileText("今日", "Today") : String(key.suffix(2)))
                            .font(.system(size: 9, weight: today ? .bold : .medium))
                            .foregroundStyle(today ? MeterColors.token : MeterColors.muted)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .frame(height: type.isAccessibilitySize ? 148 : wide ? 120 : 64)
        .animation(reduceMotion ? nil : .smooth(duration: 0.58), value: metric)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selectedDay)
        .accessibilityLabel(tr("近七日\(String(describing: metric.label))趋势"))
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
