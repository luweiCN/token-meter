import Charts
import SwiftUI

struct QuotaBasisTrend: View {
    private enum Cycle: Int {
        case current, previous, earlier, oldest

        var ink: Color {
            switch self {
            case .current: MeterColors.token
            case .previous: MeterColors.cost
            case .earlier: MeterColors.success
            case .oldest: MeterColors.muted
            }
        }

        var stroke: StrokeStyle {
            StrokeStyle(lineWidth: self == .current ? 2.3 : self == .previous ? 1.6 : 1.4, lineCap: .round, lineJoin: .round)
        }

        var lineInk: Color {
            self == .oldest ? Color(red: 100/255, green: 116/255, blue: 139/255) : ink
        }
    }

    private struct Point: Identifiable {
        let sample: QuotaValuation.Sample
        let costMicros: Int64
        let cycle: Cycle
        let run: Int

        var percent: Double { (sample.from + sample.to) / 2 }
        var dollars: Double { Double(costMicros) / 1_000_000 * (100 / (sample.to - sample.from)) }
        var apportioned: Bool { sample.isApportionedReference }
        var series: String { "\(cycle.rawValue)/\(run)" }
        var id: String { "\(series)/\(sample.id)" }
    }

    private static let step = QuotaValuation.Sample.percentageStep
    private static let tolerance = QuotaValuation.Sample.tolerance
    private let cycles: [Cycle]
    private let progress: Double?
    private let previousIsAdjacent: Bool
    private let cycleDates: [Cycle: (last: Date, range: String)]
    private let points: [Point]
    var roundCount: Int { cycles.count }
    private let isolatedSegments: [Point]
    @State private var selection: Double?
    @State private var hidden: Set<Cycle> = []
    @Environment(\.colorScheme) private var scheme

    private var axisTitle: String { mobileText("整窗推算美元", "Full-window estimate (USD)") }
    private var referenceLabel: String { mobileText("分摊 · 仅供参考", "Apportioned · reference only") }

    init(basis: QuotaWindowBasis, progress: Double?, previousIsAdjacent: Bool) {
        self.progress = progress
        self.previousIsAdjacent = previousIsAdjacent
        let earlier = Array(zip([Cycle.earlier, .oldest], basis.earlier ?? []))
        let periods: [(Cycle, [QuotaValuation.Sample])] = [
            (.current, basis.current.samples ?? []), (.previous, basis.previous?.samples ?? [])
        ] + earlier.map { ($0.0, $0.1.samples ?? []) }
        var dates: [Cycle: (last: Date, range: String)] = [:]
        if let reading = basis.previous?.readings.last, let last = UsageDay.timestamp(reading.at) {
            dates[.previous] = (last, MeterDate.cardStamp(last, now: .now))
        }
        for (cycle, summary) in earlier {
            guard let from = UsageDay.timestamp(summary.from), let through = UsageDay.timestamp(summary.through) else { continue }
            let end = Calendar.current.isDate(from, inSameDayAs: through) ? MeterDate.clock(through) : MeterDate.cardStamp(through, now: .now)
            dates[cycle] = (through, "\(MeterDate.cardStamp(from, now: .now)) – \(end)")
        }
        cycleDates = dates
        let runs = periods.reversed().flatMap { Self.pricedRuns($0.1, cycle: $0.0) }
        cycles = periods.map(\.0).filter { cycle in runs.contains { $0.first?.cycle == cycle } }
        points = runs.flatMap { $0 }
        isolatedSegments = runs.filter { $0.count == 1 }.compactMap(\.first).filter { !$0.apportioned }
    }

    private func title(_ cycle: Cycle) -> String {
        if cycle == .current { return mobileText("本轮", "Current") }
        if cycle == .previous && previousIsAdjacent { return mobileText("上轮(-1)", "Prior (-1)") }
        if let last = cycleDates[cycle]?.last {
            return Calendar.current.isDate(last, equalTo: .now, toGranularity: .year)
                ? MeterDate.shortStamp(last, relativeTo: .now) : MeterDate.cardStamp(last, now: .now)
        }
        return mobileText("历史 \(cycle.rawValue)", "History \(cycle.rawValue)")
    }

    var body: some View {
        if points.isEmpty {
            MeterMeta(tr("暂无已计价的完整 5% 分段"))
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
            VStack(alignment: .leading, spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { legend }.fixedSize(horizontal: true, vertical: false)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), alignment: .leading)]) { legend }
                }
                MeterMeta(axisTitle)
                chart(visible, at: active, readings: readings)
                if visible.contains(where: \.apportioned) { MeterMeta("◇ " + referenceLabel) }
                ForEach(readings) { point in
                    reading(point)
                }
            }
        }
    }

    private var legend: some View {
        ForEach(cycles, id: \.self) { cycle in
            let shown = !hidden.contains(cycle)
            Button {
                if hidden.contains(cycle) { hidden.remove(cycle) }
                else { hidden.insert(cycle) }
                selection = nil
            } label: {
                HStack(spacing: 4) {
                    Capsule().fill(cycle.ink).frame(width: 8, height: 2)
                        .accessibilityHidden(true)
                    Text(title(cycle)).font(.system(size: 9, weight: .medium)).foregroundStyle(MeterColors.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(minHeight: 21)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(shown ? 1 : 0.5)
            .accessibilityAddTraits(shown ? .isSelected : [])
            .accessibilityHint([cycleDates[cycle]?.range, shown ? tr("隐藏曲线") : tr("显示曲线")].compactMap { $0 }.joined(separator: "，"))
        }
    }

    private func chart(_ visible: [Point], at active: Double?, readings: [Point]) -> some View {
        let upper = max(0.04, (points.map(\.dollars).max() ?? 0) * 1.1)
        let current = visible.last { $0.cycle == .current }
        let ticks = progress.map { $0 > 0 && $0 < 100 ? [0, $0, 100] : [0, 100] } ?? [0, 100]
        return Chart {
            ForEach(visible.filter { !$0.apportioned }) { point in
                LineMark(x: .value(tr("已用额度"), point.percent), y: .value(axisTitle, point.dollars),
                         series: .value(tr("分段"), point.series))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(point.cycle.lineInk)
                    .lineStyle(point.cycle.stroke)
                    .accessibilityLabel(title(point.cycle) + " " + bounds(of: point))
                    .accessibilityValue(point.dollars.formatted(.currency(code: "USD").locale(MobileStrings.locale)))
            }
            ForEach(visible.filter(\.apportioned)) { point in
                PointMark(x: .value(tr("已用额度"), point.percent), y: .value(axisTitle, point.dollars))
                    .symbol(.diamond).symbolSize(29).foregroundStyle(point.cycle.ink.opacity(0.7))
                    .accessibilityLabel(title(point.cycle) + " " + bounds(of: point) + " " + referenceLabel)
                    .accessibilityValue(point.dollars.formatted(.currency(code: "USD").locale(MobileStrings.locale)))
            }
            if let active {
                RuleMark(x: .value(tr("所选区间"), active))
                    .foregroundStyle(MeterColors.muted.opacity(0.55))
                    .accessibilityHidden(true)
            }
            ForEach(isolatedSegments.filter { !hidden.contains($0.cycle) }) { point in
                RuleMark(xStart: .value(tr("区间起点"), point.sample.from), xEnd: .value(tr("区间终点"), point.sample.to),
                         y: .value(axisTitle, point.dollars))
                    .foregroundStyle(point.cycle.lineInk)
                    .lineStyle(point.cycle.stroke)
                    .accessibilityHidden(true)
            }
            if let progress, let current, abs(current.sample.to - progress) < Self.tolerance {
                let end = PlottableValue.value(tr("已用额度"), progress)
                let cost = PlottableValue.value(axisTitle, current.dollars)
                RuleMark(xStart: .value(tr("区间起点"), current.percent), xEnd: end, y: cost)
                    .foregroundStyle(Cycle.current.ink).lineStyle(Cycle.current.stroke)
                    .accessibilityHidden(true)
                PointMark(x: end, y: cost).symbolSize(144).foregroundStyle(Cycle.current.ink.opacity(0.2))
                    .accessibilityHidden(true)
                PointMark(x: end, y: cost).symbolSize(36).foregroundStyle(Cycle.current.ink)
                    .accessibilityHidden(true)
            }
            ForEach(readings) { point in
                PointMark(x: .value(tr("已用额度"), point.percent), y: .value(axisTitle, point.dollars))
                    .foregroundStyle(point.cycle.ink)
                    .symbolSize(42)
                    .accessibilityHidden(true)
            }
        }
        .chartXScale(domain: 0...100)
        .chartYScale(domain: 0...upper)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(scheme == .dark ? Color(red: 30/255, green: 37/255, blue: 49/255) : MeterColors.line)
                if let dollars = value.as(Double.self) {
                    AxisValueLabel { Text("$" + dollars.formatted(.number.precision(.fractionLength(0...2)).locale(MobileStrings.locale)))
                        .font(.system(size: 8, design: .monospaced)).foregroundStyle(MeterColors.muted) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                if let percent = value.as(Double.self) {
                    AxisValueLabel(anchor: tickAnchor(percent)) {
                        if percent == progress {
                            Text(Self.percentText(percent) + mobileText(" (当前)", " (current)"))
                                .font(.system(size: 8, weight: .semibold)).monospacedDigit().foregroundStyle(MeterColors.token)
                        } else {
                            Text(Self.percentText(percent)).font(.system(size: 8, design: .monospaced)).foregroundStyle(MeterColors.muted)
                        }
                    }
                }
            }
        }
        .chartXSelection(value: $selection)
        .chartPlotStyle { $0.modifier(MeterChartReveal()) }
        .padding(.leading, 6).padding(.trailing, 15).padding(.top, 10).padding(.bottom, 6)
        .frame(height: 84)
        .background(scheme == .dark ? Color(red: 13/255, green: 17/255, blue: 23/255) : MeterColors.canvas, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MeterColors.line))
        .overlay {
            if visible.isEmpty { MeterMeta(tr("选择周期查看曲线")).allowsHitTesting(false) }
        }
        .accessibilityLabel(axisTitle)
        .accessibilityIdentifier("quota-window-trend")
    }

    private func tickAnchor(_ percent: Double) -> UnitPoint {
        if percent == 0 { return .topLeading }
        if percent == 100 { return .topTrailing }
        // Shift the caption inward near the fixed 0% and 100% labels, keeping the mark at its true position.
        if percent < 10 { return UnitPoint(x: -0.45, y: 0) }
        if percent > 85 { return UnitPoint(x: 1.65, y: 0) }
        if percent < 20 { return .topLeading }
        if percent > 75 { return .topTrailing }
        return .top
    }

    private func reading(_ point: Point) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                MeterMeta(title(point.cycle))
                MeterMeta(bounds(of: point))
                if let dates = cycleDates[point.cycle] { MeterMeta(dates.range) }
                if point.apportioned { MeterMeta(referenceLabel) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(mobileText("分段费用 ", "Segment cost ") + UsageText.dollars(point.costMicros, unknown: 0))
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
        (percent / 100).formatted(.percent.precision(.fractionLength(0...2)).locale(MobileStrings.locale))
    }

    private static func pricedRuns(_ samples: [QuotaValuation.Sample], cycle: Cycle) -> [[Point]] {
        var runs: [[Point]] = []
        for sample in samples {
            guard let cost = sample.trendStepCost(allowApportionment: cycle != .current) else { continue }
            if !sample.isApportionedReference, let last = runs.last?.last, !last.apportioned,
               abs(last.sample.to - sample.from) <= tolerance {
                runs[runs.count - 1].append(Point(sample: sample, costMicros: cost, cycle: cycle, run: runs.count - 1))
            } else {
                runs.append([Point(sample: sample, costMicros: cost, cycle: cycle, run: runs.count)])
            }
        }
        return runs
    }
}
