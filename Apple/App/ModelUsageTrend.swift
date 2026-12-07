import Charts
import SwiftUI

struct ModelTrendSpan {
    struct Slice {
        let start: Date
        let end: Date
        let range: UsageRange
    }

    let range: UsageRange
    let unit: Calendar.Component
    let yearStep: Int
    let slices: [Slice]

    init?(range: UsageRange, observed: Date) {
        let calendar = Calendar.current
        let isAll = range.from.isEmpty
        let lower: Date
        let upper: Date
        if range.hasTime {
            guard let start = UsageDay.timestamp(range.from), let end = UsageDay.timestamp(range.to) else { return nil }
            lower = start
            upper = end.addingTimeInterval(1)
        } else {
            guard let lastDay = UsageDay.date(range.to), let last = calendar.date(byAdding: .day, value: 1, to: lastDay) else { return nil }
            if isAll {
                guard let month = calendar.dateInterval(of: .month, for: lastDay),
                      let first = calendar.date(byAdding: .month, value: -11, to: month.start) else { return nil }
                lower = first
            } else {
                guard let first = UsageDay.date(range.from) else { return nil }
                lower = first
            }
            upper = range.isSingleDay ? min(last, observed.addingTimeInterval(1)) : last
        }
        guard lower < upper else { return nil }

        let duration = upper.timeIntervalSince(lower)
        let years = calendar.dateComponents([.year], from: lower, to: upper).year ?? 0
        var unit: Calendar.Component = .month
        if range.isSingleDay || duration <= 86_400 { unit = .hour }
        else if duration <= 32 * 86_400 { unit = .day }
        else if years >= 3 { unit = .year }
        let yearStep = unit == .year ? max(1, (years + 29) / 30) : 1

        var slices: [Slice] = []
        if isAll, let previousMonth = calendar.date(byAdding: .month, value: -1, to: lower) {
            slices.append(Slice(start: previousMonth, end: lower,
                                range: UsageRange(from: "", to: UsageDay.key(at: lower.addingTimeInterval(-1)))))
        }

        let exact = range.hasTime || unit == .hour
        var cursor = lower
        while cursor < upper {
            guard let interval = calendar.dateInterval(of: unit, for: cursor),
                  let boundary = calendar.date(byAdding: unit, value: yearStep - 1, to: interval.end),
                  boundary > cursor else { return nil }
            let end = min(upper, boundary)
            let lastSecond = max(cursor, end.addingTimeInterval(-1))
            let span = exact ? UsageTimeRange(start: cursor, end: lastSecond).query
                : UsageRange(from: UsageDay.key(at: cursor), to: UsageDay.key(at: lastSecond))
            slices.append(Slice(start: cursor, end: end, range: span))
            cursor = end
        }

        self.range = range
        self.unit = unit
        self.yearStep = yearStep
        self.slices = slices
    }

    var resolution: String {
        if range.from.isEmpty { return "近 12 个月及更早合计" }
        switch unit {
        case .hour: return "按小时"
        case .day: return "按日"
        case .year: return yearStep == 1 ? "按年" : "每 \(yearStep) 年"
        default: return "按月"
        }
    }

    var domain: ClosedRange<Date> {
        slices[0].start...slices[slices.count - 1].end
    }

    var ticks: [Date] {
        let step = max(1, (slices.count + 3) / 5)
        return stride(from: 0, to: slices.count, by: step).map { slices[$0].start }
    }

    func label(_ date: Date, axis: Bool = false) -> String {
        if range.from.isEmpty && date == slices.first?.start { return "更早" }
        let style = Date.FormatStyle(locale: UsageDay.displayLocale)
        switch unit {
        case .hour:
            return range.isSingleDay ? MeterDate.clock(date) : MeterDate.shortStamp(date, relativeTo: .distantPast)
        case .day:
            return date.formatted(style.month(.defaultDigits).day())
        case .year:
            return date.formatted(style.year())
        default:
            return axis ? date.formatted(style.month(.wide)) : date.formatted(style.year().month(.wide))
        }
    }
}

struct ModelUsageTrend: View {
    private struct Reading {
        let models: [ModelSelection: UsageTotals]
        let partial: Bool

        init(_ report: UsageReport) {
            models = report.agents.reduce(into: [:]) { models, row in
                let total = RankEntry(row).totals
                let merged = ModelSelection.model(ModelUsageRollup.key(row.model))
                models[.agent(row.id)] = total
                models[merged] = models[merged, default: .zero].adding(total)
            }
            partial = report.timePrecision == "partial" || report.devices.contains { ($0.partialSources ?? 0) > 0 }
        }

        func totals(for selection: ModelSelection) -> UsageTotals? {
            models[selection] ?? (partial ? nil : .zero)
        }
    }

    private struct Request: Equatable {
        let source: String
        let observation: Date
        let range: UsageRange
        let offline: Bool
        let retry: Int

        func sameScope(as other: Self) -> Bool {
            source == other.source && range == other.range
        }
    }

    private struct Point: Identifiable {
        let start: Date
        let amount: Double
        let series: Int
        var id: Date { start }
    }

    let model: MobileModel
    let snapshot: UsageSnapshot
    let span: ModelTrendSpan
    let modelSelection: ModelSelection

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var metric: UsageMetric = .tokens
    @State private var selected: Date?
    @State private var requestLoaded: Request?
    @State private var readings: [Date: Reading] = [:]
    @State private var loading = true
    @State private var issue: String?
    @State private var retry = 0

    private var request: Request {
        Request(source: snapshot.sourceID, observation: snapshot.receivedAt, range: span.range,
                offline: snapshot.offlineSince != nil, retry: retry)
    }

    private var divisor: Double { metric == .tokens ? 1 : 1_000_000 }
    private var useMillions: Bool { span.unit == .hour || span.unit == .day }

    var body: some View {
        let request = request
        let series = requestLoaded?.sameScope(as: request) == true ? points : []
        VStack(alignment: .leading, spacing: 10) {
            MeterSection(title: "用量趋势") {
                MeterChoice(title: "模型趋势口径", choices: UsageMetric.allCases, selection: $metric, label: \.label, compact: true)
            }
            MeterMeta(span.resolution).accessibilityIdentifier("model-trend-resolution")
            if series.isEmpty && (loading || request != requestLoaded) && !request.offline {
                MeterSkeleton(shape: .chart(120), label: "正在读取用量趋势")
            } else if series.isEmpty {
                MeterMeta(issue ?? (request.offline ? "连接来源后查看用量趋势" : "所选范围暂无趋势读数"))
            } else {
                let active = selectionRange(in: series)
                chart(series, active: active)
                if let active {
                    let amount = readings[active]?.totals(for: modelSelection).map { metric.display($0, singleDay: useMillions) } ?? "未读取"
                    HStack(alignment: .firstTextBaseline) {
                        MeterMeta(span.label(active))
                        Spacer(minLength: 8)
                        Text(amount)
                            .font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(metric.ink)
                            .modifier(MeterNumberMotion(value: amount))
                            .accessibilityIdentifier("model-trend-value")
                    }
                    .accessibilityElement(children: .contain)
                }
                if readings.values.contains(where: \.partial) || issue != nil {
                    MeterMeta("部分时段缺少明细", icon: "info.circle")
                }
            }
            if issue != nil && !request.offline {
                Button("重试读取趋势", systemImage: "arrow.clockwise") { retry += 1 }
                    .modifier(MeterAction(.link))
            }
        }
        .modifier(MeterCard())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("model-usage-trend")
        .task(id: request) { await load(request) }
        .onChange(of: modelSelection) { _, _ in selected = nil }
    }

    private var points: [Point] {
        var series = 0
        return span.slices.compactMap { slice in
            guard let totals = readings[slice.start]?.totals(for: modelSelection), let value = metric.value(totals) else {
                series += 1
                return nil
            }
            return Point(start: slice.start, amount: Double(value) / divisor, series: series)
        }
    }

    private func selectionRange(in points: [Point]) -> Date? {
        if let selected {
            return span.slices.last { $0.start <= selected }?.start ?? span.slices.first?.start
        }
        return points.last(where: { $0.amount > 0 })?.start ?? points.last?.start
    }

    private func chart(_ points: [Point], active: Date?) -> some View {
        let upper = max(metric == .tokens ? 1 : 0.01, (points.map(\.amount).max() ?? 0) * 1.1)
        return Chart(points) { point in
            LineMark(x: .value("时间", point.start), y: .value(metric.label, point.amount), series: .value("读数区间", point.series))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(metric.ink)
            PointMark(x: .value("时间", point.start), y: .value(metric.label, point.amount))
                .symbolSize(point.start == active ? 44 : 17)
                .foregroundStyle(metric.ink)
                .accessibilityLabel(span.label(point.start))
                .accessibilityValue(readings[point.start]?.totals(for: modelSelection).map { metric.display($0, singleDay: useMillions) } ?? "未读取")
        }
        .chartXScale(domain: span.domain, range: .plotDimension(startPadding: 3, endPadding: 3))
        .chartYScale(domain: 0...upper)
        .chartXSelection(value: $selected)
        .chartPlotStyle { $0.modifier(MeterChartReveal()) }
        .chartXAxis {
            AxisMarks(values: span.ticks) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) { Text(span.label(date, axis: true)).foregroundStyle(MeterColors.muted) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(MeterColors.line)
                AxisValueLabel {
                    if let amount = value.as(Double.self), amount >= 0, amount < Double(Int64.max) {
                        Text(metric == .tokens ? UsageText.tokens(Int64(amount), singleDay: useMillions)
                             : amount.formatted(.number.precision(.fractionLength(0...2))))
                            .foregroundStyle(MeterColors.muted)
                    }
                }
            }
        }
        .frame(height: 154)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.58), value: metric)
        .id(modelSelection)
        .accessibilityLabel("\(metric.label)趋势，\(span.resolution)")
        .accessibilityIdentifier("model-trend-chart")
    }

    private func load(_ request: Request) async {
        let retaining = requestLoaded?.sameScope(as: request) == true
        if request.offline && retaining {
            requestLoaded = request
            loading = false
            issue = nil
            return
        }
        requestLoaded = request
        if !retaining {
            readings = [:]
            selected = nil
        }
        issue = nil
        loading = !request.offline
        guard !request.offline else { return }
        defer { if !Task.isCancelled && requestLoaded == request { loading = false } }
        var loaded: [Date: Reading] = [:]
        do {
            let batchSize = 9
            for index in stride(from: 0, to: span.slices.count, by: batchSize) {
                let batch = span.slices[index..<min(index + batchSize, span.slices.count)]
                let values = try await model.usage(source: request.source, ranges: batch.map(\.range))
                try Task.checkCancellation()
                guard requestLoaded == request else { return }
                for (slice, report) in zip(batch, values) { loaded[slice.start] = Reading(report) }
            }
        } catch is CancellationError {
            return
        } catch MobileModel.DeviceReadingError.unsupportedTime {
            if !Task.isCancelled && requestLoaded == request { issue = "来源暂未提供时段明细" }
        } catch {
            if !Task.isCancelled && requestLoaded == request { issue = "暂时无法读取用量趋势" }
        }
        if !Task.isCancelled && requestLoaded == request {
            if retaining && issue != nil {
                readings.merge(loaded) { _, latest in latest }
            } else {
                readings = loaded
            }
        }
    }
}
