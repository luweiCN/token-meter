import SwiftUI

struct UsageCalendar: View {
    private struct MonthRequest: Equatable {
        let range: UsageRange
        let receivedAt: Date
    }

    let model: MobileModel
    let layout: MobileLayout
    let snapshot: UsageSnapshot
    let history: [UsageDayReading]
    @Binding var day: String?
    let issue: String?
    let retry: () -> Void
    let showMonthly: () -> Void
    var showWeekly: (() -> Void)?
    @State private var monthOffset = 0

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @State private var detail: CalendarSelection?

    var body: some View {
        if let reference = UsageDay.date(snapshot.day),
           let anchor = Calendar.current.date(byAdding: .month, value: monthOffset, to: reference),
           let month = UsageMonth(through: UsageDay.key(at: anchor)) {
            let today = UsageDay.key(at: .now)
            let readings = DailyUsage.readings(for: snapshot, history: history)
            let selected = day.flatMap { month.days.contains($0) && $0 <= today ? $0 : nil } ?? min(month.days.last ?? snapshot.day, snapshot.day)
            VStack(alignment: .leading, spacing: 12) {
                if showWeekly != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(month.title).font(.system(size: 15, weight: .bold))
                                .foregroundStyle(MeterColors.title).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 4)
                            if showWeekly != nil {
                                monthButton(-1, symbol: "chevron.left", label: tr("上个月")).disabled(monthOffset <= -11)
                                monthButton(1, symbol: "chevron.right", label: tr("下个月")).disabled(monthOffset >= 0)
                            }
                        }
                        let days = month.days.filter { $0 <= snapshot.day }
                        let request = MonthRequest(range: monthRange(days), receivedAt: snapshot.receivedAt)
                        monthSummary(days, readings: readings)
                            .task(id: request) {
                                guard snapshot.offlineSince == nil, !days.isEmpty else { return }
                                _ = try? await model.refreshDeviceReading(snapshot: snapshot, device: "", range: request.range)
                            }
                        let reportLayout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                        reportLayout {
                            if let showWeekly {
                                reportShortcut(.weekly, subtitle: UsageReportPeriod.weekly.currentTitle,
                                               symbol: "chart.line.uptrend.xyaxis", action: showWeekly)
                            }
                            reportShortcut(.monthly, subtitle: anchor.formatted(.dateTime.month(.abbreviated).locale(MobileStrings.locale)),
                                           symbol: "calendar", action: showMonthly)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .modifier(MeterCard(padding: 0))
                }
                VStack(alignment: .leading, spacing: 8) {
                    if showWeekly == nil {
                        overviewHeader(month, totals: DailyUsage.totals(for: month.days.filter { $0 <= snapshot.day }, readings: readings).value)
                    }
                    if type.isAccessibilitySize {
                        Picker(tr("选择日期"), selection: Binding(
                            get: { selected }, set: { open($0) }
                        )) {
                            ForEach(month.days.filter { $0 <= today }, id: \.self) { key in
                                Text(UsageDay.display(key)).tag(key)
                            }
                        }
                        .pickerStyle(.menu)
                        Button(tr("查看当天详情")) { open(selected) }.modifier(MeterAction(.link))
                    } else {
                        grid(month, today: today, selected: selected, readings: readings)
                        HStack(spacing: 3) {
                            Text(mobileText("点按日期查看明细", "Tap a day for details"))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            Text("0")
                            ForEach(MeterPalette.activityBands, id: \.minimumTokens) { band in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(MeterColors.activity(band.minimumTokens, dark: scheme == .dark).fill)
                                    .frame(width: 8, height: 8).accessibilityHidden(true)
                            }
                            if let highest = MeterPalette.activityBands.last?.minimumTokens {
                                Text(UsageText.tokens(highest).replacingOccurrences(of: ".00", with: "") + "+")
                            }
                        }
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                        .accessibilityHint(tr("短横线为零用量，虚线为未读，问号为未知。"))
                    }
                    if let issue {
                        MeterMeta(issue, icon: "exclamationmark.circle")
                        Button(tr("重试读取日历"), action: retry).modifier(MeterAction(.secondary))
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 12)
                .modifier(MeterCard(padding: 0))
                if showWeekly != nil, let selection = readings[selected] {
                    Button { open(selected) } label: {
                        HStack(spacing: 8) {
                            Capsule().fill(MeterColors.activity(selection.tokens, dark: scheme == .dark).fill)
                                .frame(width: 4, height: 26).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                let date = UsageDay.date(selected)
                                let weekday = date?.formatted(.dateTime.weekday(.wide).locale(UsageDay.displayLocale))
                                Text([UsageDay.display(selected), weekday].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.title)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Text(UsageMetric.tokens.display(selection) + " · " + UsageMetric.cost.display(selection))
                                    .font(.system(size: 11)).foregroundStyle(MeterColors.muted)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                            Spacer(minLength: 2)
                            Label(mobileText("明细", "Details"), systemImage: "chevron.right")
                                .labelStyle(MeterTrailingIcon()).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(MeterColors.token)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .modifier(MeterCard(padding: 0, radius: 13))
                        .contentShape(.rect)
                    }.buttonStyle(MeterCardPressStyle())
                }
            }
            .accessibilityIdentifier("overview-calendar")
            .sheet(item: layout.sidebar ? .constant(nil) : $detail) { selection in
                details(selection.day, activity: readings[selection.day])
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(MeterColors.canvas)
            }
            .popover(item: layout.sidebar ? $detail : .constant(nil), arrowEdge: .bottom) { selection in
                details(selection.day, activity: readings[selection.day])
                    .frame(idealWidth: 390, minHeight: 290, maxHeight: 550)
                    .presentationBackground(MeterColors.canvas)
            }
        }
    }

    private func overviewHeader(_ month: UsageMonth, totals: UsageTotals?) -> some View {
        HStack(spacing: 7) {
            Text(month.title + mobileText("用量日历", " Activity")).font(.system(size: 12, weight: .bold))
                .foregroundStyle(MeterColors.title)
                .accessibilityAddTraits(.isHeader)
            if let totals {
                Text(UsageMetric.tokens.display(totals, includesUnit: false) + " · " + UsageMetric.cost.display(totals))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(MeterColors.token)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 3)
            Button(tr("月报"), systemImage: "chevron.right", action: showMonthly)
                .labelStyle(MeterTrailingIcon()).font(.system(size: 11, weight: .medium))
                .foregroundStyle(MeterColors.token).buttonStyle(.plain)
        }
    }

    private func reportShortcut(_ period: UsageReportPeriod, subtitle: String, symbol: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(MeterColors.token)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(period.title).font(.system(size: 12, weight: .semibold))
                        Text(subtitle).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    Text(period.title).font(.system(size: 12, weight: .semibold)).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold)).foregroundStyle(MeterColors.muted)
            }
            .foregroundStyle(MeterColors.title)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: type.isAccessibilitySize ? 44 : 32, alignment: .leading)
            .background(MeterColors.raised, in: shape)
            .overlay { shape.strokeBorder(MeterColors.line) }
            .contentShape(shape)
        }
        .buttonStyle(MeterCardPressStyle())
        .accessibilityLabel(period.title)
        .accessibilityValue(subtitle)
    }

    @ViewBuilder
    private func monthSummary(_ days: [String], readings: [String: UsageTotals]) -> some View {
        let summary = DailyUsage.totals(for: days, readings: readings)
        let monthly = model.deviceReading(source: snapshot.sourceID, device: "", range: monthRange(days))?.report
        if let values = monthly.map(UsageTotals.init) ?? summary.value {
            let arrangement = layout.stackMetrics ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 18))
            arrangement {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("本月 Token")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                    Text(UsageText.tokens(values.tokens, unknown: values.unknownTokens))
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundStyle(MeterColors.token).lineLimit(1).minimumScaleFactor(0.7)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(mobileText("估算花费", "Estimated Cost")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                        MeterAPIBadge()
                    }
                    Text(UsageText.estimate(values.costMicros, unknown: values.unknownCost))
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundStyle(MeterColors.cost).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .accessibilityIdentifier("month-usage-totals")
            if values.unknownCost > 0 {
                MeterBadge(title: UsageText.unpriced(values.unknownCost), tone: .warning, size: 10, radius: 5)
            }
        } else if summary.readDays > 0 {
            MeterMeta(tr("本月汇总超出显示范围"))
        }
        if let values = summary.value, summary.readDays > 0 {
            let daily = UsageText.tokens(values.tokens / Int64(summary.readDays))
            let active = days.filter { (readings[$0]?.tokens ?? 0) > 0 }.count
            let hit = monthly.flatMap { UsageText.cacheHit($0.agents) }
            Text(tr("日均 \(String(describing: daily))") + " · " + tr("活跃 \(String(describing: active)) 天") +
                 (hit.map { " · " + mobileText("缓存命中 " + $0, "Cache hit " + $0) } ?? ""))
                .font(.system(size: 11)).foregroundStyle(MeterColors.muted)
                .lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
        }
        if summary.readDays < days.count { MeterMeta(tr("已读取 \(String(describing: summary.readDays)) / \(String(describing: days.count)) 天")) }
    }

    private func monthRange(_ days: [String]) -> UsageRange {
        UsageRange(from: days.first ?? snapshot.day, to: days.last ?? snapshot.day)
    }

    private func grid(_ month: UsageMonth, today: String, selected: String, readings: [String: UsageTotals]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 5), count: 7), spacing: 4) {
            ForEach(UsageMonth.weekdays.indices, id: \.self) { index in
                Text(UsageMonth.weekdays[index]).font(.system(size: 10, weight: .medium)).foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
            ForEach(0..<month.leadingDays, id: \.self) { _ in Color.clear.frame(height: showWeekly == nil ? 35 : 30) }
            ForEach(month.days, id: \.self) { key in
                let totals = readings[key]
                let state = HeatmapReading(day: key, today: today, totals: totals)
                let cell = HeatmapDay(label: String(key.suffix(2).drop(while: { $0 == "0" })), reading: state,
                                      selected: key == selected, today: key == today, rowHeight: showWeekly == nil ? 35 : 30, calendarStyle: true)
                if key <= today {
                    Button {
                        open(key)
                    } label: {
                        cell.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(UsageDay.display(key) + (key == today ? tr("，今天") : ""))
                    .accessibilityValue(totals.map { UsageMetric.tokens.display($0, singleDay: true) + "，" + UsageMetric.cost.display($0) } ?? tr("未读取"))
                    .accessibilityAddTraits(key == selected ? .isSelected : [])
                } else {
                    cell
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("用量日历，周一开列"))
    }

    private func monthButton(_ offset: Int, symbol: String, label: String) -> some View {
        Button { monthOffset += offset } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MeterColors.secondary)
                .frame(width: 28, height: 28).background(MeterColors.raised, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MeterColors.line))
                .frame(minWidth: 28, minHeight: type.isAccessibilitySize ? 44 : 28).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func open(_ chosen: String) {
        day = chosen
        detail = CalendarSelection(day: chosen)
    }

    private func details(_ day: String, activity: UsageTotals?) -> some View {
        let band = activity.flatMap { totals in MeterPalette.activityBands.last { totals.tokens >= $0.minimumTokens } }
        let color = activity.map { MeterColors.activity($0.tokens, dark: scheme == .dark).fill } ?? MeterColors.muted
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                UsageReadingContent(model: model, snapshot: snapshot, range: UsageRange(from: day, to: day)) { report, _, stale in
                    VStack(alignment: .leading, spacing: 9) {
                        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 6))
                        layout {
                            dailyCell(mobileText("当日 Token", "Daily Tokens"), UsageMetric.tokens.display(UsageTotals(report), singleDay: report.tokens < 1_000_000_000, includesUnit: false), ink: MeterColors.token)
                            dailyCell(mobileText("估算花费", "Estimated Cost"), UsageMetric.cost.display(UsageTotals(report)), ink: MeterColors.cost)
                            dailyCell(mobileText("缓存命中", "Cache Hit"), UsageText.cacheHit(report.agents) ?? "—", ink: MeterColors.success)
                        }
                        HStack(spacing: 5) {
                            MeterAPIBadge()
                            if report.unknownCost > 0 { MeterBadge(title: UsageText.unpriced(report.unknownCost), tone: .warning) }
                            Spacer(minLength: 3)
                            let models = Set(report.agents.map { ModelUsageRollup.key($0.model) }).count
                            Text(mobileText("\(report.devices.count) 台设备 · \(models) 个模型",
                                            "\(report.devices.count) devices · \(models) models"))
                                .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }.modifier(MeterCard(padding: 13, radius: 14))
                    if stale { MeterMeta(tr("缓存读数"), icon: "clock") }
                    if !report.agents.isEmpty {
                        ReportRanking(entries: ModelUsageRollup.entries(report.agents), total: report.tokens, limit: nil,
                                      title: mobileText("当日模型用量", "Daily Model Usage"))
                    }
                    if report.devices.count > 1 {
                        let rows = report.devices.map { device in
                            let entry = RankEntry(device)
                            let cached = model.deviceReading(source: snapshot.sourceID, device: device.id, range: UsageRange(from: day, to: day))
                                .flatMap { UsageText.cacheHit($0.report.agents) }
                            return RankEntry(id: entry.id, name: entry.name, symbol: entry.symbol, totals: entry.totals, cacheHit: cached)
                        }
                        ReportRanking(entries: rows, total: report.tokens, limit: nil, title: mobileText("多设备拆分", "By Device"))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar(compact: true, reservesGrabber: !layout.sidebar, solid: true) {
                Capsule().fill(color).frame(width: 4, height: 16).accessibilityHidden(true)
                let weekday = UsageDay.date(day)?.formatted(.dateTime.weekday(.wide).locale(UsageDay.displayLocale))
                Text([UsageDay.display(day), weekday].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.72)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("calendar-date-heading")
                if let band, band.minimumTokens > 0 {
                    let label = UsageText.tokens(band.minimumTokens).replacingOccurrences(of: ".00", with: "") + "+"
                    Text(label + (band.minimumTokens == MeterPalette.activityBands.last?.minimumTokens ? mobileText(" 峰值", " Peak") : ""))
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(MeterColors.title)
                        .padding(.horizontal, 5).padding(.vertical, 3)
                        .background(color.opacity(0.22), in: .rect(cornerRadius: 5))
                }
                Spacer(minLength: 2)
            }
        }
        .foregroundStyle(MeterColors.text)
    }

    private func dailyCell(_ label: String, _ value: String, ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 9)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.7)
            MeterFigure(value: value, ink: ink, size: 14)
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading).modifier(MeterInset())
    }

    private struct CalendarSelection: Identifiable {
        let day: String
        var id: String { day }
    }
}
