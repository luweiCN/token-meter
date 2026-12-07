import SwiftUI

struct Dashboard: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var trendDay: String?
    @Binding var trendMetric: UsageMetric
    @Binding var calendarDay: String?
    let scroll: OverviewScroll?
    let addDevice: () -> Void
    let showQuotas: () -> Void
    let showDevices: () -> Void
    let showModels: () -> Void
    let showWeekly: () -> Void
    let showMonthly: () -> Void
    let hiddenSections: [MobileTab]
    let showSection: (MobileTab) -> Void
    let openDevice: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            MeterScroll(layout: layout) {
                SourceNotice(model: model)
                if let snapshot = model.snapshot {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        today(snapshot, now: context.date)
                    }
                    .id(OverviewSection.today)
                    if layout.columns {
                        HStack(alignment: .top, spacing: 16) {
                            VStack(spacing: 16) { trends(snapshot); calendar(snapshot) }
                                .frame(maxWidth: .infinity)
                            VStack(spacing: 16) { quotas(snapshot); rankings(snapshot) }
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        quotas(snapshot)
                        trends(snapshot)
                        calendar(snapshot)
                        rankings(snapshot)
                    }
                } else if model.awaitsFirstReading {
                    MeterSkeleton(shape: .summary)
                    MeterSkeleton(shape: .rows(3))
                    MeterSkeleton(shape: .chart(100))
                } else if model.isLoaded && model.sources.isEmpty && model.issue == nil {
                    ConnectPrompt(title: "连接后查看今日用量", add: addDevice)
                }
                if model.snapshot == nil && !model.awaitsFirstReading && !hiddenSections.isEmpty {
                    Menu {
                        ForEach(hiddenSections) { entry in
                            Button(entry.pageTitle, systemImage: entry.symbol) { showSection(entry) }
                        }
                    } label: {
                        Label("其他页面", systemImage: "ellipsis.circle")
                    }
                    .modifier(MeterAction(.link))
                }
            }
            .refreshable { await model.refresh() }
            .onChange(of: scroll, initial: true) { _, request in
                if let request { proxy.scrollTo(request.section, anchor: .top) }
            }
            .onChange(of: model.snapshot?.sourceID) { _, _ in
                if let scroll, scroll.section != .today {
                    Task { @MainActor in proxy.scrollTo(scroll.section, anchor: .top) }
                }
            }
        }
    }

    private func overviewDate(_ day: String) -> String {
        guard let value = UsageDay.date(day) else { return day }
        return value.formatted(.dateTime.month(.wide).day().locale(UsageDay.displayLocale))
            + " · " + value.formatted(.dateTime.weekday(.abbreviated).locale(UsageDay.displayLocale))
    }

    private func today(_ snapshot: UsageSnapshot, now: Date) -> some View {
        let stale = snapshot.isStale(at: now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(snapshot.isToday(at: now) ? "今日用量" : "账本用量", systemImage: "waveform.path")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                MeterMeta(overviewDate(snapshot.day)).lineLimit(1).layoutPriority(-1)
                MeterBadge(title: stale ? "缓存" : "已同步", tone: stale ? .warning : .success,
                           icon: stale ? "clock" : "checkmark")
            }
            UsageMetrics(UsageTotals(snapshot.report), tokenLabel: snapshot.isToday(at: now) ? "今日 Token" : "Token",
                         stacked: layout.stackMetrics, singleDay: true)
            MeterDivider()
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Label(snapshot.sourceName, systemImage: "laptopcomputer").font(.footnote.weight(.semibold))
                    Spacer(minLength: 8)
                    MeterMeta("\(snapshot.report.devices.count) 台设备")
                }
            }
            todayModels(snapshot)
            if !snapshot.report.hasUsageReadings {
                MeterMeta(snapshot.isToday(at: now) ? "今日已知零用量" : "当日已知零用量", icon: "checkmark.circle")
            }
        }
        .modifier(MeterCard(hero: true))
        .accessibilityIdentifier("overview-today")
    }

    @ViewBuilder
    private func todayModels(_ snapshot: UsageSnapshot) -> some View {
        let entries = ModelUsageRollup.entries(snapshot.report.agents)
            .filter { $0.totals.tokens > 0 || $0.totals.unknownTokens > 0 }.prefix(5)
        if !entries.isEmpty {
            MeterDivider()
            Text(snapshot.isToday(at: .now) ? "今日模型用量排行" : "当日模型用量排行")
                .font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: layout.columns ? [GridItem(.flexible()), GridItem(.flexible())] : [GridItem(.flexible())],
                      alignment: .leading, spacing: 5) {
                ForEach(entries) { entry in
                    Button { openModel(.model(entry.id), .today) } label: {
                        HStack(spacing: 6) {
                            UsageModelName(entry: entry)
                            Spacer(minLength: 4)
                            let amount = UsageText.tokens(entry.totals.tokens, unknown: entry.totals.unknownTokens, singleDay: true)
                            Text(amount).font(.footnote.monospacedDigit().weight(.medium))
                                .foregroundStyle(MeterColors.token)
                                .modifier(MeterNumberMotion(value: amount))
                                .lineLimit(1)
                        }
                        .frame(minHeight: 38)
                        .padding(.horizontal, 9)
                        .background(MeterColors.selection.opacity(0.6), in: .rect(cornerRadius: 9))
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(MeterCardPressStyle())
                }
            }
            .accessibilityIdentifier("overview-today-models")
        }
    }

    private func quotas(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MeterSection(title: "套餐额度") {
                OverviewArrow(label: "查看全部额度", action: showQuotas)
                    .accessibilityIdentifier("overview-all-quotas")
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                QuotaSummary(snapshot: snapshot, date: context.date, layout: layout)
            }
        }
    }

    private func trends(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MeterSection(title: "近七日趋势") {
                Button("周报", systemImage: "chevron.right", action: showWeekly)
                    .labelStyle(MeterTrailingIcon())
                    .modifier(MeterAction(.link))
            }
            UsageTrends(snapshot: snapshot, history: model.activityDays, day: $trendDay, metric: $trendMetric)
            if let issue = model.insightIssue {
                Button("重试读取近七日趋势", systemImage: "arrow.clockwise") { Task { await model.loadInsights() } }
                    .modifier(MeterAction(.secondary))
                MeterMeta(issue)
            }
        }
        .id(OverviewSection.trend)
    }

    private func calendar(_ snapshot: UsageSnapshot) -> some View {
        UsageCalendar(model: model, layout: layout, snapshot: snapshot, history: model.activityDays, day: $calendarDay,
                      issue: model.activityIssue, retry: { Task { await model.loadActivity() } }, showMonthly: showMonthly)
            .id(OverviewSection.calendar)
    }

    private func rankings(_ snapshot: UsageSnapshot) -> some View {
        let threshold = 0.05
        let models = model.insights?.recentModels ?? []
        let total = models.reduce(0.0) { $0 + Double($1.tokens) }
        let hasFrequentModel = total > 0 && models.contains { Double($0.tokens) / total >= threshold }
        return VStack(alignment: .leading, spacing: 8) {
            MeterSection(title: "设备用量") {
                OverviewArrow(label: "查看全部设备", action: showDevices)
                    .accessibilityIdentifier("overview-all-devices")
            }
            UsageRanking(entries: snapshot.report.devices.map(RankEntry.init), metric: .tokens, limit: 2, singleDay: true, open: openDevice)
            MeterSection(title: "近 7 天常用模型") {
                OverviewArrow(label: "打开模型排行", action: showModels)
                    .accessibilityIdentifier("overview-model-ranking")
            }
            if hasFrequentModel {
                UsageRanking(entries: models.map(RankEntry.init), metric: .tokens, limit: 3,
                             minimumShare: threshold, compactModelNames: true, open: { openModel(.agent($0), .week) })
            } else if model.insights?.recentModels == nil && model.insightIssue == nil && snapshot.offlineSince == nil {
                MeterSkeleton(shape: .rows(3), label: "正在读取常用模型")
            } else {
                MeterMeta("暂无符合条件的模型").modifier(MeterCard())
            }
        }
    }

    let openModel: (ModelSelection, DeviceUsagePeriod) -> Void
}

private struct OverviewArrow: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .modifier(MeterAction(.link))
        .accessibilityLabel(label)
    }
}

struct MeterTrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(.caption2.weight(.semibold)).accessibilityHidden(true)
        }
    }
}

struct ConnectPrompt: View {
    let title: String
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            MeterIcon(symbol: "laptopcomputer")
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(MeterColors.title)
                .accessibilityAddTraits(.isHeader)
            Text("连接一台运行 TokenMeter 的电脑，即可查看 Token、估算费用和套餐余量。")
                .font(.subheadline)
            MeterDivider()
            MeterMeta("仅读取来源共享的汇总", icon: "link")
            Button(action: add) {
                Label("前往连接", systemImage: "link").frame(maxWidth: .infinity)
            }
            .modifier(MeterAction())
            .accessibilityIdentifier("connect-source")
        }
        .modifier(MeterCard(hero: true, padding: 18))
    }
}

struct SourceNotice: View {
    let model: MobileModel

    var body: some View {
        if let issue = model.issue {
            let heading = model.snapshot?.offlineSince != nil ? "来源离线 · 显示缓存"
                : (model.snapshot == nil && !model.sources.isEmpty ? "来源离线 · 没有可用缓存" : "读取状态")
            MeterNotice(title: heading, message: issue, tone: .warning, icon: "exclamationmark.circle") {
                Button("重试", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .modifier(MeterAction(.secondary))
            }
        } else if model.snapshot?.offlineSince != nil {
            MeterNotice("来源离线 · 显示缓存", "来源上线后可重新读取。", tone: .warning, icon: "clock")
        }
    }
}
