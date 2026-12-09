import AppIntents
import SwiftUI
import WidgetKit

struct AccountChoice: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "账户")
    static let defaultQuery = AccountChoices()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AccountChoices: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [AccountChoice] {
        guard let report = WidgetRefresh.cachedSnapshot()?.report else { return [] }
        let accounts = report.quotaAccounts
        return identifiers.compactMap { identifier in
            report.quotaAccount(matching: identifier).map { quota in
                choice(quota, id: identifier, report: report, accounts: accounts)
            }
        }
    }

    func suggestedEntities() async throws -> [AccountChoice] { choices() }

    private func choices() -> [AccountChoice] {
        guard let report = WidgetRefresh.cachedSnapshot()?.report else { return [] }
        let accounts = report.quotaAccounts
        return accounts.map { choice($0, id: $0.id, report: report, accounts: accounts) }
    }

    private func choice(_ quota: UsageReport.Quota, id: String, report: UsageReport, accounts: [UsageReport.Quota]) -> AccountChoice {
        let name = [quota.name, report.quotaLabel(quota, among: accounts)].compactMap { $0 }.joined(separator: " · ")
        return AccountChoice(id: id, name: name)
    }
}

struct DeviceChoice: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "设备")
    static let defaultQuery = DeviceChoices()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct DeviceChoices: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [DeviceChoice] {
        choices().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [DeviceChoice] { choices() }

    private func choices() -> [DeviceChoice] {
        (WidgetRefresh.cachedSnapshot()?.report.devices ?? []).map {
            DeviceChoice(id: $0.id, name: $0.name)
        }
    }
}

struct UsageConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "今日用量"
    static let description = IntentDescription("选择一台设备，或查看全部设备。")

    @Parameter(title: "设备")
    var device: DeviceChoice?
}

struct QuotaConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "剩余额度"
    static let description = IntentDescription("选择账户，或自动显示额度较紧的账户。")

    @Parameter(title: "账户")
    var account: AccountChoice?
}

struct MeterEntry: TimelineEntry {
    let date: Date
    let snapshot: UsageSnapshot?
    var item: String?

    static func preview(at date: Date) -> Self {
        Self(date: date, snapshot: .widgetExample(at: date))
    }

    static func timeline(item: String?) async -> Timeline<Self> {
        let snapshot = await WidgetRefresh.shared.snapshot()
        let now = Date.now
        guard let snapshot else { return Timeline(entries: [Self(date: now, snapshot: nil, item: item)], policy: .never) }
        let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end
        let stale = snapshot.receivedAt.addingTimeInterval(UsageSnapshot.staleInterval)
        let accounts = snapshot.report.quotaAccounts
        let resets = accounts.flatMap { $0.windows ?? [] }.compactMap(\.resetDate)
        let historyStale = snapshot.historyReadAt?.addingTimeInterval(UsageSnapshot.staleInterval)
        let quotaStale = accounts.flatMap { quota in
            (quota.windows ?? []).compactMap { quota.observed($0)?.addingTimeInterval(UsageSnapshot.staleInterval) }
        }
        let changes = [midnight, stale, historyStale].compactMap { $0 } + resets + quotaStale
        let dates = Set(changes.filter { $0 > now }).sorted().prefix(16)
        let entries = ([now] + dates).map { Self(date: $0, snapshot: snapshot, item: item) }
        let update = now.addingTimeInterval(15 * 60)
        return Timeline(entries: entries, policy: .after(min(midnight ?? update, update)))
    }
}

struct UsageTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MeterEntry { .preview(at: .now) }

    func snapshot(for configuration: UsageConfiguration, in context: Context) async -> MeterEntry {
        if context.isPreview { return .preview(at: .now) }
        return MeterEntry(date: .now, snapshot: WidgetRefresh.cachedSnapshot(), item: configuration.device?.id)
    }

    func timeline(for configuration: UsageConfiguration, in context: Context) async -> Timeline<MeterEntry> {
        await MeterEntry.timeline(item: configuration.device?.id)
    }
}

struct QuotaTimeline: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MeterEntry { .preview(at: .now) }

    func snapshot(for configuration: QuotaConfiguration, in context: Context) async -> MeterEntry {
        if context.isPreview { return .preview(at: .now) }
        return MeterEntry(date: .now, snapshot: WidgetRefresh.cachedSnapshot(), item: configuration.account?.id)
    }

    func timeline(for configuration: QuotaConfiguration, in context: Context) async -> Timeline<MeterEntry> {
        await MeterEntry.timeline(item: configuration.account?.id)
    }
}


private struct SharedTimeline: TimelineProvider {
    func placeholder(in context: Context) -> MeterEntry { .preview(at: .now) }

    func getSnapshot(in context: Context, completion: @escaping (MeterEntry) -> Void) {
        completion(context.isPreview ? .preview(at: .now) : MeterEntry(date: .now, snapshot: WidgetRefresh.cachedSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MeterEntry>) -> Void) {
        Task { await completion(MeterEntry.timeline(item: nil)) }
    }
}

struct UsageWidget: Widget {
    let kind = "TokenMeterUsage"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: UsageConfiguration.self, provider: UsageTimeline()) { entry in
            WidgetContent(entry: entry, kind: .usage)
        }
        .configurationDisplayName(tr("今日用量"))
        .description(tr("查看所选设备或全部设备的今日 Token 和估算费用。"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct QuotaWidget: Widget {
    let kind = "TokenMeterQuota"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: QuotaConfiguration.self, provider: QuotaTimeline()) { entry in
            WidgetContent(entry: entry, kind: .quota)
        }
        .configurationDisplayName(tr("账户额度"))
        .description(tr("查看最多五个账户的额度余量。"))
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct ResetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TokenMeterNextReset", provider: SharedTimeline()) { entry in
            WidgetContent(entry: entry, kind: .reset)
        }
        .configurationDisplayName(tr("下一次重置"))
        .description(tr("查看最近重置的账户、额度窗口和时间。"))
        .supportedFamilies([.systemSmall])
    }
}

struct TopDaysWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TokenMeterTopDays", provider: SharedTimeline()) { entry in
            WidgetContent(entry: entry, kind: .topDays)
        }
        .configurationDisplayName(MeterWidgetKind.topDays.title)
        .description(tr("按单日 Token 排列最近七天的最高用量。"))
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct HeatmapWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TokenMeterHeatmap", provider: SharedTimeline()) { entry in
            WidgetContent(entry: entry, kind: .heatmap)
        }
        .configurationDisplayName(MeterWidgetKind.heatmap.title)
        .description(tr("按日查看最近 365 天的 Token 用量。"))
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private func dailyWidget(_ kind: MeterWidgetKind, description: String, families: [WidgetFamily]) -> some WidgetConfiguration {
    StaticConfiguration(kind: "TokenMeterDaily-\(kind.rawValue)", provider: SharedTimeline()) { entry in
        WidgetContent(entry: entry, kind: kind)
    }
    .configurationDisplayName(kind.title)
    .description(description)
    .supportedFamilies(families)
}

private struct DailyCostWidget: Widget {
    var body: some WidgetConfiguration {
        dailyWidget(.todayCost, description: tr("查看今日估算费用和开销最高的三个模型。"), families: [.systemMedium])
    }
}

private struct DailyModelsWidget: Widget {
    var body: some WidgetConfiguration {
        dailyWidget(.models, description: tr("查看今天消耗最多的三个模型。"), families: [.systemMedium])
    }
}

private struct DailyDevicesWidget: Widget {
    var body: some WidgetConfiguration {
        dailyWidget(.devices, description: tr("按 Token 查看今天用量最高的三台设备。"), families: [.systemMedium])
    }
}

private struct WidgetContent: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: MeterEntry
    let kind: MeterWidgetKind

    var body: some View {
        let face: MeterWidgetKind = switch family {
        case .accessoryCircular: .circular
        case .accessoryRectangular: .rectangular
        default: kind
        }
        MeterWidgetFace(kind: face, snapshot: entry.snapshot, date: entry.date, item: entry.item,
                        compact: family == .systemSmall, large: family == .systemLarge, monochrome: renderingMode != .fullColor)
            .environment(\.locale, MobileStrings.locale)
            .containerBackground(for: .widget) { MeterColors.surface }
            .widgetURL(face.url(snapshot: entry.snapshot, at: entry.date, item: entry.item, compact: family == .systemSmall))
    }
}

@main
struct TokenMeterWidgets: WidgetBundle {
    var body: some Widget {
        UsageWidget()
        ResetWidget()
        TopDaysWidget()
        QuotaWidget()
        HeatmapWidget()
        DailyCostWidget()
        DailyModelsWidget()
        DailyDevicesWidget()
    }
}
