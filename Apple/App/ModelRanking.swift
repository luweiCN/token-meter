import SwiftUI

struct ModelsPage: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var period: DeviceUsagePeriod
    @Binding var selection: String?
    let openDevice: (String) -> Void
    let addDevice: () -> Void
    let open: (String) -> Void
    @State private var metric: UsageMetric = .tokens

    var body: some View {
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if let snapshot = model.snapshot, let range = period.range(through: snapshot.day) {
                MeterSection(title: range.hasTime ? "统计范围" : range.title) {
                    UsagePeriodMenu(period: $period, day: snapshot.day).accessibilityIdentifier("model-ranking-date")
                }
                if range.hasTime { MeterMeta(range.title).accessibilityIdentifier("model-ranking-custom-range") }
                UsageReadingContent(model: model, snapshot: snapshot, range: range) { report, _, stale in
                    totals(report, singleDay: range.isSingleDay)
                    if stale { MeterMeta("缓存读数", icon: "clock") }
                    let entry = report.agents.first { $0.id == selection } ?? report.agents.max {
                        metric == .tokens ? $0.tokens < $1.tokens : $0.costMicros < $1.costMicros
                    }
                    if layout.columns {
                        HStack(alignment: .top, spacing: 16) {
                            ranking(report, selected: entry?.id, singleDay: range.isSingleDay).frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 8) {
                                if let entry {
                                    MeterSection(entry.model)
                                    ModelBreakdown(model: model, snapshot: snapshot, range: range, report: report,
                                                   selection: .agent(entry.id), entry: RankEntry(entry), openDevice: openDevice)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        ranking(report, selected: nil, singleDay: range.isSingleDay)
                    }
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .rows(6))
            } else if model.isLoaded && model.sources.isEmpty && model.issue == nil {
                ConnectPrompt(title: "连接后查看模型用量", add: addDevice)
            }
        }
        .refreshable { await model.refresh() }
    }

    private func totals(_ report: UsageReport, singleDay: Bool) -> some View {
        let values = UsageTotals(report)
        let layout = layout.stackMetrics ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            MeterValue(label: "总 Token", value: UsageText.tokens(report.tokens, unknown: report.unknownTokens, singleDay: singleDay),
                       color: MeterColors.token, font: .system(.title3, design: .monospaced, weight: .semibold))
                .accessibilityValue(report.tokens == 0 && report.unknownTokens > 0 ? "Token 未知" : "\(report.tokens.formatted()) Token")
                .modifier(MeterCard(padding: 12))
            MeterValue(label: report.unknownCost > 0 ? "已知估算费用" : "总估算费用", value: UsageMetric.cost.display(values),
                       color: MeterColors.cost, font: .system(.title3, design: .monospaced, weight: .semibold))
                .modifier(MeterCard(padding: 12))
        }
    }

    private func ranking(_ report: UsageReport, selected: String?, singleDay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MeterSection(title: "模型用量") {
                MeterChoice(title: "模型排序", choices: UsageMetric.allCases, selection: $metric, label: \.label, compact: true)
                    .accessibilityIdentifier("model-ranking-sort")
            }
            UsageRanking(entries: report.agents.map(RankEntry.init), metric: metric, singleDay: singleDay,
                         selection: selected, open: { id in selection = id; open(id) })
        }
    }
}

struct ModelDetailPage: View {
    let model: MobileModel
    let layout: MobileLayout
    let selection: ModelSelection
    let period: DeviceUsagePeriod
    let openDevice: (String) -> Void

    var body: some View {
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if let snapshot = model.snapshot, let range = period.range(through: snapshot.day) {
                UsageReadingContent(model: model, snapshot: snapshot, range: range, showTrendPlaceholder: true) { report, _, stale in
                    if let entry = selection.entry(in: report.agents) {
                        MeterHeading(title: entry.name, subtitle: [entry.subtitle, range.title].compactMap { $0 }.joined(separator: " · "))
                        if stale { MeterMeta("缓存读数", icon: "clock") }
                        ModelBreakdown(model: model, snapshot: snapshot, range: range, report: report, selection: selection, entry: entry,
                                       stackMetrics: layout.stackMetrics, openDevice: openDevice)
                    } else {
                        MeterHeading(title: "模型详情")
                        MeterNotice("暂无模型记录", "该模型在选中区间没有可用读数。")
                    }
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .chart(104))
                MeterSkeleton(shape: .rows(3))
            } else {
                MeterHeading(title: "模型详情")
            }
        }
        .navigationTitle("模型详情")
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
            VStack(alignment: .leading, spacing: 10) {
                UsageMetrics(entry.totals, stacked: stackMetrics, singleDay: range.isSingleDay)
                if entry.totals.unknownTokens == 0 && report.tokens > 0 {
                    let share = Double(entry.totals.tokens) / Double(report.tokens)
                    MeterDivider()
                    MeterMeta("Token 占比 " + share.formatted(.percent.precision(.fractionLength(0...1))))
                    UsageShareBar(share: share, ink: MeterColors.token)
                }
            }
            .modifier(MeterCard(hero: true))
            MeterSection("分设备用量")
            let pending = !devices.isEmpty && snapshot.offlineSince == nil && completed != request
            if loaded.isEmpty && pending {
                MeterSkeleton(shape: .rows(min(devices.count, 3)), label: "正在读取分设备用量")
            } else {
                UsageRanking(entries: rows, metric: .tokens, total: entry.totals.tokens, singleDay: range.isSingleDay, open: openDevice)
            }
            if (snapshot.offlineSince != nil || !pending) &&
                loaded.contains(where: { snapshot.offlineSince != nil || $0.refreshedAt != snapshot.receivedAt }) {
                MeterMeta("部分设备明细来自缓存", icon: "clock")
            }
            if loaded.count < devices.count && !pending {
                MeterMeta("部分设备暂无所选区间的读数。")
                if snapshot.offlineSince == nil {
                    Button("重试读取", systemImage: "arrow.clockwise") { retry += 1 }
                        .modifier(MeterAction(.secondary))
                }
            }
            if entry.totals.unknownCost > 0 {
                MeterMeta("部分记录价格未知，已知 Token 仍计入汇总。", icon: "info.circle")
            }
            if let span = ModelTrendSpan(range: range, observed: snapshot.receivedAt) {
                ModelUsageTrend(model: model, snapshot: snapshot, span: span, modelSelection: selection)
            }
        }
        .task(id: request) {
            guard snapshot.offlineSince == nil else { return }
            for device in devices {
                guard !Task.isCancelled else { return }
                _ = try? await model.refreshDeviceReading(snapshot: snapshot, device: device.id, range: range, force: retry > 0)
            }
            if !Task.isCancelled { completed = request }
        }
    }
}
