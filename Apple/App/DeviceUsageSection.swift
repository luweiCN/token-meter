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
    let cacheHit: String?
    let deviceStatus: String?
    let isCurrentDevice: Bool

    init(id: String, name: String, subtitle: String? = nil, symbol: String? = nil, mark: Mark? = nil, totals: UsageTotals, cacheHit: String? = nil, deviceStatus: String? = nil, isCurrentDevice: Bool = false) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.symbol = symbol
        self.mark = mark
        self.cacheHit = cacheHit
        self.deviceStatus = deviceStatus
        self.isCurrentDevice = isCurrentDevice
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
                                      unknownTokens: model.unknownTokens, unknownCost: model.unknownCost),
                  cacheHit: UsageText.cacheHit([model]))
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
                MeterMeta(tr("这个日期范围暂无用量记录")).padding(14)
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
                    if let symbol = entry.symbol {
                        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                            .foregroundStyle(entry.isCurrentDevice ? MeterColors.token : MeterColors.secondary)
                            .frame(width: 34, height: 34).modifier(MeterInset(radius: 9, outlined: true))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        name(entry)
                        if let status = entry.deviceStatus {
                            HStack(spacing: 4) {
                                if entry.isCurrentDevice { MeterDot(ink: MeterColors.success, size: 5) }
                                Text(status).font(.system(size: 10))
                                    .foregroundStyle(entry.isCurrentDevice ? MeterColors.success : MeterColors.muted)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                        }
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
            if entry.totals.unknownCost > 0 {
                MeterBadge(title: UsageText.unpriced(entry.totals.unknownCost), tone: .warning)
            }
            if let share {
                HStack(spacing: 7) {
                    UsageShareBar(share: share, ink: metric.ink, height: entry.subtitle == nil ? 5 : 3.5)
                    if compactModelNames, let percent {
                        Text(percent).font(.caption.monospacedDigit()).foregroundStyle(MeterColors.muted)
                            .accessibilityLabel(tr("\(String(describing: metric.label))占比 \(String(describing: percent))"))
                    }
                }
            }
            if !compactModelNames, entry.subtitle == nil, let percent {
                HStack {
                    Text(mobileText("占总用量 " + percent, percent + " of total"))
                        .foregroundStyle(MeterColors.muted)
                    Spacer(minLength: 4)
                    if let hit = entry.cacheHit {
                        Text(mobileText("缓存命中 " + hit, "Cache hit " + hit)).foregroundStyle(MeterColors.success)
                    }
                }
                .font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.75)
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
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                MeterDot(ink: ModelUsageRollup.vendor(ModelUsageRollup.key(entry.name))?.indicator ?? MeterColors.muted)
                Text(entry.name).font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(MeterColors.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 5)
                amount(entry, metric: .tokens)
                if showsDetailChevron { chevron }
            }
            HStack(spacing: 6) {
                Text([subtitle, percent.map { mobileText("占比 " + $0, $0 + " share") }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 5)
                amount(entry, metric: .cost)
            }
        }
    }

    private func name(_ entry: RankEntry) -> some View {
        Text(entry.name).font(.subheadline.weight(.semibold))
            .foregroundStyle(selection == entry.id ? MeterColors.token : MeterColors.title)
            .lineLimit(1).truncationMode(.middle)
    }

    private func amount(_ entry: RankEntry, metric: UsageMetric) -> some View {
        let value = metric.display(entry.totals, singleDay: singleDay, includesUnit: false)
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
                        MeterMeta(cached.report.hasUsageReadings ? tr("部分历史只有 5 分钟或按日汇总") : tr("该时段暂无可确认的用量"), icon: "clock")
                    }
                }
                if let failure, failure.request == key {
                    MeterNotice(title: tr("暂时无法读取这个时间范围"),
                                message: failure.needsUpdate ? tr("更新来源设备的 TokenMeter 后即可查询自选时间。") : tr("请检查来源设备是否在线。"),
                                tone: .warning) {
                        Button(tr("重试"), systemImage: "arrow.clockwise") { Task { await load(key, force: true) } }
                            .modifier(MeterAction(.secondary))
                    }
                } else if model.deviceReading(source: key.source, device: device, range: range) == nil {
                    if key.offline {
                        MeterNotice(tr("暂无该日期范围的缓存"), tr("来源上线后可重新读取。"), tone: .warning, icon: "clock")
                    } else {
                        MeterSkeleton(shape: .summary, label: tr("正在读取\(String(describing: range.title))"))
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
                ConnectPrompt(title: tr("连接后查看设备用量"), add: addDevice)
            } else if !model.sources.isEmpty {
                connections
            }
        }
        .refreshable { await model.refresh() }
    }

    private func usage(_ snapshot: UsageSnapshot, range: UsageRange) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let periodMenu = UsagePeriodMenu(period: $period, day: snapshot.day, identifier: "devices-period")
            let sortChoice = MeterChoice(title: tr("设备排序"), choices: UsageMetric.allCases, selection: $metric,
                                         label: { $0 == .tokens ? "Token" : tr("费用") }, density: .compact)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    periodMenu.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 4)
                    sortChoice.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    periodMenu
                    sortChoice
                }
            }
            UsageReadingContent(model: model, snapshot: snapshot, range: range) { report, _, stale in
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(period == .today ? mobileText("今日设备合计", "Device Totals Today") : range.title)
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                        Spacer(minLength: 3)
                        let count = report.devices.filter { $0.tokens > 0 || $0.unknownTokens > 0 }.count
                        Text(mobileText("\(count) 台活跃设备", "\(count) active devices"))
                            .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                    }
                    if layout.stackMetrics {
                        UsageMetrics(UsageTotals(report), stacked: true, singleDay: range.isSingleDay)
                    } else {
                        HStack(spacing: 5) {
                            MeterFigure(value: UsageMetric.tokens.display(UsageTotals(report), singleDay: range.isSingleDay, includesUnit: false), ink: MeterColors.token, size: 26)
                            Spacer(minLength: 4)
                            MeterFigure(value: UsageMetric.cost.display(UsageTotals(report)), ink: MeterColors.cost, size: 16)
                            MeterAPIBadge()
                        }
                    }
                    if report.unknownCost > 0 { MeterBadge(title: UsageText.unpriced(report.unknownCost), tone: .warning) }
                    if stale { MeterMeta(tr("缓存读数"), icon: "clock") }
                }
                .modifier(MeterCard(padding: 14))
                Text(mobileText("设备用量排行", "Device Usage Ranking"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                    .accessibilityAddTraits(.isHeader)
                let rows = report.devices.map { device -> RankEntry in
                    let entry = RankEntry(device)
                    let usage = model.deviceReading(source: snapshot.sourceID, device: device.id, range: range)?.report
                    let hit = (usage ?? (report.devices.count == 1 ? report : nil)).flatMap { UsageText.cacheHit($0.agents) }
                    let online = !stale && snapshot.offlineSince == nil && snapshot.receivedAt.timeIntervalSince(device.observedAt) < 5 * 60
                    let timestamp = device.observed > 0
                        ? device.observedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(MobileStrings.locale)) : nil
                    let os = device.os == "darwin" ? "macOS" : device.os
                    let status = [os.isEmpty ? nil : os, online ? mobileText("在线", "Online") : timestamp].compactMap { $0 }.joined(separator: " · ")
                    return RankEntry(id: entry.id, name: entry.name, symbol: entry.symbol, totals: entry.totals,
                                     cacheHit: hit, deviceStatus: status.isEmpty ? nil : status, isCurrentDevice: online)
                }
                UsageRanking(entries: rows, metric: metric,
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
            Text(tr("我的连接")).font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                .accessibilityAddTraits(.isHeader)
            if model.sources.isEmpty {
                Button(tr("添加设备"), systemImage: "plus", action: add).modifier(MeterAction(.link))
            }
            VStack(alignment: .leading, spacing: 0) {
                if model.sources.isEmpty { MeterMeta(tr("暂无连接")).padding(14) }
                ForEach(model.sources) { source in
                    if source.id != model.sources.first?.id { MeterDivider().padding(.horizontal, 14) }
                    Button { open(source.id) } label: { row(source) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("source-connection-" + source.id)
                        .accessibilityAddTraits(selection == source.id ? .isSelected : [])
                }
            }
            .modifier(MeterCard(padding: 0))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("source-connections")
    }

    private func row(_ source: PairedSource) -> some View {
        let plan = model.paths.plan(for: source)
        let status = model.paths.state(for: source.id)
        let used = plan.paths.first { $0.id == status.active }
        let current = model.snapshot?.sourceID == source.id
        let offline = status.checkedAt != nil && used == nil
        let pending = model.pendingSourceID == source.id
        let latency = used.flatMap { status.checks[$0.id]?.milliseconds }
        let available = status.checks.values.filter { $0.status == .available }.count
        let count = status.checkedAt == nil ? plan.paths.count : available
        let routeCount = mobileText("\(count) 条可用路径", "\(count) available routes")
        let currentSnapshot = current ? model.snapshot : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "link").font(.system(size: 15)).foregroundStyle(MeterColors.token).accessibilityHidden(true)
                Text(source.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(MeterColors.title)
                    .lineLimit(1)
                Spacer(minLength: 5)
                MeterBadge(title: pending ? tr("正在切换") : offline ? tr("离线") : used != nil ? mobileText("已连接", "Connected") : tr("备用"),
                           tone: offline ? .warning : used != nil ? .success : .neutral, radius: 10, dot: true)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
            MeterDivider()
            HStack(spacing: 5) {
                Text([used?.title, latency.map { "\($0)ms" }, routeCount].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(MeterColors.secondary)
                Spacer(minLength: 2)
                if let currentSnapshot {
                    Text(currentSnapshot.receivedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(MobileStrings.locale)))
                        .foregroundStyle(MeterColors.muted)
                }
            }.font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(selection == source.id ? MeterColors.selection : .clear, in: .rect(cornerRadius: 11))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
