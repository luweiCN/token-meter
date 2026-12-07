import SwiftUI

struct DeviceDetail: View {
    let model: MobileModel
    let layout: MobileLayout
    let deviceID: String
    let initialPeriod: DeviceUsagePeriod
    @AppStorage private var savedPeriod: Data
    @State private var metric: UsageMetric = .tokens

    init(model: MobileModel, layout: MobileLayout, deviceID: String, period: DeviceUsagePeriod) {
        self.model = model
        self.layout = layout
        self.deviceID = deviceID
        initialPeriod = period
        _savedPeriod = AppStorage(wrappedValue: Data(), "mobile-device-detail-period-\(deviceID)")
    }

    private var period: Binding<DeviceUsagePeriod> {
        Binding(get: { DeviceUsagePeriod.saved(in: savedPeriod) ?? initialPeriod },
                set: { savedPeriod = $0.data })
    }

    var body: some View {
        MeterScroll(layout: layout) {
            if let snapshot = model.snapshot,
               let device = snapshot.report.devices.first(where: { $0.id == deviceID }),
               let range = period.wrappedValue.range(through: snapshot.day) {
                MeterHeading(title: device.name)
                HStack {
                    Text(range.hasTime ? "统计范围" : range.title).font(.subheadline.weight(.medium)).foregroundStyle(MeterColors.muted)
                    Spacer()
                    UsagePeriodMenu(period: period, day: snapshot.day).accessibilityIdentifier("device-detail-period")
                }
                if range.hasTime { MeterMeta(range.title) }
                SourceNotice(model: model)
                UsageReadingContent(model: model, snapshot: snapshot, range: range, device: device.id, showTrendPlaceholder: true) { report, _, stale in
                    let activity = report.devices.first { $0.id == deviceID }?.activity
                    let entries = ModelUsageRollup.entries(report.agents)
                    stats(report, activity: activity, range: range, stale: stale)
                    DeviceModelCharts(entries: entries, metric: metric, singleDay: range.isSingleDay, columns: layout.columns)
                    let layout = layout.columns ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                    layout {
                        VStack(alignment: .leading, spacing: 8) {
                            MeterSection(title: "模型用量") {
                                MeterChoice(title: "模型排序", choices: UsageMetric.allCases,
                                            selection: $metric, label: \.label, compact: true)
                                    .accessibilityIdentifier("device-model-sort")
                            }
                            UsageRanking(entries: entries, metric: metric, singleDay: range.isSingleDay)
                        }
                        .frame(maxWidth: .infinity)
                        ConversationDistribution(activity: activity)
                            .frame(maxWidth: .infinity)
                    }
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .chart(104))
                MeterSkeleton(shape: .rows(3))
            } else {
                MeterHeading(title: "设备详情")
                SourceNotice(model: model)
                MeterNotice("暂无设备用量", "此设备没有出现在当前来源的账本中。")
            }
        }
        .navigationTitle("设备详情")
        .refreshable { await model.refresh() }
    }

    private func stats(_ report: UsageReport, activity: UsageReport.Activity?, range: UsageRange, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            UsageMetrics(UsageTotals(report), stacked: layout.stackMetrics, singleDay: range.isSingleDay)
            MeterDivider()
            DeviceActivityTotals(activity: activity, agents: Set(report.agents.map(\.agent)).count)
            if stale { MeterMeta("缓存读数", icon: "clock") }
            if !report.hasUsageReadings {
                MeterMeta("该区间已知零用量", icon: "checkmark.circle")
            }
        }
        .modifier(MeterCard(hero: true))
    }
}
