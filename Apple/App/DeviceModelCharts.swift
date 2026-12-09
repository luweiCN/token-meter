import Charts
import SwiftUI

struct DeviceModelCharts: View {
    private struct Slice: Identifiable {
        let id: String
        let label: String
        let value: Int64
        let color: Color
    }

    let entries: [RankEntry]
    let metric: UsageMetric
    let singleDay: Bool
    let columns: Bool

    private var slices: [Slice] {
        let values = entries.compactMap { entry -> (RankEntry, Int64)? in
            guard let value = metric.value(entry.totals), value > 0 else { return nil }
            return (entry, value)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 > $1.1 }
        guard values.count > 1 else { return [] }
        let total = values.reduce(0) { $0 + $1.1 }
        let visible = values.prefix(5).filter { Double($0.1) / Double(total) >= 0.02 }
        let palette = [MeterColors.token, MeterColors.cost, MeterColors.success, MeterColors.warning, MeterColors.danger]
        var result = zip(visible, palette).map { item, color in
            Slice(id: item.0.id, label: item.0.name, value: item.1, color: color)
        }
        let others = total - visible.reduce(0) { $0 + $1.1 }
        if others > 0 { result.append(Slice(id: "\u{0}others", label: tr("其他模型"), value: others, color: MeterColors.muted)) }
        return result
    }

    var body: some View {
        let rows = slices
        if !rows.isEmpty {
            let arrangement = columns && !singleDay ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            arrangement {
                distribution(rows)
                if !singleDay { bars(rows) }
            }
        }
    }

    private func distribution(_ rows: [Slice]) -> some View {
        let total = Double(rows.reduce(0) { $0 + $1.value })
        return VStack(alignment: .leading, spacing: 8) {
            MeterSection(metric == .tokens ? tr("模型 Token 分布") : tr("模型费用分布"))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { pie(rows); legend(rows, total: total) }
                VStack(alignment: .leading, spacing: 10) { pie(rows); legend(rows, total: total) }
            }
        }
        .modifier(MeterCard())
        .accessibilityIdentifier("device-model-distribution")
    }

    private func pie(_ rows: [Slice]) -> some View {
        let diameter: CGFloat = 98
        return MeterEntrance(duration: 0.8) { progress in
            Chart(rows) { item in
                SectorMark(angle: .value(metric.label, item.value), innerRadius: .ratio(0.63), angularInset: 0.8)
                    .cornerRadius(3)
                    .foregroundStyle(item.color)
            }
            .frame(width: diameter, height: diameter)
            .transaction { $0.animation = nil }
            .mask {
                Circle()
                    .trim(from: 0, to: CGFloat(progress))
                    .stroke(.white, lineWidth: diameter / 2)
                    .rotationEffect(.degrees(-90))
            }
        }
        .accessibilityHidden(true)
    }

    private func legend(_ rows: [Slice], total: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { item in
                HStack(spacing: 5) {
                    Circle().fill(item.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(item.label).font(.caption.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 3)
                    let percentage = (Double(item.value) / total).formatted(.percent.precision(.fractionLength(0...1)))
                    Text(percentage)
                        .font(.caption.monospacedDigit()).foregroundStyle(MeterColors.muted).fixedSize()
                        .modifier(MeterNumberMotion(value: percentage))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bars(_ rows: [Slice]) -> some View {
        let maximum = Double(rows.map(\.value).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            MeterSection(tr("各模型用量"))
            ForEach(rows) { row in
                let amount = metric == .tokens ? UsageText.tokens(row.value) : UsageText.dollars(row.value, unknown: 0)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.label).font(.caption.weight(.medium)).foregroundStyle(MeterColors.title)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        Text(amount).font(.caption.monospacedDigit()).foregroundStyle(metric.ink)
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            .modifier(MeterNumberMotion(value: amount))
                    }
                    UsageShareBar(share: Double(row.value) / maximum, ink: row.color, height: 8)
                        .modifier(MeterChartReveal())
                }
                .accessibilityElement(children: .combine)
            }
        }
        .modifier(MeterCard())
        .accessibilityIdentifier("device-model-bars")
    }

}
