import SwiftUI

struct Dashboard: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var calendarDay: String?
    let scroll: OverviewScroll?
    let addDevice: () -> Void
    let showQuotas: () -> Void
    let showWeekly: () -> Void
    let showMonthly: () -> Void
    let openQuota: (QuotaWindowReference) -> Void
    let openModel: (ModelSelection) -> Void
    var sidebarOccupied: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            MeterScroll(layout: layout) {
                if model.snapshot?.offlineSince == nil { SourceNotice(model: model) }
                if let snapshot = model.snapshot {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        today(snapshot, now: context.date)
                    }
                    .id(OverviewSection.today)
                    if layout.columns {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 12) {
                                quotas(snapshot)
                                trends(snapshot)
                            }.frame(width: (layout.width - layout.gutter * 2 - 14 - sidebarOccupied) * 0.54)
                            VStack(spacing: 12) {
                                UsageCalendar(model: model, layout: layout, snapshot: snapshot, history: model.activityDays,
                                              day: $calendarDay, issue: model.activityIssue,
                                              retry: { Task { await model.loadActivity() } }, showMonthly: showMonthly)
                                    .id(OverviewSection.calendar)
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    UpcomingQuotaResets(report: snapshot.report, now: context.date, stacked: true, sourceName: snapshot.sourceName, open: openQuota)
                                }
                            }.frame(maxWidth: .infinity)
                        }
                    } else {
                        quotas(snapshot)
                        trends(snapshot)
                    }
                } else if model.awaitsFirstReading {
                    MeterSkeleton(shape: .summary)
                    MeterSkeleton(shape: .rows(3))
                    MeterSkeleton(shape: .chart(100))
                } else if model.isLoaded && model.sources.isEmpty && model.issue == nil {
                    ConnectPrompt(title: tr("连接后查看今日用量"), add: addDevice)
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
        let current = snapshot.isToday(at: now)
        let report = snapshot.report
        let arrangement = layout.columns ? AnyLayout(HStackLayout(alignment: .center, spacing: 18))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return arrangement {
            VStack(alignment: .leading, spacing: layout.columns ? 7 : 10) {
                HStack(spacing: 6) {
                    Text(current ? tr("今日用量") : tr("账本用量")).font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if !layout.columns {
                        Text(overviewDate(snapshot.day)).font(.system(size: 12)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                    }
                    MeterBadge(title: stale ? tr("缓存") : tr("已同步"), tone: stale ? .warning : .success,
                               size: layout.columns ? 10 : 11, radius: 10, dot: true)
                        .accessibilityHint(snapshot.offlineSince != nil ? tr("来源离线 · 显示缓存") : "")
                    if layout.columns { deltaBadge(snapshot, current: current) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(UsageText.tokens(report.tokens, unknown: report.unknownTokens, singleDay: true))
                            .font(.system(size: layout.columns ? 34 : 32, weight: .bold, design: .monospaced))
                            .foregroundStyle(MeterColors.token).lineLimit(1).minimumScaleFactor(0.7)
                        Text("Tokens").font(.system(size: 12, weight: .medium)).foregroundStyle(MeterColors.muted)
                        Spacer(minLength: 2)
                        if !layout.columns { deltaBadge(snapshot, current: current) }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            cost(report)
                            if layout.columns { cacheHit(report) }
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 4) {
                            cost(report)
                            if layout.columns { cacheHit(report) }
                        }
                    }
                }
                if !layout.columns {
                    HStack(spacing: 5) {
                        Image(systemName: "laptopcomputer").font(.system(size: 12)).foregroundStyle(MeterColors.muted)
                        Text(snapshot.sourceName + " · " + tr("\(String(describing: report.devices.count)) 台设备"))
                            .foregroundStyle(MeterColors.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        cacheHit(report)
                    }.font(.system(size: 11, weight: .medium))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if layout.columns, !snapshot.report.agents.isEmpty {
                Rectangle().fill(MeterColors.line).frame(width: 1, height: 94).accessibilityHidden(true)
                todayModels(snapshot).frame(width: 340, alignment: .leading)
            } else {
                todayModels(snapshot).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, layout.columns ? 18 : 15).padding(.vertical, layout.columns ? 19 : 14)
        .modifier(MeterCard(padding: 0, radius: 16))
        .accessibilityIdentifier("overview-today")
    }

    @ViewBuilder
    private func cost(_ report: UsageReport) -> some View {
        Text(UsageText.estimate(report.costMicros, unknown: report.unknownCost))
            .font(.system(size: 16, weight: .bold, design: .monospaced)).foregroundStyle(MeterColors.cost)
            .lineLimit(1).minimumScaleFactor(0.7)
        MeterAPIBadge()
        if report.unknownCost > 0 {
            MeterBadge(title: UsageText.unpriced(report.unknownCost), tone: .warning, size: 10, radius: 5)
        }
    }

    @ViewBuilder
    private func deltaBadge(_ snapshot: UsageSnapshot, current: Bool) -> some View {
        if current, let delta = dailyChange(snapshot) {
            let value = delta.formatted(.percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)).locale(MobileStrings.locale))
            MeterBadge(title: tr("\(String(describing: value)) 较昨日"), tone: delta > 0 ? .success : .neutral, size: 10, radius: 6)
        }
    }

    @ViewBuilder
    private func cacheHit(_ report: UsageReport) -> some View {
        if let hit = UsageText.cacheHit(report.agents) {
            Text(mobileText("缓存命中 " + hit, "Cache hit " + hit))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(MeterColors.muted)
                .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
        }
    }

    private func dailyChange(_ snapshot: UsageSnapshot) -> Double? {
        guard let date = UsageDay.date(snapshot.day), let previous = Calendar.current.date(byAdding: .day, value: -1, to: date),
              let yesterday = model.activityDays.first(where: { $0.day == UsageDay.key(at: previous) })?.totals,
              yesterday.tokens > 0, yesterday.unknownTokens == 0, snapshot.report.unknownTokens == 0 else { return nil }
        return Double(snapshot.report.tokens) / Double(yesterday.tokens) - 1
    }

    @ViewBuilder
    private func todayModels(_ snapshot: UsageSnapshot) -> some View {
        let entries = ModelUsageRollup.entries(snapshot.report.agents)
            .filter { $0.totals.tokens > 0 || $0.totals.unknownTokens > 0 }.prefix(3)
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                if layout.columns { Text(mobileText("今日 Top 3 模型", "Today’s Top 3 Models")).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.secondary) }
                else { MeterDivider().padding(.bottom, 4) }
                ForEach(entries) { entry in
                    Button { openModel(.model(entry.id)) } label: {
                        HStack(spacing: 5) {
                            if case .vendor(let vendor) = entry.mark {
                                Circle().fill(vendor.indicator).frame(width: 6, height: 6).accessibilityHidden(true)
                            }
                            Text(entry.name).font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(MeterColors.text).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 3)
                            Text(UsageText.tokens(entry.totals.tokens, unknown: entry.totals.unknownTokens, singleDay: true))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(MeterColors.token)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            if layout.columns {
                                MeterFigure(value: UsageMetric.cost.display(entry.totals), ink: MeterColors.cost, size: 10)
                            } else {
                                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MeterColors.muted)
                            }
                        }
                        .frame(minHeight: layout.type.isAccessibilitySize ? 44 : layout.columns ? 29 : 32).padding(.horizontal, 10)
                        .background(MeterColors.raised, in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                    }
                    .buttonStyle(MeterCardPressStyle())
                    .accessibilityElement(children: .combine)
                }
            }
            .accessibilityIdentifier("overview-today-models")
        }
    }

    private func quotas(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(tr("套餐额度")).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MeterColors.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(layout.columns ? mobileText("进入额度中心", "Open Quotas") : mobileText("全部", "All"), systemImage: "chevron.right", action: showQuotas)
                    .labelStyle(MeterTrailingIcon())
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MeterColors.token)
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("查看全部额度"))
                    .accessibilityIdentifier("overview-all-quotas")
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                QuotaSummary(snapshot: snapshot, date: context.date, layout: layout, open: openQuota)
            }
        }
    }

    private func trends(_ snapshot: UsageSnapshot) -> some View {
        UsageTrends(snapshot: snapshot, history: model.activityDays, day: .constant(nil), metric: .constant(.tokens),
                    compact: true, showWeekly: showWeekly, wide: layout.columns)
            .id(OverviewSection.trend)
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
            Text(tr("连接一台运行 TokenMeter 的电脑，即可查看 Token、估算费用和套餐余量。"))
                .font(.subheadline)
            MeterDivider()
            MeterMeta(tr("连接后还可通过电脑使用 Codex 重置卡。"), icon: "link")
            Button(action: add) {
                Label(tr("前往连接"), systemImage: "link").frame(maxWidth: .infinity)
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
            let heading = model.snapshot?.offlineSince != nil ? tr("来源离线 · 显示缓存")
                : (model.snapshot == nil && !model.sources.isEmpty ? tr("来源离线 · 没有可用缓存") : tr("读取状态"))
            MeterNotice(title: heading, message: issue, tone: .warning, icon: "exclamationmark.circle") {
                Button(tr("重试"), systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .modifier(MeterAction(.secondary))
            }
        } else if model.snapshot?.offlineSince != nil {
            MeterNotice(tr("来源离线 · 显示缓存"), tr("来源上线后可重新读取。"), tone: .warning, icon: "clock")
        }
    }
}
