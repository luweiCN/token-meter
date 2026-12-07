import Charts
import SwiftUI

struct UsageReportPage: View {
    let model: MobileModel
    let layout: MobileLayout
    let period: UsageReportPeriod

    @Environment(\.colorScheme) private var scheme
    @State private var sharedReport: SharedReport?
    @State private var shareFailed = false

    var body: some View {
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if period == .weekly, let report = model.insights {
                content(UsageComparison(period: period, current: report.week, report: report.weeklyReport,
                                        previous: report.previousWeek, previousTotals: report.previousTotals,
                                        dailyReadings: model.activityDays))
            } else if period == .monthly, let snapshot = model.snapshot, let ranges = period.ranges(through: snapshot.day) {
                UsageReadingContent(model: model, snapshot: snapshot, range: ranges.current, showTrendPlaceholder: true) { current, _, _ in
                    UsageReadingContent(model: model, snapshot: snapshot, range: ranges.previous, showTrendPlaceholder: true) { previous, _, _ in
                        content(UsageComparison(period: period, current: ranges.current, report: current,
                                                previous: ranges.previous, previousTotals: UsageTotals(previous),
                                                dailyReadings: model.activityDays))
                    }
                }
            } else if model.awaitsFirstReading || (period == .weekly && model.snapshot?.offlineSince == nil &&
                       model.snapshot != nil && model.insightIssue == nil) {
                MeterSkeleton(shape: .summary, label: "正在读取\(period.title)")
                MeterSkeleton(shape: .chart(104))
                MeterSkeleton(shape: .rows(4))
            } else {
                MeterNotice(title: "暂无\(period.title)", message: model.insightIssue ?? "连接来源后读取用量。") {
                    if period == .weekly && model.snapshot?.offlineSince == nil && model.snapshot != nil {
                        Button("重试", systemImage: "arrow.clockwise") { Task { await model.loadInsights() } }
                            .modifier(MeterAction(.secondary))
                    }
                }
            }
        }
        .refreshable { await model.refresh() }
        .sheet(item: $sharedReport) { report in
            UsageReportShare(image: report.image)
        }
        .alert("无法生成报表图片", isPresented: $shareFailed) {
            Button("好", role: .cancel) { }
        }
    }

    private func content(_ comparison: UsageComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MeterSection(title: period.title) {
                Button("分享\(period.title)", systemImage: "square.and.arrow.up") {
                    if let image = UsageReportImage(comparison: comparison, scheme: scheme).render() {
                        sharedReport = SharedReport(image: image)
                    } else {
                        shareFailed = true
                    }
                }
                .modifier(MeterAction(.link))
                .accessibilityIdentifier("share-usage-report")
            }
            UsageReportBody(comparison: comparison)
        }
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
            VStack(alignment: .leading, spacing: 12) {
                MeterSection("每日用量走势")
                chart(.tokens, days: days, readings: readings)
                MeterDivider()
                chart(.cost, days: days, readings: readings)
            }
            .modifier(MeterCard())
            .accessibilityIdentifier("usage-report-charts")
        }
    }

    private func chart(_ metric: UsageMetric, days: [String], readings: [String: UsageTotals]) -> some View {
        let marks = days.compactMap { day in readings[day].flatMap(metric.value).map { (day: day, amount: $0) } }
        let divisor: Double = metric == .tokens ? 1 : 1_000_000
        let step = max(1, (days.count + 5) / 6)
        let labels = days.indices.filter { $0 % step == 0 }.map { days[$0] }
        return VStack(alignment: .leading, spacing: 6) {
            Text(metric.label).font(.subheadline.weight(.semibold)).foregroundStyle(metric.ink)
            Chart(marks, id: \.day) { item in
                BarMark(x: .value("日期", item.day), y: .value(metric.label, Double(item.amount) / divisor), width: .ratio(0.62))
                    .cornerRadius(3)
                    .foregroundStyle(metric.ink)
                    .accessibilityLabel(UsageDay.display(item.day))
                    .accessibilityValue(readings[item.day].map { metric.display($0, singleDay: true) } ?? "")
            }
            .chartXScale(domain: days)
            .chartPlotStyle { $0.modifier(MeterChartReveal()) }
            .chartXAxis {
                AxisMarks(values: labels) { value in
                    AxisValueLabel {
                        if let key = value.as(String.self), let date = UsageDay.date(key) {
                            Text(date.formatted(.dateTime.day().locale(UsageDay.displayLocale)))
                                .foregroundStyle(MeterColors.muted)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(MeterColors.line)
                    AxisValueLabel {
                        if let amount = value.as(Double.self), amount >= 0, amount < Double(Int64.max) {
                            Text(metric == .tokens ? UsageText.tokens(Int64(amount), singleDay: true)
                                 : amount.formatted(.number.precision(.fractionLength(0...1))))
                                .foregroundStyle(MeterColors.muted)
                        }
                    }
                }
            }
            .frame(height: 102)
            .accessibilityLabel("每日\(metric.label)")
        }
    }
}

private struct UsageReportAnalysis: View {
    let comparison: UsageComparison

    var body: some View {
        let readings = comparison.dailyReadings.filter { (comparison.current.from...comparison.current.to).contains($0.day) }
        let totals = comparison.currentTotals
        let modelTotals = ModelUsageRollup.entries(comparison.report.agents)
        let cached = comparison.report.agents.reduce(0.0) { $0 + Double($1.cacheRead) }
        if totals.tokens > 0 || totals.costMicros > 0 {
            VStack(alignment: .leading, spacing: 10) {
                MeterSection("用量分析")
                if let start = UsageDay.date(comparison.current.from), let end = UsageDay.date(comparison.current.to),
                   let offset = Calendar.current.dateComponents([.day], from: start, to: end).day, offset >= 0 {
                    let days = offset + 1
                    if days > 1 && totals.unknownTokens == 0 {
                        fact("日均 Token", UsageText.tokens(totals.tokens / Int64(days), singleDay: true), icon: "calendar")
                    }
                    if days > 1, readings.count == days, readings.allSatisfy({ $0.totals.unknownTokens == 0 }),
                       let peak = readings.max(by: { $0.totals.tokens < $1.totals.tokens }), peak.totals.tokens > 0 {
                        fact("用量最高的一天", UsageDay.display(peak.day) + " · " + UsageText.tokens(peak.totals.tokens, singleDay: true), icon: "chart.line.uptrend.xyaxis")
                    }
                }
                if totals.unknownTokens == 0, totals.tokens > 0,
                   let leader = modelTotals.first, leader.id != ModelNameNormalizer.unknown,
                   leader.totals.tokens > 0 {
                    let share = Double(leader.totals.tokens) / Double(totals.tokens)
                    fact("用量最多的模型", leader.name + " · " + share.formatted(.percent.precision(.fractionLength(0...1))), icon: "cpu")
                }
                if cached > 0, totals.tokens > 0, totals.unknownTokens == 0 {
                    let share = (cached / Double(totals.tokens)).formatted(.percent.precision(.fractionLength(0...1)))
                    fact("缓存读取占总 Token", share, icon: "arrow.clockwise")
                }
            }
            .modifier(MeterCard())
            .accessibilityIdentifier("usage-report-analysis")
        }
    }

    private func fact(_ title: String, _ value: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            MeterMeta(title, icon: icon)
            Spacer(minLength: 4)
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct UsageReportBody: View {
    let comparison: UsageComparison

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            totals
            UsageReportCharts(comparison: comparison)
            UsageReportAnalysis(comparison: comparison)
            MeterSection("主要设备")
            UsageRanking(entries: comparison.report.devices.map(RankEntry.init), metric: .tokens,
                         limit: 5, singleDay: comparison.current.isSingleDay)
            MeterSection("主要模型")
            UsageRanking(entries: ModelUsageRollup.entries(comparison.report.agents), metric: .tokens,
                         limit: 5, singleDay: comparison.current.isSingleDay)
        }
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 11) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    interval(comparison.period.currentTitle, range: comparison.current)
                    Spacer(minLength: 0)
                    interval(comparison.period.previousTitle, range: comparison.previous)
                }
                VStack(alignment: .leading, spacing: 8) {
                    interval(comparison.period.currentTitle, range: comparison.current)
                    interval(comparison.period.previousTitle, range: comparison.previous)
                }
            }
            ForEach(UsageMetric.allCases, id: \.self) { metric in
                MeterDivider()
                MeterValue(label: metric.label, value: metric.display(comparison.currentTotals, singleDay: comparison.current.isSingleDay),
                           color: metric.ink, font: .system(.title3, design: .monospaced, weight: .semibold))
                let previous = metric.display(comparison.previousTotals, singleDay: comparison.previous.isSingleDay)
                let change = comparison.change(cost: metric == .cost).map { " · \($0)" } ?? ""
                MeterMeta("\(comparison.period.previousTitle) \(previous)\(change)")
            }
        }
        .modifier(MeterCard(hero: true))
        .accessibilityIdentifier("usage-report-totals")
    }

    private func interval(_ title: String, range: UsageRange) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MeterMeta(title)
            Text(range.title).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
        }
        .fixedSize(horizontal: true, vertical: false)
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
        .environment(\.dynamicTypeSize, .large))
        renderer.scale = 2.5
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
