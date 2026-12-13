import Charts
import SwiftUI

struct UsageReportPage: View {
    let model: MobileModel
    let layout: MobileLayout
    let period: UsageReportPeriod

    @Environment(\.colorScheme) private var scheme
    @State private var sharedReport: SharedReport?
    @State private var shareFailed = false
    @State private var completed: Date?
    @State private var monthlyFailed = false

    private var comparison: UsageComparison? {
        if period == .weekly, let report = model.insights {
            return UsageComparison(period: period, current: report.week, report: report.weeklyReport,
                                   previous: report.previousWeek, previousTotals: report.previousTotals, dailyReadings: dailyReadings)
        }
        guard period == .monthly, let snapshot = model.snapshot, let ranges = period.ranges(through: snapshot.day),
              let current = model.deviceReading(source: snapshot.sourceID, device: "", range: ranges.current) else { return nil }
        let previous = model.deviceReading(source: snapshot.sourceID, device: "", range: ranges.previous)
        let sameRead = previous?.refreshedAt == current.refreshedAt
        return UsageComparison(period: period, current: ranges.current, report: current.report,
                               previous: ranges.previous, previousTotals: sameRead ? previous.map { UsageTotals($0.report) } : nil,
                               dailyReadings: dailyReadings)
    }

    private var dailyReadings: [UsageDayReading] {
        guard let snapshot = model.snapshot else { return model.activityDays }
        return DailyUsage.readings(for: snapshot, history: model.activityDays).map { UsageDayReading(day: $0.key, totals: $0.value) }
    }

    var body: some View {
        MeterScroll(layout: layout, spacing: 10) {
            SourceNotice(model: model)
            if let comparison {
                if period == .monthly, let snapshot = model.snapshot, snapshot.offlineSince == nil,
                   let reading = model.deviceReading(source: snapshot.sourceID, device: "", range: comparison.current),
                   reading.refreshedAt != snapshot.receivedAt {
                    MeterMeta(tr("缓存读数"), icon: "clock")
                }
                UsageReportBody(comparison: comparison)

                Label(period == .monthly ? mobileText("点击右上角「分享月报」可保存或发送高清长图", "Share the monthly report as an image")
                      : mobileText("点击右上角「分享周报」可保存或发送高清长图", "Share the weekly report as an image"), systemImage: "photo")
                    .font(.system(size: 10)).foregroundStyle(MeterColors.secondary)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading).modifier(MeterInset())
            } else if model.awaitsFirstReading ||
                        (period == .weekly && model.snapshot?.offlineSince == nil && model.snapshot != nil && model.insightIssue == nil) ||
                        (period == .monthly && model.snapshot?.offlineSince == nil && model.snapshot?.receivedAt != completed) {
                MeterSkeleton(shape: .summary, label: tr("正在读取报表"))
                MeterSkeleton(shape: .chart(104))
                MeterSkeleton(shape: .rows(4))
            } else {
                MeterNotice(tr("暂无报表"), model.insightIssue ?? tr("连接来源后读取用量。"))
            }
            if period == .monthly && monthlyFailed {
                MeterNotice(title: tr("暂时无法读取完整月报"), message: tr("请检查来源设备是否在线。"), tone: .warning) {
                    Button(tr("重试"), systemImage: "arrow.clockwise") { Task { await loadMonthly() } }
                        .modifier(MeterAction(.secondary))
                }
            }
        }
        .task(id: model.snapshot?.receivedAt) { await loadMonthly() }
        .toolbar {
            if let comparison {
                ToolbarItem(placement: .topBarTrailing) {
                    if #available(iOS 26, *) {
                        shareButton(comparison, nativeGlass: true)
                            .buttonStyle(.glassProminent)
                            .tint(MeterColors.primary)
                    } else {
                        shareButton(comparison, nativeGlass: false)
                            .buttonStyle(MeterGlassButtonStyle())
                    }
                }
            }
        }
        .refreshable { await model.refresh() }
        .sheet(item: $sharedReport) { report in
            UsageReportShare(image: report.image)
        }
        .alert(tr("无法生成报表图片"), isPresented: $shareFailed) {
            Button(tr("好"), role: .cancel) { }
        }
    }

    private func shareButton(_ comparison: UsageComparison, nativeGlass: Bool) -> some View {
        let title = period == .monthly ? mobileText("分享月报", "Share Month") : mobileText("分享周报", "Share Week")
        return Button {
            if let image = UsageReportImage(comparison: comparison, scheme: scheme).render() {
                sharedReport = SharedReport(image: image)
            } else { shareFailed = true }
        } label: {
            let content = HStack(spacing: 6) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 18, weight: .medium))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(MeterColors.onPrimary)
            .fixedSize(horizontal: true, vertical: false)
            if nativeGlass {
                content
            } else {
                content
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(MeterColors.primary, in: .capsule)
                    .contentShape(Capsule())
            }
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("share-usage-report")
    }

    private func loadMonthly() async {
        guard period == .monthly, let snapshot = model.snapshot, snapshot.offlineSince == nil,
              let ranges = period.ranges(through: snapshot.day) else { return }
        monthlyFailed = false
        async let current = readMonth(snapshot, range: ranges.current)
        async let previous = readMonth(snapshot, range: ranges.previous)
        let (hasCurrent, hasPrevious) = await (current, previous)
        guard !Task.isCancelled, model.snapshot?.receivedAt == snapshot.receivedAt else { return }
        completed = snapshot.receivedAt
        monthlyFailed = !hasCurrent || !hasPrevious
    }

    private func readMonth(_ snapshot: UsageSnapshot, range: UsageRange) async -> Bool {
        (try? await model.refreshDeviceReading(snapshot: snapshot, device: "", range: range)) != nil
    }
}

private struct SharedReport: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct UsageReportShare: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct UsageReportCharts: View {
    let comparison: UsageComparison

    var body: some View {
        if let start = UsageDay.date(comparison.current.from), let end = UsageDay.date(comparison.current.to) {
            let calendar = Calendar.current
            let days = (0...max(0, calendar.dateComponents([.day], from: start, to: end).day ?? 0)).compactMap {
                calendar.date(byAdding: .day, value: $0, to: start).map { UsageDay.key(at: $0) }
            }
            let readings = comparison.dailyReadings.reduce(into: [String: UsageTotals]()) { $0[$1.day] = $1.totals }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(mobileText("每日 Token 与费用走势", "Daily Tokens & Cost"))
                        .font(.system(size: 12, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    MeterDot(ink: MeterColors.token, size: 5)
                    Text("Token")
                    MeterDot(ink: MeterColors.cost, size: 5)
                    Text(tr("费用"))
                }.font(.system(size: 9)).foregroundStyle(MeterColors.secondary)
                chart(days: days, readings: readings)
                    .padding(9).modifier(MeterInset(radius: 9, fill: MeterColors.sidebar, outlined: true))
            }
            .modifier(MeterCard())
            .accessibilityIdentifier("usage-report-charts")
        }
    }

    private func chart(days: [String], readings: [String: UsageTotals]) -> some View {
        let activeReadings = days.compactMap { readings[$0] }
        let tokenMax = max(1, activeReadings.map { Double($0.tokens) }.max() ?? 1)
        let costMax = max(1, activeReadings.map { Double($0.costMicros) }.max() ?? 1)
        let peak = days.max { (readings[$0]?.tokens ?? 0) < (readings[$1]?.tokens ?? 0) }
        let step = days.count <= 10 ? 1 : max(1, (days.count + 5) / 6)
        let labels = days.indices.filter { $0 % step == 0 }.map { days[$0] }
        let slots = days.enumerated().reduce(into: [String: Int]()) { slots, entry in
            if let totals = readings[entry.element], UsageMetric.cost.value(totals) != nil {
                let previous = entry.offset > 0 ? slots[days[entry.offset - 1]] : nil
                slots[entry.element] = previous ?? entry.offset
            }
        }
        return Chart {
            ForEach(days, id: \.self) { day in
                if let totals = readings[day], let tokens = UsageMetric.tokens.value(totals) {
                    BarMark(x: .value(tr("日期"), day), y: .value("Token", Double(tokens) / tokenMax), width: .ratio(0.63))
                        .cornerRadius(4)
                        .foregroundStyle(day == peak ? MeterColors.token : MeterColors.tokenBar)
                        .accessibilityLabel(UsageDay.display(day))
                        .accessibilityValue(UsageMetric.tokens.display(totals, singleDay: true))
                }
            }
            ForEach(days, id: \.self) { day in
                if let totals = readings[day], let slot = slots[day], let cost = UsageMetric.cost.value(totals) {
                    let x = PlottableValue.value(tr("日期"), day)
                    let y = PlottableValue.value(tr("费用"), Double(cost) / costMax)
                    LineMark(x: x, y: y, series: .value(tr("分段"), slot))
                        .foregroundStyle(MeterColors.cost)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                        .zIndex(1)
                        .accessibilityHidden(true)
                    PointMark(x: x, y: y)
                        .foregroundStyle(MeterColors.cost)
                        .symbolSize(18)
                        .zIndex(2)
                        .accessibilityLabel(UsageDay.display(day))
                        .accessibilityValue(UsageMetric.cost.display(totals))
                }
            }
        }
        .chartXScale(domain: days)
        .chartYScale(domain: 0...1.1)
        .chartPlotStyle { $0.modifier(MeterChartReveal()) }
        .chartXAxis {
            AxisMarks(values: labels) { value in
                AxisValueLabel {
                    if let key = value.as(String.self) {
                        Text(String(key.suffix(2))).font(.system(size: 8, weight: key == peak ? .bold : .medium, design: .monospaced))
                            .foregroundStyle(key == peak ? MeterColors.token : MeterColors.muted)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0.0, 0.5, 1.0]) {
                AxisGridLine().foregroundStyle(MeterColors.line)
            }
        }
        .frame(height: 125)
    }
}

private struct UsageReportAnalysis: View {
    let comparison: UsageComparison

    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let readings = comparison.dailyReadings.filter { (comparison.current.from...comparison.current.to).contains($0.day) }
        let totals = comparison.currentTotals
        let peak = readings.max(by: { $0.totals.tokens < $1.totals.tokens })
        let leader = ModelUsageRollup.entries(comparison.report.agents).first
        let cached = comparison.report.agents.reduce(0.0) { $0 + Double($1.cacheRead) }
        let duration = UsageDay.date(comparison.current.from).flatMap { start in
            UsageDay.date(comparison.current.to).flatMap { end in Calendar.current.dateComponents([.day], from: start, to: end).day }
        }.map { $0 + 1 } ?? 0
        let known = totals.unknownTokens == 0 && totals.tokens > 0
        let covered = known && comparison.report.agents.reduce(0.0) { $0 + Double($1.tokens) } <= Double(totals.tokens)
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(1)).locale(MobileStrings.locale)
        if totals.tokens > 0 || totals.costMicros > 0 {
            VStack(alignment: .leading, spacing: 7) {
                Text(tr("用量分析")).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MeterColors.secondary).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: type.isAccessibilitySize ? 1 : 2), spacing: 7) {
                    fact(mobileText("日均用量", "Daily Average"),
                         known && duration > 0 ? UsageText.tokens(totals.tokens / Int64(duration), singleDay: true) : "—",
                         subtitle: duration > 0 && totals.unknownCost == 0
                            ? UsageText.estimate(totals.costMicros / Int64(duration)) + mobileText(" / 天", " / day") : nil,
                         ink: MeterColors.token)
                    let reliablePeak = readings.count == duration && readings.allSatisfy { $0.totals.unknownTokens == 0 }
                        && (peak?.totals.tokens ?? 0) > 0 ? peak : nil
                    fact(mobileText("峰值日", "Peak Day"), reliablePeak.map { UsageDay.display($0.day) } ?? "—",
                         subtitle: reliablePeak.map { row in
                             [UsageText.tokens(row.totals.tokens), UsageDay.date(row.day)?.formatted(.dateTime.weekday(.abbreviated).locale(MobileStrings.locale))]
                                 .compactMap { $0 }.joined(separator: " · ")
                         }, ink: MeterColors.danger)
                    fact(mobileText("主力模型", "Top Model"), leader?.name ?? "—",
                         subtitle: covered ? leader.map { mobileText("占比 ", "Share ") + (Double($0.totals.tokens) / Double(totals.tokens)).formatted(percent) } : nil,
                         ink: MeterColors.text)
                    fact(mobileText("缓存读取占比", "Cache Read Share"), covered ? (cached / Double(totals.tokens)).formatted(percent) : "—",
                         subtitle: mobileText("占总 Token", "Of all tokens"), ink: MeterColors.success)
                }
            }
            .accessibilityIdentifier("usage-report-analysis")
        }
    }

    private func fact(_ title: String, _ value: String, subtitle: String?, ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
            MeterFigure(value: value, ink: ink, size: 17)
            Text(subtitle ?? "—").font(.system(size: 10)).foregroundStyle(MeterColors.secondary)
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .modifier(MeterCard(padding: 12, radius: 13))
    }

}

private struct UsageReportBody: View {
    let comparison: UsageComparison
    @State private var showsComparison = false
    @Environment(\.meterStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            totals
            UsageReportCharts(comparison: comparison)
            UsageReportAnalysis(comparison: comparison)
            ReportRanking(entries: ModelUsageRollup.entries(comparison.report.agents), total: comparison.report.tokens, limit: 5,
                          title: tr("主要模型"))
            if comparison.report.devices.count > 1 {
                ReportRanking(entries: comparison.report.devices.map(RankEntry.init), total: comparison.report.tokens, limit: 5,
                              title: tr("主要设备"))
            }
        }
    }

    private var totals: some View {
        let values = comparison.currentTotals
        let activeDays = comparison.dailyReadings.filter {
            (comparison.current.from...comparison.current.to).contains($0.day) && $0.totals.tokens > 0
        }.count
        let start = UsageDay.date(comparison.current.from)
        let month = start?.formatted(.dateTime.year().month(.wide).locale(MobileStrings.locale))
        let interval = [comparison.period == .monthly ? month : comparison.period.currentTitle, comparison.current.title]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Text(interval).font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                    .lineLimit(1).minimumScaleFactor(0.65)
                Spacer(minLength: 4)
                if let previous = comparison.previousTotals {
                    let change = comparison.change(cost: false)
                    let badge = MeterBadge(title: change.map {
                        mobileText($0 + (comparison.period == .monthly ? " 较上月" : " 较上周"),
                                   $0 + (comparison.period == .monthly ? " vs last month" : " vs last week"))
                    } ?? comparison.period.previousTitle, tone: change?.hasPrefix("+") == true ? .success : .neutral)
                    if staticRendering { badge }
                    else {
                        Button { showsComparison = true } label: { badge }
                            .buttonStyle(.plain)
                            .accessibilityHint(mobileText("查看上个周期的 Token 与费用", "View previous period tokens and cost"))
                            .popover(isPresented: $showsComparison) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(comparison.period.previousTitle).font(.headline)
                                    MeterMeta(comparison.previous.title)
                                    MeterFigure(value: UsageMetric.tokens.display(previous), ink: MeterColors.token, size: 17)
                                    HStack(spacing: 5) {
                                        MeterFigure(value: UsageMetric.cost.display(previous), ink: MeterColors.cost, size: 15)
                                        MeterAPIBadge()
                                        if let change = comparison.change(cost: true) { MeterMeta(change) }
                                    }
                                }.padding(16).presentationCompactAdaptation(.popover)
                            }
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                MeterFigure(value: UsageMetric.tokens.display(values, singleDay: comparison.current.isSingleDay, includesUnit: false), ink: MeterColors.token, size: 30)
                Text("Tokens").font(.system(size: 12)).foregroundStyle(MeterColors.muted)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    costLine(values)
                    Spacer(minLength: 4)
                    periodActivity(activeDays)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) { costLine(values) }
                    periodActivity(activeDays)
                }
            }
        }
        .modifier(MeterCard(padding: 14))
        .accessibilityIdentifier("usage-report-totals")
    }

    @ViewBuilder
    private func costLine(_ values: UsageTotals) -> some View {
        MeterFigure(value: UsageMetric.cost.display(values), ink: MeterColors.cost, size: 18)
        MeterAPIBadge()
        if values.unknownCost > 0 { MeterBadge(title: UsageText.unpriced(values.unknownCost), tone: .warning) }
    }

    private func periodActivity(_ active: Int) -> some View {
        Text(mobileText("活跃 \(active) 天 · \(comparison.report.devices.count) 台设备",
                        "\(active) active days · \(comparison.report.devices.count) devices"))
            .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1)
    }
}

struct ReportRanking: View {
    let entries: [RankEntry]
    let total: Int64
    let limit: Int?
    var title: String? = nil
    var open: ((String) -> Void)? = nil

    var body: some View {
        let rows = entries.sorted { $0.totals.tokens == $1.totals.tokens ? $0.id < $1.id : $0.totals.tokens > $1.totals.tokens }
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack {
                    Text(title).font(.system(size: 13, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Text(rows.first?.symbol == nil ? mobileText("\(rows.count) 个模型", "\(rows.count) models")
                         : mobileText("\(rows.count) 台设备", "\(rows.count) devices"))
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                }
            }
            if rows.isEmpty { MeterMeta(tr("暂无用量记录")) }
            ForEach(rows.prefix(limit ?? rows.count)) { entry in
                if entry.id != rows.first?.id { MeterDivider() }
                if let open {
                    Button { open(entry.id) } label: { row(entry) }
                        .buttonStyle(MeterCardPressStyle())
                        .accessibilityIdentifier("usage-rank-" + entry.id)
                } else { row(entry) }
            }
        }
        .modifier(MeterCard(padding: 13, radius: 14))
    }

    private func row(_ entry: RankEntry) -> some View {
        let share = total > 0 && entry.totals.unknownTokens == 0 ? Double(entry.totals.tokens) / Double(total) : nil
        let percent = share?.formatted(.percent.precision(.fractionLength(1)))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 6) {
                if let symbol = entry.symbol {
                    Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(MeterColors.secondary).accessibilityHidden(true)
                } else {
                    MeterDot(ink: ModelUsageRollup.vendor(ModelUsageRollup.key(entry.name))?.indicator ?? MeterColors.muted)
                        .padding(.top, 4)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name).font(.system(size: 12, weight: .semibold, design: entry.symbol == nil ? .monospaced : .default))
                        .foregroundStyle(MeterColors.title).lineLimit(1).truncationMode(.middle)
                    if entry.symbol == nil {
                        HStack(spacing: 4) {
                            if let hit = entry.cacheHit {
                                Text(mobileText("缓存命中 " + hit, "Cache hit " + hit)).foregroundStyle(MeterColors.success)
                            }
                            if let percent { Text(mobileText("占比 " + percent, percent + " share")).foregroundStyle(MeterColors.muted) }
                        }.font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                Spacer(minLength: 3)
                let values = entry.symbol == nil ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 3)) : AnyLayout(HStackLayout(spacing: 6))
                values {
                    MeterFigure(value: UsageMetric.tokens.display(entry.totals, includesUnit: false), ink: MeterColors.token, size: 11)
                    MeterFigure(value: UsageMetric.cost.display(entry.totals), ink: MeterColors.cost, size: 10)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            if entry.symbol != nil, let share, let percent {
                UsageShareBar(share: share, ink: MeterColors.token, height: 5)
                let meta = [entry.cacheHit.map { mobileText("缓存命中 " + $0, "Cache hit " + $0) },
                            mobileText("占比 " + percent, percent + " share")].compactMap { $0 }.joined(separator: " · ")
                Text(meta).font(.system(size: 9)).foregroundStyle(MeterColors.muted)
            }
            if entry.totals.unknownCost > 0 { MeterBadge(title: UsageText.unpriced(entry.totals.unknownCost), tone: .warning) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private enum UsageReportLogo {
    static let image: Image = {
        if let url = Bundle.main.url(forResource: "TokenMeter", withExtension: "png"),
           let logo = UIImage(contentsOfFile: url.path) {
            return Image(uiImage: logo)
        }
        return Image(systemName: "waveform.path.ecg.rectangle")
    }()
}

private struct UsageReportImage {
    let comparison: UsageComparison
    let scheme: ColorScheme

    @MainActor
    func render() -> UIImage? {
        let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                UsageReportLogo.image.resizable().scaledToFit().frame(width: 36, height: 36)
                    .clipShape(.rect(cornerRadius: 8))
                Text("TokenMeter").font(.headline.weight(.bold))
                Spacer()
                Text(comparison.period.title).font(.title3.weight(.semibold))
            }
            UsageReportBody(comparison: comparison)
        }
        .padding(22)
        .frame(width: 432)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(MeterColors.title)
        .background(MeterColors.canvas)
        .environment(\.meterStaticRendering, true)
        .environment(\.colorScheme, scheme)
        .environment(\.locale, MobileStrings.locale)
        .environment(\.dynamicTypeSize, .large))
        renderer.scale = 2.5
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
