import BackgroundTasks
import OSLog
import SwiftUI

@main
struct TokenMeterMobileApp: App {
    private static let refreshIdentifier = (Bundle.main.bundleIdentifier ?? "com.luwei.tokenmeter.ios") + ".usage-refresh"
    private static let backgroundLog = Logger(subsystem: "com.luwei.tokenmeter.ios", category: "BackgroundRefresh")

    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MobileModel()
    @AppStorage("mobile-appearance") private var appearance: MobileAppearance = .dark

    var body: some Scene {
        WindowGroup {
            MobileHome(model: model, appearance: $appearance)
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
        guard model.snapshot != nil || SnapshotStore.application.read() != nil else { return }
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
    case overview, devices, quotas, models, weekly, monthly, widgets, settings

    static let required: [Self] = [.overview, .settings]
    static let padTabs: [Self] = [.overview, .devices, .quotas, .models, .settings]
    static let maximumVisible = 5

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "总览"
        case .devices: "设备"
        case .quotas: "额度"
        case .models: "模型"
        case .weekly: "周报"
        case .monthly: "月报"
        case .widgets: "小组件"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .devices: "laptopcomputer"
        case .quotas: "gauge.with.dots.needle.33percent"
        case .models: "chart.bar.xaxis"
        case .weekly: "chart.xyaxis.line"
        case .monthly: "calendar"
        case .widgets: "square.grid.2x2.fill"
        case .settings: "gearshape"
        }
    }

    var pageTitle: String {
        switch self {
        case .models: "模型排行"
        case .widgets: "小组件预览"
        default: title
        }
    }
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

    private enum Destination: Hashable {
        case section(MobileTab), model(ModelSelection, DeviceUsagePeriod), device(String, DeviceUsagePeriod)
        case connection(String), quotaPlanning, tabSettings, pair(String)
    }

    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("mobile-tabs") private var tabPreferences = "overview,devices,quotas,settings"
    @AppStorage("mobile-model-period") private var savedRankingPeriod = Data()
    @AppStorage("mobile-device-period") private var savedDevicePeriod = Data()
    @AppStorage("mobile-pad-sidebar-collapsed") private var sidebarCollapsed = false
    @State private var tab: MobileTab = .overview
    @State private var path: [Destination] = []
    @State private var quotaWindow: QuotaWindowReference?
    @State private var overviewScroll: OverviewScroll?
    @State private var trendDay: String?
    @State private var trendMetric: UsageMetric = .tokens
    @State private var calendarDay: String?
    @State private var rankedModel: String?
    @State private var deviceMetric: UsageMetric = .tokens

    private var rankingPeriod: Binding<DeviceUsagePeriod> { periodPreference($savedRankingPeriod) }
    private var devicePeriod: Binding<DeviceUsagePeriod> { periodPreference($savedDevicePeriod) }

    private func periodPreference(_ value: Binding<Data>) -> Binding<DeviceUsagePeriod> {
        Binding(get: { DeviceUsagePeriod.saved(in: value.wrappedValue) ?? .today },
                set: { value.wrappedValue = $0.data })
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = MobileLayout(width: proxy.size.width, isPad: UIDevice.current.userInterfaceIdiom == .pad, type: type)
            navigationShell(layout)
                .onOpenURL { open($0, layout: layout) }
                .onChange(of: availableTabs(layout)) { _, available in
                    if !available.contains(tab) {
                        path.insert(.section(tab), at: 0)
                        tab = .overview
                    } else if case .section(let section) = path.first, available.contains(section) {
                        path.removeFirst()
                        tab = section
                    }
                }
        }
        .background(MeterColors.canvas.ignoresSafeArea())
        .sheet(item: $quotaWindow) { reference in
            QuotaDetailSheet(model: model, reference: reference)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            let updates = MobilePaths.networkChanges()
            await model.refresh()
            var isFirst = true
            for await _ in updates {
                if isFirst { isFirst = false; continue }
                guard !Task.isCancelled else { return }
                model.paths.allowReselection()
                if !model.sources.isEmpty { await model.refresh() }
            }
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
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                if !sidebarCollapsed {
                    Text("TokenMeter").font(.headline).foregroundStyle(MeterColors.title).lineLimit(1)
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
                .accessibilityLabel(sidebarCollapsed ? "展开侧栏" : "收起侧栏")
                .accessibilityIdentifier("ipad-sidebar-toggle")
            }
            .padding(.leading, sidebarCollapsed ? 0 : 8)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(MobileTab.padTabs) { entry in
                        sidebarButton(entry, layout: layout)
                    }
                }
            }
            .scrollIndicators(.hidden)
            if !sidebarCollapsed, let snapshot = model.snapshot {
                Label(snapshot.sourceName, systemImage: "link")
                    .font(.footnote)
                    .foregroundStyle(MeterColors.muted)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        }
        .padding(.horizontal, sidebarCollapsed ? 8 : 12)
        .padding(.vertical, 8)
        .frame(maxHeight: .infinity)
        .background(MeterColors.surface.ignoresSafeArea())
    }

    private var configuredTabs: [MobileTab] {
        var ordered: [MobileTab] = []
        for value in tabPreferences.split(separator: ",") {
            if let entry = MobileTab(rawValue: String(value)), !ordered.contains(entry) { ordered.append(entry) }
        }
        for required in MobileTab.required where !ordered.contains(required) { ordered.append(required) }
        let optional = Set(ordered.filter { !MobileTab.required.contains($0) }
            .prefix(MobileTab.maximumVisible - MobileTab.required.count))
        return ordered.filter { MobileTab.required.contains($0) || optional.contains($0) }
    }

    private func availableTabs(_ layout: MobileLayout) -> [MobileTab] {
        layout.isPad ? MobileTab.padTabs : configuredTabs
    }

    private func sidebarButton(_ entry: MobileTab, layout: MobileLayout) -> some View {
        let selected = tab == entry
        return Button {
            select(entry, layout: layout)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: entry.symbol)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                if !sidebarCollapsed {
                    Text(entry.pageTitle).lineLimit(1)
                }
            }
            .font(.subheadline.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? MeterColors.token : MeterColors.title)
            .padding(.horizontal, sidebarCollapsed ? 0 : 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: sidebarCollapsed ? .center : .leading)
            .background(selected ? MeterColors.selection : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.pageTitle)
        .accessibilityIdentifier("ipad-sidebar-" + entry.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func tabs(_ layout: MobileLayout) -> some View {
        let available = availableTabs(layout)
        let selection = Binding(get: { available.contains(tab) ? tab : .overview }, set: { tab = $0 })
        if #available(iOS 18, *) {
            TabView(selection: selection) {
                ForEach(available) { entry in
                    Tab(entry.title, systemImage: entry.symbol, value: entry) {
                        root(entry, layout: layout)
                    }
                }
            }
        } else {
            TabView(selection: selection) {
                ForEach(available) { entry in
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
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar(for: tab) }
                .navigationDestination(for: Destination.self) { destination in
                    detail(destination, layout: layout)
                        .navigationBarTitleDisplayMode(.inline)
                }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(for entry: MobileTab) -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) { MeterBrand() }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { MeterBrand() }
        }
        if entry == .overview {
            ToolbarItem(placement: .topBarTrailing) {
                refreshButton
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("切换外观", systemImage: colorScheme == .dark ? "sun.max" : "moon") {
                    appearance = colorScheme == .dark ? .light : .dark
                }
                .accessibilityIdentifier("appearance-quick")
            }
        } else if entry == .devices {
            ToolbarItem(placement: .topBarTrailing) {
                Button("添加设备", systemImage: "plus", action: startPairing)
                    .accessibilityIdentifier("add-device-toolbar")
            }
            ToolbarItem(placement: .topBarTrailing) { refreshButton }
        } else if entry == .quotas {
            ToolbarItem(placement: .topBarTrailing) { refreshButton }
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            if model.isRefreshing { ProgressView().accessibilityLabel("正在刷新") }
            else { Label("刷新", systemImage: "arrow.clockwise") }
        }
        .disabled(model.isRefreshing || model.isRemoving)
        .accessibilityIdentifier("refresh-source")
    }

    @ViewBuilder
    private func root(_ entry: MobileTab, layout: MobileLayout) -> some View {
        switch entry {
        case .overview:
            Dashboard(model: model, layout: layout, trendDay: $trendDay, trendMetric: $trendMetric,
                      calendarDay: $calendarDay, scroll: overviewScroll, addDevice: startPairing,
                      showQuotas: { select(.quotas, layout: layout) }, showDevices: { select(.devices, layout: layout) },
                      showModels: { select(.models, layout: layout) },
                      showWeekly: { select(.weekly, layout: layout) },
                      showMonthly: { select(.monthly, layout: layout) },
                      hiddenSections: [.devices, .quotas, .models, .weekly, .monthly].filter { !availableTabs(layout).contains($0) },
                      showSection: { select($0, layout: layout) },
                      openDevice: { push(.device($0, .today)) },
                      openModel: { id, period in push(.model(id, period)) })
        case .devices:
            DevicesPage(model: model, layout: layout, period: devicePeriod, metric: $deviceMetric,
                        addDevice: startPairing, openDevice: { push(.device($0, devicePeriod.wrappedValue)) },
                        openConnection: { push(.connection($0)) })
        case .quotas:
            AccountQuotaPage(model: model, layout: layout, addDevice: startPairing,
                             openWindow: { quotaWindow = $0 }, openPlanning: { push(.quotaPlanning) })
        case .models:
            ModelsPage(model: model, layout: layout, period: rankingPeriod, selection: $rankedModel,
                       openDevice: { push(.device($0, rankingPeriod.wrappedValue)) }, addDevice: startPairing) { id in
                if !layout.columns { push(.model(.agent(id), rankingPeriod.wrappedValue)) }
            }
        case .settings:
            MobileSettings(model: model, layout: layout, appearance: $appearance,
                           showWidgets: { select(.widgets, layout: layout) }, showTabs: { push(.tabSettings) })
        case .weekly:
            UsageReportPage(model: model, layout: layout, period: .weekly)
        case .monthly:
            UsageReportPage(model: model, layout: layout, period: .monthly)
        case .widgets:
            WidgetPreview(model: model, layout: layout, open: { open($0, layout: layout) })
        }
    }

    @ViewBuilder
    private func detail(_ destination: Destination, layout: MobileLayout) -> some View {
        switch destination {
        case .section(let entry):
            root(entry, layout: layout).navigationTitle([.devices, .weekly, .monthly].contains(entry) ? "" : entry.pageTitle)
        case .model(let selection, let period):
            ModelDetailPage(model: model, layout: layout, selection: selection, period: period,
                            openDevice: { push(.device($0, period)) })
        case .device(let id, let period):
            DeviceDetail(model: model, layout: layout, deviceID: id, period: period)
        case .connection(let id):
            ConnectionDetail(model: model, layout: layout, sourceID: id, addSource: startPairing)
        case .quotaPlanning:
            QuotaPlanningPage(model: model, layout: layout)
        case .tabSettings:
            MobileTabSettings(tabs: Binding(get: { configuredTabs }, set: { tabPreferences = $0.map(\.rawValue).joined(separator: ",") }))
        case .pair(let invitation):
            PairingPage(client: model.client, initialInvitation: invitation, widePad: layout.widePairing) { source in
                Task { await model.refresh(preferred: source) }
            } finish: {
                select(.overview, layout: layout)
                overviewScroll = OverviewScroll(section: .today)
            }
        }
    }

    private func select(_ entry: MobileTab, layout: MobileLayout) {
        if availableTabs(layout).contains(entry) {
            path = []
            tab = entry
        } else {
            if layout.isPad {
                let parent: MobileTab = entry == .widgets ? .settings : .overview
                if parent != tab { select(parent, layout: layout) }
            }
            push(.section(entry))
        }
    }

    private func push(_ destination: Destination) { path.append(destination) }

    private func startPairing() { push(.pair("")) }

    private func open(_ url: URL, layout: MobileLayout) {
        guard url.scheme == "tokenmeter" else { return }
        if url.host == "pair" {
            select(.overview, layout: layout)
            push(.pair(url.absoluteString))
            return
        }
        guard url.host == "show", let target = MobileTab(rawValue: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let item = query.first { $0.name == "item" }?.value
        select(target, layout: layout)
        switch target {
        case .overview:
            let section = query.first { $0.name == "section" }?.value.flatMap(OverviewSection.init(rawValue:)) ?? .today
            if section == .trend, let item { trendDay = item }
            overviewScroll = OverviewScroll(section: section)
        case .devices:
            if let item, model.snapshot != nil { push(.device(item, .today)) }
            if model.snapshot == nil { startPairing() }
        case .quotas:
            if let item {
                let window = query.first { $0.name == "window" }?.value
                quotaWindow = QuotaWindowReference(account: item, window: window)
            }
        case .models:
            if let item { push(.model(.agent(item), .today)) }
        case .weekly, .monthly, .widgets, .settings:
            break
        }
    }
}
