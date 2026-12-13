import SwiftUI

struct ModelsPage: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var period: DeviceUsagePeriod
    let addDevice: () -> Void
    let open: (String) -> Void
    @State private var metric: UsageMetric = .tokens
    @State private var agent: String?

    var body: some View {
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if let snapshot = model.snapshot, let range = period.range(through: snapshot.day) {
                if range.hasTime { MeterMeta(range.title).accessibilityIdentifier("model-ranking-custom-range") }
                UsageReadingContent(model: model, snapshot: snapshot, range: range) { report, _, stale in
                    let agents = Array(Set(report.agents.map(\.agent))).sorted()
                    let active = agent.flatMap { agents.contains($0) ? $0 : nil }
                    let filtered = report.agents.filter { active == nil || $0.agent == active }
                    totals(filtered, singleDay: range.isSingleDay)
                    if stale { MeterMeta(tr("缓存读数"), icon: "clock") }
                    let sortChoice = MeterChoice(title: tr("模型排序"), choices: UsageMetric.allCases, selection: $metric,
                                                 label: { $0 == .tokens ? tr("按 Token") : tr("按费用") }, density: .compact)
                        .accessibilityIdentifier("model-ranking-sort")
                    let activeAgent = active.map(ProviderNames.shortLabel) ?? tr("全部 Agent")
                    let agentMenu = MeterMenu(title: mobileText("筛选 Agent", "Filter by Agent"), value: activeAgent, identifier: "model-ranking-agent") {
                        Picker(tr("全部 Agent"), selection: Binding(get: { active }, set: { agent = $0 })) {
                            Text(tr("全部 Agent")).tag(nil as String?)
                            ForEach(agents, id: \.self) { key in
                                Text(ProviderNames.shortLabel(key)).tag(Optional(key))
                            }
                        }
                    } label: {
                        Label(activeAgent, systemImage: "chevron.down")
                            .labelStyle(MeterTrailingIcon()).font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(MeterColors.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .padding(.horizontal, 9).frame(height: 30)
                            .modifier(MeterInset(fill: MeterColors.surface, outlined: true))
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            sortChoice.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 4)
                            agentMenu.fixedSize(horizontal: true, vertical: false)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            sortChoice
                            agentMenu
                        }
                    }
                    UsageRanking(entries: ModelUsageRollup.entries(filtered), metric: metric,
                                 singleDay: range.isSingleDay, open: open)
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .rows(6))
            } else if model.isLoaded && model.sources.isEmpty && model.issue == nil {
                ConnectPrompt(title: tr("连接后查看模型用量"), add: addDevice)
            }
        }
        .refreshable { await model.refresh() }
    }

    private func totals(_ models: [UsageReport.Model], singleDay: Bool) -> some View {
        let values = models.map { RankEntry($0).totals }.reduce(UsageTotals.zero) { $0.adding($1) }
        let arrangement = layout.stackMetrics ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return arrangement {
            VStack(alignment: .leading, spacing: 5) {
                Text(tr("总 Token")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                MeterFigure(value: UsageText.tokens(values.tokens, unknown: values.unknownTokens, singleDay: singleDay),
                            ink: MeterColors.token, size: 24)
                Text(tr("\(String(describing: Set(models.map { ModelUsageRollup.key($0.model) }).count)) 个活跃模型"))
                    .font(.system(size: 10)).foregroundStyle(MeterColors.secondary)
            }
            .modifier(MeterCard(padding: 13, radius: 14))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(mobileText("估算花费", "Estimated Cost")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                    MeterAPIBadge()
                }
                MeterFigure(value: UsageMetric.cost.display(values), ink: MeterColors.cost, size: 22)
                if values.unknownCost > 0 {
                    MeterBadge(title: UsageText.unpriced(values.unknownCost), tone: .warning)
                } else if let hit = UsageText.cacheHit(models) {
                    Text(mobileText("缓存命中 " + hit, "Cache hit " + hit))
                        .font(.system(size: 10)).foregroundStyle(MeterColors.success)
                } else {
                    Text(mobileText("缓存命中 —", "Cache hit —")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                }
            }
            .modifier(MeterCard(padding: 13, radius: 14))
        }
    }
}

struct ModelDetailPage: View {
    let model: MobileModel
    let layout: MobileLayout
    let selection: ModelSelection
    let period: DeviceUsagePeriod
    @State private var selectedPeriod: DeviceUsagePeriod?
    let openDevice: (String, DeviceUsagePeriod) -> Void

    var body: some View {
        MeterScroll(layout: layout, spacing: 9) {
            SourceNotice(model: model)
            if let snapshot = model.snapshot, let range = (selectedPeriod ?? period).range(through: snapshot.day) {
                if range.hasTime { MeterMeta(range.title).accessibilityIdentifier("model-detail-custom-range") }
                UsageReadingContent(model: model, snapshot: snapshot, range: range, showTrendPlaceholder: true) { report, _, stale in
                    if let entry = selection.entry(in: report.agents) {
                        if stale { MeterMeta(tr("缓存读数"), icon: "clock") }
                        ModelBreakdown(model: model, snapshot: snapshot, range: range, report: report, selection: selection, entry: entry,
                                       stackMetrics: layout.stackMetrics, openDevice: { openDevice($0, selectedPeriod ?? period) })
                    } else {
                        MeterHeading(title: tr("模型详情"))
                        MeterNotice(tr("暂无模型记录"), tr("该模型在选中区间没有可用读数。"))
                    }
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .chart(104))
                MeterSkeleton(shape: .rows(3))
            } else {
                MeterHeading(title: tr("模型详情"))
            }
        }
        .navigationTitle(selection.title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(selection.title)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(MeterColors.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel(selection.title)
                    .accessibilityAddTraits(.isHeader)
            }
            if let snapshot = model.snapshot {
                ToolbarItem(placement: .topBarTrailing) {
                    UsagePeriodMenu(period: Binding(get: { selectedPeriod ?? period }, set: { selectedPeriod = $0 }),
                                    day: snapshot.day, host: .toolbar, identifier: "model-detail-period")
                }
            }
        }
        .refreshable { await model.refresh() }
    }
}

private struct ModelBreakdown: View {
    let model: MobileModel
    let snapshot: UsageSnapshot
    let range: UsageRange
    let report: UsageReport
    let selection: ModelSelection
    let entry: RankEntry
    var stackMetrics = false
    let openDevice: (String) -> Void

    @State private var completed: String?
    @State private var retry = 0

    private var request: String { "\(snapshot.sourceID)/\(snapshot.receivedAt.timeIntervalSince1970)/\(range.from)/\(range.to)/\(entry.id)/\(retry)" }

    private var contributingDevices: [UsageReport.Device] {
        report.devices.filter { $0.tokens > 0 || $0.costMicros > 0 || $0.unknownTokens > 0 || $0.unknownCost > 0 }
    }

    var body: some View {
        let devices = contributingDevices
        let loaded = devices.compactMap { model.deviceReading(source: snapshot.sourceID, device: $0.id, range: range) }
        let rows = loaded.compactMap { reading -> RankEntry? in
            guard let item = selection.entry(in: reading.report.agents),
                  let device = reading.report.devices.first(where: { $0.id == reading.deviceID }) else { return nil }
            return RankEntry(id: device.id, name: device.name, symbol: "laptopcomputer", totals: item.totals)
        }
        VStack(alignment: .leading, spacing: 10) {
            summary
            if let span = ModelTrendSpan(range: range, observed: snapshot.receivedAt) {
                ModelUsageTrend(model: model, snapshot: snapshot, span: span, modelSelection: selection)
            }
            let pending = !devices.isEmpty && snapshot.offlineSince == nil && completed != request
            if loaded.isEmpty && pending {
                MeterSkeleton(shape: .rows(min(devices.count, 3)), label: tr("正在读取分设备用量"))
            } else {
                ReportRanking(entries: rows, total: entry.totals.tokens, limit: nil,
                              title: mobileText("分设备拆解", "By Device"), open: openDevice)
            }
            if (snapshot.offlineSince != nil || !pending) &&
                loaded.contains(where: { snapshot.offlineSince != nil || $0.refreshedAt != snapshot.receivedAt }) {
                MeterMeta(tr("部分设备明细来自缓存"), icon: "clock")
            }
            if loaded.count < devices.count && !pending {
                MeterMeta(tr("部分设备暂无所选区间的读数。"))
                if snapshot.offlineSince == nil {
                    Button(tr("重试读取"), systemImage: "arrow.clockwise") { retry += 1 }
                        .modifier(MeterAction(.secondary))
                }
            }
            if entry.totals.unknownCost > 0 {
                MeterMeta(tr("部分记录价格未知，已知 Token 仍计入汇总。"), icon: "info.circle")
            }
        }
        .task(id: request) {
            guard snapshot.offlineSince == nil else { return }
            await withTaskGroup(of: Void.self) { group in
                for device in devices {
                    group.addTask { @MainActor in
                        guard !Task.isCancelled else { return }
                        _ = try? await model.refreshDeviceReading(snapshot: snapshot, device: device.id, range: range, force: retry > 0)
                    }
                }
            }
            if !Task.isCancelled { completed = request }
        }
    }
    private var summary: some View {
        let rows = report.agents.filter(selection.matches)
        let vendor = ModelUsageRollup.vendor(ModelUsageRollup.key(entry.name))
        let agents = Set(rows.map { ProviderNames.label($0.agent) }).sorted().joined(separator: " / ")
        let identity = [vendor?.name, agents.isEmpty ? nil : agents].compactMap { $0 }.joined(separator: " · ")
        let share = report.tokens > 0 && entry.totals.unknownTokens == 0 && report.unknownTokens == 0
            ? Double(entry.totals.tokens) / Double(report.tokens) : nil
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                MeterDot(ink: vendor?.indicator ?? MeterColors.muted, size: 7)
                Text(identity).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 3)
                if let share {
                    let formatted = share.formatted(.percent.precision(.fractionLength(1)))
                    MeterBadge(title: mobileText("占比 " + formatted, formatted + " share"), tone: .accent)
                }
            }
            let metrics = stackMetrics ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 5))
            metrics {
                MeterFigure(value: UsageMetric.tokens.display(entry.totals, singleDay: range.isSingleDay, includesUnit: false), ink: MeterColors.token, size: 28)
                if !stackMetrics { Spacer(minLength: 2) }
                MeterFigure(value: UsageMetric.cost.display(entry.totals), ink: MeterColors.cost, size: 16)
                MeterAPIBadge()
            }
            if let share { UsageShareBar(share: share, ink: MeterColors.token, height: 6) }
            metrics {
                cell(mobileText("输入 Token", "Input Tokens"), rows, count: rows.reduce(0) { $0 + $1.input })
                cell(mobileText("输出 Token", "Output Tokens"), rows, count: rows.reduce(0) { $0 + $1.output })
                cell(mobileText("缓存命中", "Cache Hit"), value: UsageText.cacheHit(rows) ?? "—", ink: MeterColors.success)
            }
        }
        .modifier(MeterCard(padding: 14, radius: 15))
    }

    private func cell(_ title: String, _ rows: [UsageReport.Model], count: Int64) -> some View {
        cell(title, value: rows.isEmpty || rows.contains(where: { $0.unknownTokens > 0 }) ? "—" : UsageText.tokens(count),
             ink: MeterColors.title)
    }

    private func cell(_ title: String, value: String, ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 9)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.75)
            MeterFigure(value: value, ink: ink, size: 13)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .modifier(MeterInset(radius: 9))
    }

}
