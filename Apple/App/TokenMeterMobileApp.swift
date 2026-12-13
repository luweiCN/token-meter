import BackgroundTasks
import OSLog
import SwiftUI
import WidgetKit

@main
struct TokenMeterMobileApp: App {
    private static let refreshIdentifier = (Bundle.main.bundleIdentifier ?? "com.luwei.tokenmeter.ios") + ".usage-refresh"
    private static let backgroundLog = Logger(subsystem: "com.luwei.tokenmeter.ios", category: "BackgroundRefresh")

    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MobileModel()
    @AppStorage("mobile-appearance") private var appearance: MobileAppearance = .dark

    @AppStorage(MobileLanguage.key, store: MobileLanguage.defaults) private var language = MobileLanguage.current

    var body: some Scene {
        WindowGroup {
            MobileHome(model: model, appearance: $appearance, language: $language)
                .environment(\.locale, language.locale)
                .onChange(of: language) { _, _ in WidgetCenter.shared.reloadAllTimelines() }
                .tint(MeterColors.token)
                .preferredColorScheme(appearance.colorScheme)
                .onChange(of: model.snapshot?.sourceID) { _, sourceID in
                    if sourceID != nil { scheduleUsageRefresh() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { scheduleUsageRefresh() }
        }
        .backgroundTask(.appRefresh(Self.refreshIdentifier)) {
            await MainActor.run { scheduleUsageRefresh() }
            await model.refresh()
            if await model.insights == nil { await model.loadInsights() }
        }
    }

    private func scheduleUsageRefresh() {
        guard model.snapshot != nil || SnapshotStore.readApplicationSnapshot() != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshIdentifier)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.backgroundLog.error("Could not schedule usage refresh: \((error as NSError).code, privacy: .public)")
        }
    }
}

enum MobileTab: String, CaseIterable, Identifiable {
    case overview, quotas, analytics, devices, settings

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: tr("总览")
        case .quotas: tr("额度")
        case .analytics: tr("统计")
        case .devices: tr("设备")
        case .settings: tr("设置")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .devices: "laptopcomputer"
        case .quotas: "speedometer"
        case .analytics: "chart.bar"
        case .settings: "gearshape"
        }
    }
}

enum AnalyticsSection: CaseIterable {
    case trends, models

    var title: String { self == .trends ? tr("趋势与日历") : tr("模型排行") }
}

private enum QuotaSection: CaseIterable {
    case readings, plans

    var title: String { self == .readings ? tr("额度与估值") : tr("Token 方案") }
}

enum OverviewSection: String {
    case today, trend, calendar
}

struct OverviewScroll: Equatable {
    let id = UUID()
    let section: OverviewSection
}

struct MobileHome: View {
    let model: MobileModel
    @Binding var appearance: MobileAppearance
    @Binding var language: MobileLanguage

    private enum Destination: Hashable {
        case model(ModelSelection, DeviceUsagePeriod), device(String, DeviceUsagePeriod)
        case connection(String), report(UsageReportPeriod), widgets, pair(String)
    }

    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("mobile-model-period") private var savedRankingPeriod = Data()
    @AppStorage("mobile-device-period") private var savedDevicePeriod = Data()
    @AppStorage("mobile-pad-sidebar-collapsed") private var sidebarCollapsed = false
    @State private var tab: MobileTab = .overview
    @State private var analytics: AnalyticsSection = .trends
    @State private var quotaSection: QuotaSection = .readings
    @State private var focusedQuotaPlan: UUID?
    @State private var showsQuotaOrder = false
    @State private var showsNewPlan = false
    @State private var path: [Destination] = []
    @State private var quotaWindow: QuotaWindowReference?
    @State private var overviewScroll: OverviewScroll?
    @State private var trendDay: String?
    @State private var trendMetric: UsageMetric = .tokens
    @State private var calendarDay: String?
    @State private var deviceMetric: UsageMetric = .tokens
    @State private var needsNetworkRefresh = false

    private var rankingPeriod: Binding<DeviceUsagePeriod> { periodPreference($savedRankingPeriod) }
    private var devicePeriod: Binding<DeviceUsagePeriod> { periodPreference($savedDevicePeriod) }
    private var viewingQuotas: Bool {
        tab == .quotas && quotaSection == .readings && path.isEmpty && !showsQuotaOrder && quotaWindow == nil
    }

    private func periodPreference(_ value: Binding<Data>) -> Binding<DeviceUsagePeriod> {
        Binding(get: { DeviceUsagePeriod.saved(in: value.wrappedValue) ?? .today },
                set: { value.wrappedValue = $0.data })
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = MobileLayout(width: proxy.size.width, height: proxy.size.height, isPad: UIDevice.current.userInterfaceIdiom == .pad, type: type)
            navigationShell(layout)
                .onOpenURL { open($0, layout: layout) }
        }
        .modifier(CodexResetOverlay(model: model))
        .modifier(CodexAutoPresentation(model: model, visible: phase == .active && path.isEmpty &&
            (tab == .settings || (tab == .quotas && quotaSection == .readings))))
        .onChange(of: viewingQuotas, initial: true) { _, visible in
            model.codexResets.setVisible(visible, in: model)
        }
        .background(MeterColors.canvas.ignoresSafeArea())
        .sheet(item: $quotaWindow) { reference in
            QuotaDetailSheet(model: model, reference: reference)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            await model.refresh()
        }
        .task(id: phase) {
            guard phase == .active else { return }
            var isFirst = true
            for await available in MobilePaths.networkChanges() {
                guard !Task.isCancelled else { return }
                let changed = model.codexAuto.networkAvailable != available
                model.codexResets.networkChanged(available: available, in: model)
                if changed {
                    model.codexAuto.invalidate(network: available)
                }
                defer { isFirst = false }
                guard available else { needsNetworkRefresh = false; continue }
                guard !isFirst || changed else { continue }
                model.paths.allowReselection(for: model.sources)
                needsNetworkRefresh = true
            }
        }
        .onChange(of: needsNetworkRefresh && phase == .active && !model.isRefreshing && !model.isRemoving) { _, ready in
            guard ready else { return }
            Task {
                guard needsNetworkRefresh, phase == .active, !model.isRefreshing, !model.isRemoving else { return }
                needsNetworkRefresh = false
                if !model.sources.isEmpty || !model.sourcesLoaded { await model.refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            guard phase == .active, !model.sourcesLoaded, !model.isRefreshing, !model.isRemoving else { return }
            Task { await model.refresh() }
        }
        .task(id: phase == .active ? model.snapshot?.receivedAt : nil) {
            if phase == .active { await model.loadInsights() }
        }
        .task(id: phase == .active ? model.insights?.readAt : nil) {
            if phase == .active { await model.loadActivity() }
        }
    }

    @ViewBuilder
    private func navigationShell(_ layout: MobileLayout) -> some View {
        if layout.sidebar {
            HStack(spacing: 0) {
                navigationSidebar(layout)
                    .frame(width: sidebarCollapsed ? 64 : layout.sidebarWidth)
                Rectangle()
                    .fill(MeterColors.line)
                    .frame(width: 1)
                    .accessibilityHidden(true)
                navigation(layout) { root(tab, layout: layout).id(tab) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            navigation(layout) {
                if layout.isPad {
                    tabs(layout).environment(\.horizontalSizeClass, .compact)
                } else {
                    tabs(layout)
                }
            }
        }
    }

    private func navigationSidebar(_ layout: MobileLayout) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                if !sidebarCollapsed {
                    MeterBrand()
                    Spacer(minLength: 0)
                }
                Button {
                    sidebarCollapsed.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.body.weight(.medium))
                        .foregroundStyle(MeterColors.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sidebarCollapsed ? tr("展开侧栏") : tr("收起侧栏"))
                .accessibilityIdentifier("ipad-sidebar-toggle")
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(MobileTab.allCases) { entry in
                        sidebarButton(entry, layout: layout)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .padding(.top, 6)
            if !sidebarCollapsed, let snapshot = model.snapshot {
                let path = model.sources.first { $0.id == snapshot.sourceID }.flatMap { source in
                    model.paths.plan(for: source).paths.first { $0.id == model.paths.state(for: source.id).active }
                }
                Button { push(.connection(snapshot.sourceID)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            MeterDot(ink: snapshot.offlineSince == nil ? MeterColors.success : MeterColors.warning, size: 7)
                            Text(snapshot.sourceName).font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.title).lineLimit(1)
                        }
                        let count = snapshot.report.devices.count
                        Text([path?.title, snapshot.offlineSince == nil ? mobileText("已同步", "Synced") : tr("离线"),
                              mobileText("\(count) 台设备", "\(count) devices")].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.68)
                    }.modifier(MeterCard(padding: 10, radius: 11))
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, sidebarCollapsed ? 8 : 14)
        .padding(.top, 10).padding(.bottom, 14)
        .frame(maxHeight: .infinity)
        .background(MeterColors.sidebar.ignoresSafeArea())
    }

    private func sidebarButton(_ entry: MobileTab, layout: MobileLayout) -> some View {
        let selected = tab == entry
        return Button {
            select(entry)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: entry.symbol)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                if !sidebarCollapsed {
                    Text(entry.title).lineLimit(1)
                    Spacer(minLength: 3)
                    if entry == .quotas, let accounts = model.snapshot?.report.quotaAccounts {
                        let warnings = accounts.filter { account in
                            (account.windows ?? []).contains { quotaTone($0, at: .now) == .danger }
                        }.count
                        if warnings > 0 { MeterBadge(title: String(warnings), tone: .warning, size: 10, radius: 5) }
                    }
                    if entry == .devices, let count = model.snapshot?.report.devices.count, count > 0 {
                        MeterBadge(title: String(count), size: 10, radius: 5)
                    }
                }
            }
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? MeterColors.token : MeterColors.secondary)
            .padding(.horizontal, sidebarCollapsed ? 0 : 10)
            .frame(maxWidth: .infinity, minHeight: layout.type.isAccessibilitySize ? 44 : 38, alignment: sidebarCollapsed ? .center : .leading)
            .modifier(MeterInset(radius: 10, fill: selected ? MeterColors.raised : .clear, outlined: selected))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.title)
        .accessibilityIdentifier("ipad-sidebar-" + entry.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func tabs(_ layout: MobileLayout) -> some View {
        let selection = Binding(get: { tab }, set: { entry in
            if tab != entry { select(entry) }
        })
        if #available(iOS 18, *) {
            TabView(selection: selection) {
                ForEach(MobileTab.allCases) { entry in
                    Tab(entry.title, systemImage: entry.symbol, value: entry) {
                        root(entry, layout: layout)
                    }
                }
            }
        } else {
            TabView(selection: selection) {
                ForEach(MobileTab.allCases) { entry in
                    root(entry, layout: layout)
                        .tabItem { Label(entry.title, systemImage: entry.symbol) }
                        .tag(entry)
                }
            }
        }
    }

    private func navigation<Content: View>(_ layout: MobileLayout, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: $path) {
            content()
                .id(language)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: Destination.self) { destination in
                    detail(destination, layout: layout)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar(.visible, for: .navigationBar)
                }
        }
    }

    private func topBar(_ entry: MobileTab, layout: MobileLayout) -> some View {
        HStack(spacing: 0) {
            if entry == .overview && !layout.isPad {
                MeterBrand(enlarged: true)
            } else {
                Text(entry.title)
                    .font(.system(size: layout.columns ? 20 : layout.isPad ? 22 : 23, weight: .bold))
                    .foregroundStyle(MeterColors.title)
                    .accessibilityAddTraits(.isHeader)
                if entry == .overview, layout.columns, let snapshot = model.snapshot {
                    Text(UsageDay.display(snapshot.day) + " · " + (UsageDay.date(snapshot.day)?.formatted(.dateTime.weekday(.abbreviated).locale(UsageDay.displayLocale)) ?? ""))
                        .font(.system(size: 12)).foregroundStyle(MeterColors.muted).lineLimit(1).padding(.leading, 9)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if entry == .devices {
                    roundAction(tr("添加设备"), symbol: "plus", prominent: true, action: startPairing)
                        .accessibilityIdentifier("add-device-toolbar")
                }
                if entry == .quotas {
                    if quotaSection == .readings {
                        roundAction(tr("排序"), symbol: "arrow.up.arrow.down") { showsQuotaOrder = true }
                            .disabled(model.snapshot?.report.quotaAccounts.isEmpty != false)
                            .accessibilityIdentifier("quota-order")
                    } else {
                        roundAction(tr("新建方案"), symbol: "plus", prominent: true) { showsNewPlan = true }
                            .disabled(!QuotaPlanningPage.canCreate(in: model.snapshot))
                            .accessibilityIdentifier("quota-plan-new")
                    }
                }
                if entry == .analytics {
                    if analytics == .models, let snapshot = model.snapshot {
                        UsagePeriodMenu(period: rankingPeriod, day: snapshot.day, identifier: "model-ranking-date")
                    } else {
                        Menu {
                            Button(tr("周报")) { push(.report(.weekly)) }
                            Button(tr("月报")) { push(.report(.monthly)) }
                        } label: {
                            MeterRoundActionIcon(symbol: "square.and.arrow.up")
                        }
                        .accessibilityLabel(tr("用量报表"))
                    }
                }
                if entry == .overview || entry == .devices || entry == .quotas {
                    Button {
                        Task { await model.refresh(refreshResetCards: viewingQuotas) }
                    } label: {
                        if entry == .overview && layout.columns {
                            MeterCapsuleActionLabel(title: tr("刷新"), symbol: "arrow.clockwise", loading: model.isRefreshing)
                        } else {
                            MeterRoundActionIcon(symbol: "arrow.clockwise", loading: model.isRefreshing)
                        }
                    }
                    .buttonStyle(MeterGlassButtonStyle())
                    .disabled(model.isRefreshing || model.isRemoving)
                    .accessibilityLabel(model.isRefreshing ? tr("正在刷新") : tr("刷新"))
                    .accessibilityIdentifier("refresh-source")
                }
            }
        }
        .frame(minHeight: layout.sidebar && !layout.columns ? 44 : 48)
        .padding(.horizontal, layout.gutter)
        .frame(maxWidth: layout.contentWidth)
        .frame(maxWidth: .infinity)
        .background(MeterColors.canvas)
    }

    private func roundAction(_ title: String, symbol: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { MeterRoundActionIcon(symbol: symbol, prominent: prominent) }
            .buttonStyle(MeterGlassButtonStyle())
            .accessibilityLabel(title)
    }

    private func root(_ entry: MobileTab, layout: MobileLayout) -> some View {
        VStack(spacing: 0) {
            topBar(entry, layout: layout)
            page(entry, layout: layout)
        }
        .background(MeterColors.canvas)
    }

    @ViewBuilder
    private func page(_ entry: MobileTab, layout: MobileLayout) -> some View {
        switch entry {
        case .overview:
            Dashboard(model: model, layout: layout, calendarDay: $calendarDay, scroll: overviewScroll,
                      addDevice: startPairing, showQuotas: { select(.quotas) },
                      showWeekly: { push(.report(.weekly)) }, showMonthly: { push(.report(.monthly)) },
                      openQuota: { quotaWindow = $0 }, openModel: { id in push(.model(id, .today)) },
                      sidebarOccupied: layout.sidebar ? (sidebarCollapsed ? 65 : layout.sidebarWidth + 1) : 0)
        case .devices:
            DevicesPage(model: model, layout: layout, period: devicePeriod, metric: $deviceMetric,
                        addDevice: startPairing, openDevice: { push(.device($0, devicePeriod.wrappedValue)) },
                        openConnection: { push(.connection($0)) })
        case .quotas:
            VStack(spacing: 0) {
                MeterChoice(title: tr("额度"), choices: QuotaSection.allCases, selection: $quotaSection, label: \.title)
                    .padding(.horizontal, layout.gutter)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                if quotaSection == .readings {
                    AccountQuotaPage(model: model, layout: layout, addDevice: startPairing,
                                     openWindow: { quotaWindow = $0 }, showPlans: { planID in
                        focusedQuotaPlan = planID
                        quotaSection = .plans
                    }, showsOrder: $showsQuotaOrder)
                } else {
                    QuotaPlanningPage(model: model, layout: layout, showsNewPlan: $showsNewPlan, initialPlanID: focusedQuotaPlan)
                }
            }
        case .analytics:
            AnalyticsPage(model: model, layout: layout, section: $analytics, rankingPeriod: rankingPeriod,
                          trendDay: $trendDay, trendMetric: $trendMetric, calendarDay: $calendarDay,
                          showWeekly: { push(.report(.weekly)) }, showMonthly: { push(.report(.monthly)) },
                          addDevice: startPairing, openModel: { push(.model(.model($0), rankingPeriod.wrappedValue)) })
        case .settings:
            MobileSettings(model: model, layout: layout, appearance: $appearance, language: $language,
                           showWidgets: { push(.widgets) }, showConnection: {
                if let id = model.snapshot?.sourceID ?? model.sources.first?.id { push(.connection(id)) }
                else { startPairing() }
            })
        }
    }

    @ViewBuilder
    private func detail(_ destination: Destination, layout: MobileLayout) -> some View {
        switch destination {
        case .model(let selection, let period):
            ModelDetailPage(model: model, layout: layout, selection: selection, period: period,
                            openDevice: { push(.device($0, $1)) })
        case .device(let id, let period):
            DeviceDetail(model: model, layout: layout, deviceID: id, period: period)
        case .connection(let id):
            ConnectionDetail(model: model, layout: layout, sourceID: id, addSource: startPairing)
        case .report(let period):
            UsageReportPage(model: model, layout: layout, period: period).navigationTitle(period.title)
        case .widgets:
            WidgetPreview(model: model, layout: layout, open: { open($0, layout: layout) })
                .navigationTitle(tr("小组件预览"))
        case .pair(let invitation):
            PairingPage(client: model.client, initialInvitation: invitation, widePad: layout.widePairing) { source in
                Task { await model.refresh(preferred: source) }
            } finish: {
                select(.overview)
                overviewScroll = OverviewScroll(section: .today)
            }
        }
    }

    private func select(_ entry: MobileTab) {
        path = []
        tab = entry
    }

    private func push(_ destination: Destination) { path.append(destination) }

    private func startPairing() { push(.pair("")) }

    private func open(_ url: URL, layout: MobileLayout) {
        guard url.scheme == "tokenmeter" else { return }
        if url.host == "pair" {
            select(.overview)
            push(.pair(url.absoluteString))
            return
        }
        guard url.host == "show" else { return }
        let page = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let item = query.first { $0.name == "item" }?.value
        let section = query.first { $0.name == "section" }?.value.flatMap(OverviewSection.init(rawValue:)) ?? .today
        switch page {
        case "overview":
            if section == .trend || (section == .calendar && !layout.columns) {
                select(.analytics)
                analytics = .trends
                if section == .trend { trendDay = item }
                if section == .calendar { calendarDay = item }
            } else {
                select(.overview)
                overviewScroll = OverviewScroll(section: section)
            }
        case "devices":
            select(.devices)
            if let item, model.snapshot != nil { push(.device(item, .today)) }
            if model.snapshot == nil { startPairing() }
        case "quotas":
            select(.quotas)
            quotaSection = .readings
            if let item {
                quotaWindow = QuotaWindowReference(account: item, window: query.first { $0.name == "window" }?.value)
            }
        case "models":
            select(.analytics)
            analytics = .models
            if let item {
                let selection: ModelSelection = item.contains("\u{0}") ? .agent(item) : .model(ModelUsageRollup.key(item))
                push(.model(selection, .today))
            }
        case "weekly", "monthly":
            select(.analytics)
            push(.report(page == "weekly" ? .weekly : .monthly))
        case "widgets":
            select(.settings)
            push(.widgets)
        default:
            if let target = MobileTab(rawValue: page) { select(target) }
        }
    }
}
