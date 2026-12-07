import SwiftUI

struct UsageCalendar: View {
    let model: MobileModel
    let layout: MobileLayout
    let snapshot: UsageSnapshot
    let history: [UsageDayReading]
    @Binding var day: String?
    let issue: String?
    let retry: () -> Void
    let showMonthly: () -> Void

    @Environment(\.dynamicTypeSize) private var type
    @State private var detail: CalendarSelection?

    var body: some View {
        if let month = UsageMonth(through: snapshot.day) {
            let today = UsageDay.key(at: .now)
            let readings = DailyUsage.readings(for: snapshot, history: history)
            let selected = day.flatMap { month.days.contains($0) && $0 <= today ? $0 : nil } ?? snapshot.day
            VStack(alignment: .leading, spacing: 8) {
                MeterSection(title: "用量日历") {
                    Button("月报", systemImage: "chevron.right", action: showMonthly)
                        .labelStyle(MeterTrailingIcon())
                        .modifier(MeterAction(.link))
                }
                VStack(alignment: .leading, spacing: 10) {
                    MeterMeta(month.title)
                    monthSummary(month.days.filter { $0 <= snapshot.day }, readings: readings)
                    MeterDivider()
                    if type.isAccessibilitySize {
                        Picker("选择日期", selection: Binding(
                            get: { selected }, set: { open($0) }
                        )) {
                            ForEach(month.days.filter { $0 <= today }, id: \.self) { key in
                                Text(UsageDay.display(key)).tag(key)
                            }
                        }
                        .pickerStyle(.menu)
                        Button("查看当天详情") { open(selected) }.modifier(MeterAction(.link))
                    } else {
                        grid(month, today: today, selected: selected, readings: readings)
                        MeterMeta("短横线为零用量，虚线为未读，问号为未知。")
                    }
                    if let issue {
                        MeterMeta(issue, icon: "exclamationmark.circle")
                        Button("重试读取日历", action: retry).modifier(MeterAction(.secondary))
                    }
                }
                .modifier(MeterCard())
            }
            .accessibilityIdentifier("overview-calendar")
            .sheet(item: layout.sidebar ? .constant(nil) : $detail) { selection in
                details(selection.day)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .modifier(MeterSheetSurface())
            }
            .popover(item: layout.sidebar ? $detail : .constant(nil), arrowEdge: .bottom) { selection in
                details(selection.day)
                    .frame(idealWidth: 390, minHeight: 290, maxHeight: 550)
                    .presentationBackground(MeterColors.canvas)
            }
        }
    }

    @ViewBuilder
    private func monthSummary(_ days: [String], readings: [String: UsageTotals]) -> some View {
        let summary = DailyUsage.totals(for: days, readings: readings)
        let monthly = UsageReportPeriod.monthly.ranges(through: snapshot.day).flatMap {
            model.deviceReading(source: snapshot.sourceID, device: "", range: $0.current)
        }?.report
        if let values = monthly.map(UsageTotals.init) ?? summary.value {
            UsageMetrics(values, tokenLabel: "本月 Token", costLabel: "本月估算费用",
                         stacked: layout.stackMetrics, singleDay: days.count == 1)
                .accessibilityIdentifier("month-usage-totals")
        } else if summary.readDays > 0 {
            MeterMeta("本月汇总超出显示范围")
        }
        if monthly == nil && summary.readDays < days.count { MeterMeta("已读取 \(summary.readDays) / \(days.count) 天") }
    }

    private func grid(_ month: UsageMonth, today: String, selected: String, readings: [String: UsageTotals]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 3), count: 7), spacing: 2) {
            ForEach(UsageMonth.weekdays, id: \.self) { label in
                Text(label).font(.caption2).foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
            ForEach(0..<month.leadingDays, id: \.self) { _ in Color.clear.frame(height: 34) }
            ForEach(month.days, id: \.self) { key in
                let totals = readings[key]
                let state = HeatmapReading(day: key, today: today, totals: totals)
                let cell = HeatmapDay(label: String(key.suffix(2).drop(while: { $0 == "0" })), reading: state,
                                      selected: key == selected, today: key == today)
                if key <= today {
                    Button {
                        open(key)
                    } label: {
                        cell.frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(UsageDay.display(key) + (key == today ? "，今天" : ""))
                    .accessibilityValue(totals.map { UsageMetric.tokens.display($0, singleDay: true) + "，" + UsageMetric.cost.display($0) } ?? "未读取")
                    .accessibilityAddTraits(key == selected ? .isSelected : [])
                } else {
                    cell
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("用量日历，周一开列")
    }

    private func open(_ chosen: String) {
        day = chosen
        detail = CalendarSelection(day: chosen)
    }

    private func details(_ day: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                UsageReadingContent(model: model, snapshot: snapshot, range: UsageRange(from: day, to: day)) { report, _, stale in
                    UsageMetrics(UsageTotals(report), singleDay: true)
                    if stale { MeterMeta("缓存读数", icon: "clock") }
                    if !report.agents.isEmpty {
                        MeterSection("模型用量")
                        UsageRanking(entries: report.agents.map(RankEntry.init), metric: .tokens, singleDay: true)
                    }
                    if report.devices.count > 1 {
                        MeterSection("设备用量")
                        UsageRanking(entries: report.devices.map(RankEntry.init), metric: .tokens, singleDay: true)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 20)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                Text(UsageDay.display(day))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("calendar-date-heading")
                Spacer(minLength: 5)
                if let date = UsageDay.date(day) {
                    MeterMeta(date.formatted(.dateTime.weekday(.wide).locale(UsageDay.displayLocale)))
                }
            }
        }
        .foregroundStyle(MeterColors.text)
    }

    private struct CalendarSelection: Identifiable {
        let day: String
        var id: String { day }
    }
}
