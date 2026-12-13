import SwiftUI

struct DeviceDetail: View {
    let model: MobileModel
    let layout: MobileLayout
    let deviceID: String
    @State private var period: DeviceUsagePeriod
    @State private var metric: UsageMetric = .tokens
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title2) private var headingSize = 22.0

    init(model: MobileModel, layout: MobileLayout, deviceID: String, period: DeviceUsagePeriod) {
        self.model = model
        self.layout = layout
        self.deviceID = deviceID
        _period = State(initialValue: period)
    }

    var body: some View {
        MeterScroll(layout: layout) {
            if let snapshot = model.snapshot,
               let device = snapshot.report.devices.first(where: { $0.id == deviceID }),
               let range = period.range(through: snapshot.day) {
                let deviceTitle = Text(device.name)
                    .font(.system(size: headingSize, weight: .bold))
                    .foregroundStyle(MeterColors.title)
                    .accessibilityLabel(device.name)
                    .accessibilityAddTraits(.isHeader)
                let periodMenu = UsagePeriodMenu(period: $period, day: snapshot.day, identifier: "device-detail-period")
                ViewThatFits(in: .horizontal) {
                    if !type.isAccessibilitySize {
                        HStack(alignment: .center, spacing: 8) {
                            deviceTitle.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 4)
                            periodMenu.fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        deviceTitle
                            .fixedSize(horizontal: false, vertical: true)
                        periodMenu
                    }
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
                            MeterSection(title: tr("模型用量")) {
                                MeterChoice(title: tr("模型排序"), choices: UsageMetric.allCases,
                                            selection: $metric, label: { $0 == .tokens ? "Token" : tr("费用") }, density: .compact)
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
                MeterHeading(title: tr("设备详情"))
                SourceNotice(model: model)
                MeterNotice(tr("暂无设备用量"), tr("此设备没有出现在当前来源的账本中。"))
            }
        }
        .navigationTitle(tr("设备详情"))
        .refreshable { await model.refresh() }
    }

    private func stats(_ report: UsageReport, activity: UsageReport.Activity?, range: UsageRange, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            UsageMetrics(UsageTotals(report), stacked: layout.stackMetrics, singleDay: range.isSingleDay)
            MeterDivider()
            DeviceActivityTotals(activity: activity, agents: Set(report.agents.map(\.agent)).count)
            if stale { MeterMeta(tr("缓存读数"), icon: "clock") }
            if !report.hasUsageReadings {
                MeterMeta(tr("该区间已知零用量"), icon: "checkmark.circle")
            }
        }
        .modifier(MeterCard(hero: true))
    }
}
