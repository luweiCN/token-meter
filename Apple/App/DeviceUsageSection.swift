import SwiftUI

struct RankEntry: Identifiable {
    enum Mark {
        case agent(String)
        case vendor(ModelVendor)

        @ViewBuilder
        func image(size: CGFloat) -> some View {
            switch self {
            case .agent(let id): AgentBrandMark(providerId: id, size: size)
            case .vendor(let vendor): vendor.mark(size: size)
            }
        }
    }

    let id: String
    let name: String
    let subtitle: String?
    let symbol: String?
    let totals: UsageTotals
    let mark: Mark?

    init(id: String, name: String, subtitle: String? = nil, symbol: String? = nil, mark: Mark? = nil, totals: UsageTotals) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.symbol = symbol
        self.mark = mark
        self.totals = totals
    }

    init(_ device: UsageReport.Device) {
        self.init(
            id: device.id, name: device.name, symbol: "laptopcomputer",
            totals: UsageTotals(tokens: device.tokens, costMicros: device.costMicros,
                                unknownTokens: device.unknownTokens, unknownCost: device.unknownCost)
        )
    }

    init(_ model: UsageReport.Model) {
        self.init(id: model.id, name: model.model, subtitle: ProviderNames.label(model.agent), mark: .agent(model.agent),
                  totals: UsageTotals(tokens: model.tokens, costMicros: model.costMicros,
                                      unknownTokens: model.unknownTokens, unknownCost: model.unknownCost))
    }
}

struct UsageRanking: View {
    let entries: [RankEntry]
    let metric: UsageMetric
    var limit: Int? = nil
    var minimumShare: Double = 0
    var total: Int64? = nil
    var singleDay = false
    var selection: String? = nil
    var compactModelNames = false
    var open: ((String) -> Void)? = nil

    private var showsDetailChevron: Bool { open != nil && selection == nil }

    var body: some View {
        let ranked = entries.sorted {
            let a = metric.value($0.totals) ?? -1
            let b = metric.value($1.totals) ?? -1
            return a == b ? $0.id < $1.id : a > b
        }
        let sum = total.map(Double.init) ?? entries.compactMap { metric.value($0.totals) }.reduce(0.0) { $0 + Double($1) }
        let matching = minimumShare == 0 ? ranked : ranked.filter { sum > 0 && Double(metric.value($0.totals) ?? 0) / sum >= minimumShare }
        let visible = Array(matching.prefix(limit ?? matching.count))
        let belowSelection = selection.flatMap { id -> String? in
            guard let index = visible.firstIndex(where: { $0.id == id }), index + 1 < visible.count else { return nil }
            return visible[index + 1].id
        }
        VStack(alignment: .leading, spacing: 0) {
            if ranked.isEmpty {
                MeterMeta("这个日期范围暂无用量记录").padding(14)
            }
            ForEach(visible) { entry in
                if entry.id != visible.first?.id {
                    MeterDivider()
                        .opacity(entry.id == selection || entry.id == belowSelection ? 0 : 1)
                        .padding(.horizontal, 14)
                }
                let share = sum > 0 ? metric.value(entry.totals).map { Double($0) / sum } : nil
                if let open {
                    Button { open(entry.id) } label: { row(entry, share: share) }
                        .buttonStyle(MeterCardPressStyle())
                        .accessibilityIdentifier("usage-rank-" + entry.id)
                        .accessibilityAddTraits(selection == entry.id ? .isSelected : [])
                } else {
                    row(entry, share: share)
                }
            }
        }
        .clipShape(.rect(cornerRadius: MeterCard.cornerRadius))
        .modifier(MeterCard(padding: 0))
    }

    private func row(_ entry: RankEntry, share: Double?) -> some View {
        let percent = share.map { $0.formatted(.percent.precision(.fractionLength(0...1))) }
        let selected = selection == entry.id
        return VStack(alignment: .leading, spacing: 6) {
            if compactModelNames {
                HStack(spacing: 6) {
                    UsageModelName(entry: entry)
                    Spacer(minLength: 4)
                    amount(entry, metric: metric)
                    if showsDetailChevron { chevron }
                }
            } else if let subtitle = entry.subtitle {
                modelRow(entry, subtitle: subtitle, percent: percent)
            } else {
                HStack(spacing: 8) {
                    if let symbol = entry.symbol { MeterIcon(symbol: symbol) }
                    VStack(alignment: .leading, spacing: 3) {
                        name(entry)
                        if let percent { MeterMeta(percent) }
                    }
                    Spacer(minLength: 5)
                    VStack(alignment: .trailing, spacing: 3) {
                        amount(entry, metric: metric)
                        amount(entry, metric: metric == .tokens ? .cost : .tokens)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    if showsDetailChevron { chevron }
                }
            }
            if let share {
                HStack(spacing: 7) {
                    UsageShareBar(share: share, ink: metric.ink)
                    if compactModelNames, let percent {
                        Text(percent).font(.caption.monospacedDigit()).foregroundStyle(MeterColors.muted)
                            .accessibilityLabel("\(metric.label)占比 \(percent)")
                    }
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(selected ? MeterColors.selection.opacity(0.65) : .clear, in: Rectangle())
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func modelRow(_ entry: RankEntry, subtitle: String, percent: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                name(entry)
                Spacer(minLength: 5)
                if showsDetailChevron { chevron }
            }
            HStack(spacing: 6) {
                if let percent { MeterMeta(percent) }
                Spacer(minLength: 5)
                HStack(spacing: 4) {
                    entry.mark?.image(size: 12)
                    Text(subtitle).font(.footnote).foregroundStyle(MeterColors.muted).lineLimit(1)
                }
            }
            HStack {
                amount(entry, metric: .tokens)
                Spacer(minLength: 6)
                amount(entry, metric: .cost)
            }
            .padding(.top, 2)
        }
    }

    private func name(_ entry: RankEntry) -> some View {
        Text(entry.name).font(.subheadline.weight(.semibold))
            .foregroundStyle(selection == entry.id ? MeterColors.token : MeterColors.title)
            .lineLimit(1)
    }

    private func amount(_ entry: RankEntry, metric: UsageMetric) -> some View {
        let value = metric.display(entry.totals, singleDay: singleDay)
        return Text(value)
            .font(.system(.footnote, design: .monospaced, weight: .medium))
            .foregroundStyle(metric.ink).lineLimit(1).minimumScaleFactor(0.8)
            .modifier(MeterNumberMotion(value: value))
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            .foregroundStyle(MeterColors.muted).accessibilityHidden(true)
    }
}

struct UsageModelName: View {
    let entry: RankEntry

    var body: some View {
        HStack(spacing: 4) {
            entry.mark?.image(size: 15)
            if let label = entry.subtitle {
                Text(label).foregroundStyle(MeterColors.muted)
                    .lineLimit(1).layoutPriority(1)
                Text("·").foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
            Text(entry.name).fontWeight(.semibold).foregroundStyle(MeterColors.title).lineLimit(1)
        }
        .font(.footnote)
    }
}

struct UsageReadingContent<Content: View>: View {
    let model: MobileModel
    let snapshot: UsageSnapshot
    let range: UsageRange
    var device: String = ""
    var showTrendPlaceholder = false
    @ViewBuilder let content: (UsageReport, Date, Bool) -> Content

    private struct Request: Hashable {
        let source: String
        let range: UsageRange
        let device: String
        let received: Date
        let offline: Bool
    }

    @State private var failure: (request: Request, needsUpdate: Bool)?

    private var request: Request {
        Request(source: snapshot.sourceID, range: range, device: device,
                received: snapshot.receivedAt, offline: snapshot.offlineSince != nil)
    }

    var body: some View {
        let key = request
        VStack(alignment: .leading, spacing: 12) {
            if device.isEmpty && range.from == snapshot.day && range.to == snapshot.day {
                content(snapshot.report, snapshot.receivedAt, snapshot.isStale(at: .now))
            } else {
                if let cached = model.deviceReading(source: key.source, device: device, range: range) {
                    let partial = cached.report.timePrecision == "partial"
                    if !partial || cached.report.hasUsageReadings {
                        let stale = key.offline || (failure?.request == key && cached.refreshedAt != key.received)
                        content(cached.report, cached.readAt, stale)
                    }
                    if partial {
                        MeterMeta(cached.report.hasUsageReadings ? "部分历史只有 5 分钟或按日汇总" : "该时段暂无可确认的用量", icon: "clock")
                    }
                }
                if let failure, failure.request == key {
                    MeterNotice(title: "暂时无法读取这个时间范围",
                                message: failure.needsUpdate ? "更新来源设备的 TokenMeter 后即可查询自选时间。" : "请检查来源设备是否在线。",
                                tone: .warning) {
                        Button("重试", systemImage: "arrow.clockwise") { Task { await load(key, force: true) } }
                            .modifier(MeterAction(.secondary))
                    }
                } else if model.deviceReading(source: key.source, device: device, range: range) == nil {
                    if key.offline {
                        MeterNotice("暂无该日期范围的缓存", "来源上线后可重新读取。", tone: .warning, icon: "clock")
                    } else {
                        MeterSkeleton(shape: .summary, label: "正在读取\(range.title)")
                        if showTrendPlaceholder { MeterSkeleton(shape: .chart(104)) }
                        MeterSkeleton(shape: .rows(4))
                    }
                }
            }
        }
        .task(id: key) { await load(key, force: false) }
    }

    private func load(_ key: Request, force: Bool) async {
        guard !key.offline, !device.isEmpty || range.from != snapshot.day || range.to != snapshot.day else { return }
        failure = nil
        do {
            try await model.refreshDeviceReading(snapshot: snapshot, device: device, range: range, force: force)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = (key, (error as? MobileModel.DeviceReadingError) == .unsupportedTime) }
        }
    }
}

struct UsageShareBar: View {
    let share: Double
    let ink: Color
    var height: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(MeterColors.selection)
                .overlay(alignment: .leading) {
                    Capsule().fill(ink).frame(width: geometry.size.width * min(1, max(0, share)))
                }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.30), value: share)
        .accessibilityHidden(true)
    }
}

struct DevicesPage: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var period: DeviceUsagePeriod
    @Binding var metric: UsageMetric
    let addDevice: () -> Void
    let openDevice: (String) -> Void
    let openConnection: (String) -> Void

    var body: some View {
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if let snapshot = model.snapshot, let range = period.range(through: snapshot.day) {
                let arrangement = layout.columns && model.sources.count > 1 ? AnyLayout(HStackLayout(alignment: .top, spacing: 17))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 19))
                arrangement {
                    usage(snapshot, range: range).frame(maxWidth: .infinity)
                    connections.frame(maxWidth: .infinity)
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .rows(4))
            } else if model.sources.isEmpty && model.isLoaded && model.issue == nil {
                ConnectPrompt(title: "连接后查看设备用量", add: addDevice)
            } else if !model.sources.isEmpty {
                connections
            }
        }
        .refreshable { await model.refresh() }
    }

    private func usage(_ snapshot: UsageSnapshot, range: UsageRange) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            MeterSection(title: "设备用量") {
                UsagePeriodMenu(period: $period, day: snapshot.day).accessibilityIdentifier("devices-period")
            }
            UsageReadingContent(model: model, snapshot: snapshot, range: range) { report, _, stale in
                VStack(alignment: .leading, spacing: 10) {
                    MeterMeta("\(range.title) · \(report.devices.count) 台设备")
                    UsageMetrics(UsageTotals(report), stacked: layout.stackMetrics, singleDay: range.isSingleDay)
                    if stale { MeterMeta("缓存读数", icon: "clock") }
                }
                .modifier(MeterCard(hero: true))
                MeterSection(title: "设备排行") {
                    MeterChoice(title: "设备排序", choices: UsageMetric.allCases, selection: $metric, label: \.label, compact: true)
                }
                UsageRanking(entries: report.devices.map(RankEntry.init), metric: metric,
                             singleDay: range.isSingleDay, open: openDevice)
            }
        }
    }

    private var connections: some View {
        SourceConnections(model: model, add: addDevice, open: openConnection)
    }
}

struct SourceConnections: View {
    let model: MobileModel
    var selection: String? = nil
    let add: () -> Void
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MeterSection(title: "我的连接") {
                Button("添加设备", systemImage: "plus", action: add).modifier(MeterAction(.link))
            }
            VStack(alignment: .leading, spacing: 0) {
                if model.sources.isEmpty { MeterMeta("暂无连接").padding(14) }
                ForEach(model.sources) { source in
                    if source.id != model.sources.first?.id { MeterDivider().padding(.horizontal, 14) }
                    Button { open(source.id) } label: { row(source) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == source.id ? .isSelected : [])
                }
            }
            .modifier(MeterCard(padding: 0))
        }
        .accessibilityIdentifier("source-connections")
    }

    private func row(_ source: PairedSource) -> some View {
        let plan = model.paths.plan(for: source)
        let status = model.paths.state(for: source.id)
        let used = plan.paths.first { $0.id == status.active }
        let current = model.snapshot?.sourceID == source.id
        let offline = status.checkedAt != nil && used == nil
        let pending = model.pendingSourceID == source.id
        return HStack(spacing: 9) {
            MeterIcon(symbol: "laptopcomputer")
            VStack(alignment: .leading, spacing: 3) {
                Text(source.name).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                    .fixedSize(horizontal: false, vertical: true)
                MeterMeta([used?.title, "\(plan.paths.count) 条路径"].compactMap { $0 }.joined(separator: " · "))
                MeterBadge(title: pending ? "正在切换" : offline ? "离线" : current ? "当前来源" : "备用",
                           tone: offline ? .warning : current ? .success : .neutral)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MeterColors.muted).accessibilityHidden(true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selection == source.id ? MeterColors.selection : .clear, in: .rect(cornerRadius: 11))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
