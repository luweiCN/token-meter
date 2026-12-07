import Charts
import SwiftUI

struct QuotaBasisTrend: View {
    private enum Cycle: String {
        case current = "本窗口"
        case previous = "上个窗口"
        case twoAgo = "2 轮前"
        case threeAgo = "3 轮前"

        var ink: Color {
            switch self {
            case .current: MeterColors.token
            case .previous: MeterColors.cost
            case .twoAgo: MeterColors.success
            case .threeAgo: MeterColors.warning
            }
        }
    }

    private struct Point: Identifiable {
        let sample: QuotaValuation.Sample
        let costMicros: Int64
        let cycle: Cycle
        let run: Int

        var percent: Double { (sample.from + sample.to) / 2 }
        var dollars: Double { Double(costMicros) / 1_000_000 }
        var series: String { "\(cycle.rawValue)/\(run)" }
        var id: String { "\(series)/\(sample.id)" }
    }

    private static let step: Double = 5
    private static let tolerance: Double = 0.000001
    private let cycles: [Cycle]
    private let cycleDates: [Cycle: String]
    private let points: [Point]
    private let isolatedSegments: [Point]
    @State private var selection: Double?
    @State private var hidden: Set<Cycle> = []

    init(basis: QuotaWindowBasis) {
        let earlier = Array(zip([Cycle.twoAgo, .threeAgo], basis.earlier ?? []))
        let periods: [(Cycle, [QuotaValuation.Sample])] = [
            (.current, basis.current.samples ?? []), (.previous, basis.previous?.samples ?? [])
        ] + earlier.map { ($0.0, $0.1.samples ?? []) }
        cycles = periods.map(\.0)
        cycleDates = Dictionary(uniqueKeysWithValues: earlier.compactMap { cycle, summary in
            guard let from = UsageDay.timestamp(summary.from), let through = UsageDay.timestamp(summary.through) else { return nil }
            let end = Calendar.current.isDate(from, inSameDayAs: through) ? MeterDate.clock(through) : MeterDate.absolute(through)
            return (cycle, "\(MeterDate.absolute(from)) – \(end)")
        })
        let runs = periods.reversed().flatMap { Self.pricedRuns($0.1, cycle: $0.0) }
        points = runs.flatMap { $0 }
        isolatedSegments = runs.filter { $0.count == 1 }.compactMap(\.first)
    }

    var body: some View {
        if points.isEmpty {
            MeterMeta("暂无已计价的完整 5% 分段")
        } else {
            let visible = points.filter { !hidden.contains($0.cycle) }
            let active = selection.flatMap { at in
                visible.min { abs($0.percent - at) < abs($1.percent - at) }.flatMap { point in
                    abs(point.percent - at) <= Self.step / 2 ? point.percent : nil
                }
            }
            let readings = active.map { at in
                cycles.compactMap { cycle in
                    visible.first { $0.cycle == cycle && $0.sample.from <= at && at < $0.sample.to }
                }
            } ?? []
            VStack(alignment: .leading, spacing: 8) {
                Text("每 5% 额度的 API 等值费用")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeterColors.title)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { legend }.fixedSize(horizontal: true, vertical: false)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), alignment: .leading)]) { legend }
                }
                chart(visible, at: active, readings: readings)
                MeterMeta("已用额度").frame(maxWidth: .infinity)
                ForEach(readings) { point in
                    reading(point)
                }
            }
        }
    }

    private var legend: some View {
        ForEach(cycles, id: \.self) { cycle in
            let hasData = points.contains { $0.cycle == cycle }
            let shown = hasData && !hidden.contains(cycle)
            Button {
                if hidden.contains(cycle) { hidden.remove(cycle) }
                else { hidden.insert(cycle) }
                selection = nil
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "minus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(cycle.ink)
                        .accessibilityHidden(true)
                    MeterMeta(cycle.rawValue)
                }
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(shown ? 1 : 0.5)
            .disabled(!hasData)
            .accessibilityAddTraits(shown ? .isSelected : [])
            .accessibilityHint([cycleDates[cycle], shown ? "隐藏曲线" : "显示曲线"].compactMap { $0 }.joined(separator: "，"))
        }
    }

    private func chart(_ visible: [Point], at active: Double?, readings: [Point]) -> some View {
        let upper = max(0.04, (points.map(\.dollars).max() ?? 0) * 1.1)
        let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
        return Chart {
            ForEach(visible) { point in
                LineMark(x: .value("已用额度", point.percent), y: .value("API 等值美元", point.dollars),
                         series: .value("分段", point.series))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(point.cycle.ink)
                    .lineStyle(stroke)
                    .accessibilityLabel(point.cycle.rawValue + " " + bounds(of: point))
                    .accessibilityValue(UsageText.dollars(point.costMicros, unknown: 0))
            }
            if let active {
                RuleMark(x: .value("所选区间", active))
                    .foregroundStyle(MeterColors.muted.opacity(0.55))
                    .accessibilityHidden(true)
            }
            ForEach(isolatedSegments.filter { !hidden.contains($0.cycle) }) { point in
                RuleMark(xStart: .value("区间起点", point.sample.from), xEnd: .value("区间终点", point.sample.to),
                         y: .value("API 等值美元", point.dollars))
                    .foregroundStyle(point.cycle.ink)
                    .lineStyle(stroke)
                    .accessibilityHidden(true)
            }
            ForEach(readings) { point in
                PointMark(x: .value("已用额度", point.percent), y: .value("API 等值美元", point.dollars))
                    .foregroundStyle(point.cycle.ink)
                    .symbolSize(42)
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: 0...100)
        .chartYScale(domain: 0...upper)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                if let dollars = value.as(Double.self) {
                    AxisValueLabel { Text("$" + dollars.formatted(.number.precision(.fractionLength(0...2)))) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: [0.0, 25.0, 50.0, 75.0, 100.0]) { value in
                if let percent = value.as(Double.self) {
                    AxisValueLabel { Text(Self.percentText(percent)) }
                }
            }
        }
        .chartXSelection(value: $selection)
        .chartPlotStyle { $0.modifier(MeterChartReveal()) }
        .frame(height: 156)
        .overlay {
            if visible.isEmpty { MeterMeta("选择周期查看曲线").allowsHitTesting(false) }
        }
        .accessibilityLabel("每消耗 5 个百分点的 API 等值费用")
        .accessibilityIdentifier("quota-window-trend")
    }

    private func reading(_ point: Point) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                MeterMeta(point.cycle.rawValue)
                MeterMeta(bounds(of: point))
                if let dates = cycleDates[point.cycle] { MeterMeta(dates) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(UsageText.dollars(point.costMicros, unknown: 0))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(point.cycle.ink)
                if let tokens = point.sample.tokens {
                    MeterMeta(UsageText.tokens(tokens) + " Token")
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func bounds(of point: Point) -> String {
        Self.percentText(point.sample.from) + "–" + Self.percentText(point.sample.to)
    }

    private static func percentText(_ percent: Double) -> String {
        (percent / 100).formatted(.percent.precision(.fractionLength(0...2)))
    }

    private static func pricedRuns(_ samples: [QuotaValuation.Sample], cycle: Cycle) -> [[Point]] {
        var runs: [[Point]] = []
        for sample in samples {
            guard abs(sample.to - sample.from - step) <= tolerance, let cost = sample.costMicros else { continue }
            if let last = runs.last?.last, abs(last.sample.to - sample.from) <= tolerance {
                runs[runs.count - 1].append(Point(sample: sample, costMicros: cost, cycle: cycle, run: runs.count - 1))
            } else {
                runs.append([Point(sample: sample, costMicros: cost, cycle: cycle, run: runs.count)])
            }
        }
        return runs
    }
}
