import SwiftUI

struct AnalyticsPage: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var section: AnalyticsSection
    @Binding var rankingPeriod: DeviceUsagePeriod
    @Binding var trendDay: String?
    @Binding var trendMetric: UsageMetric
    @Binding var calendarDay: String?
    let showWeekly: () -> Void
    let showMonthly: () -> Void
    let addDevice: () -> Void
    let openModel: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            MeterChoice(title: tr("统计"), choices: AnalyticsSection.allCases, selection: $section, label: \.title, styled: true)
                .padding(.horizontal, layout.gutter)
                .padding(.top, 6)
                .padding(.bottom, 4)
            switch section {
            case .trends:
                MeterScroll(layout: layout) {
                    SourceNotice(model: model)
                    if let snapshot = model.snapshot {
                        UsageCalendar(model: model, layout: layout, snapshot: snapshot, history: model.activityDays,
                                      day: $calendarDay, issue: model.activityIssue,
                                      retry: { Task { await model.loadActivity() } }, showMonthly: showMonthly, showWeekly: showWeekly)
                        UsageTrends(snapshot: snapshot, history: model.activityDays, day: $trendDay, metric: $trendMetric)
                    } else if model.awaitsFirstReading {
                        MeterSkeleton(shape: .summary)
                        MeterSkeleton(shape: .chart(110))
                    } else if model.isLoaded && model.sources.isEmpty && model.issue == nil {
                        ConnectPrompt(title: tr("连接后查看用量趋势"), add: addDevice)
                    }
                }
                .refreshable { await model.refresh() }
            case .models:
                ModelsPage(model: model, layout: layout, period: $rankingPeriod, addDevice: addDevice, open: openModel)
            }
        }
    }
}
