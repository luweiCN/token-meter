import AppKit
import Combine
import SwiftUI
import TokenMeterCore

@MainActor
protocol MainInterfaceLaunching: AnyObject {
    func openMainInterface()
    func openSettings()
}

struct MainInterfaceLaunchCommand: Equatable {
    let executablePath: String
    let arguments: [String]
    let environment: [String: String]
}

@MainActor
final class ElectronMainInterfaceLauncher: MainInterfaceLaunching {
    private var process: Process?

    func openMainInterface() { launch() }

    func openSettings() { launch(openSettings: true) }

    static func isPairingInvitation(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 2048, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        return parts.scheme?.lowercased() == "tokenmeter" && parts.host?.lowercased() == "pair"
            && parts.user == nil && parts.password == nil && parts.port == nil
    }

    func openPairingInvitation(_ url: URL) { launch(invitation: url) }

    private func launch(invitation: URL? = nil, openSettings: Bool = false) {
        guard let electronDirectory = Self.electronDirectory() else {
            NSSound.beep()
            return
        }

        let command = Self.launchCommand(electronDirectory: electronDirectory, openSettings: openSettings)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executablePath)
        process.arguments = command.arguments
        var environment = ProcessInfo.processInfo.environment
        command.environment.forEach { key, value in
            environment[key] = value
        }
        environment["TOKENMETER_PAIR_INVITATION"] = invitation?.absoluteString
        process.environment = environment
        process.standardOutput = nil
        process.standardError = nil

        do {
            try process.run()
            self.process = process
        } catch {
            NSSound.beep()
        }
    }

    static func launchCommand(electronDirectory: URL, openSettings: Bool = false) -> MainInterfaceLaunchCommand {
        let path = [
            URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
                .appendingPathComponent(".volta/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ].joined(separator: ":")

        return MainInterfaceLaunchCommand(
            executablePath: "/usr/bin/env",
            arguments: [
                "node",
                electronDirectory.appendingPathComponent("node_modules/electron/cli.js").path,
                electronDirectory.path
            ] + (openSettings ? ["--open-settings"] : []),
            environment: ["PATH": path]
        )
    }

    static func electronDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
        resourceURL: URL? = Bundle.main.resourceURL
    ) -> URL? {
        if let configuredPath = environment["TOKENMETER_ELECTRON_DIR"], !configuredPath.isEmpty {
            let configuredURL = URL(fileURLWithPath: configuredPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: configuredURL.appendingPathComponent("package.json").path) {
                return configuredURL
            }
        }

        if let bundledElectronURL = resourceURL?.appendingPathComponent("Electron", isDirectory: true),
           FileManager.default.fileExists(atPath: bundledElectronURL.appendingPathComponent("package.json").path) {
            return bundledElectronURL
        }

        let workingDirectoryURL = URL(fileURLWithPath: currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Electron", isDirectory: true)
        if FileManager.default.fileExists(atPath: workingDirectoryURL.appendingPathComponent("package.json").path) {
            return workingDirectoryURL
        }

        return nil
    }
}

/// 菜单栏标题的 SwiftUI 绘制层：token 数变化时逐位滚动（numericText）。
struct StatusBarTitleView: View {
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(title)
            .font(Font(StatusBarController.statusTitleFont as CTFont))
            .contentTransition(reduceMotion ? .identity : .numericText())
            .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: title)
    }
}

// 菜单栏额度 cell 的样式族视图（S0 同心双环及其余 15 种）统一在
// MenuBarStyleViews.swift：投影（MenuBarProjection）驱动，样式规则见 spec §3。

/// 品牌折线小标（弹窗 BrandMark 的菜单栏版）：today 数据未加载时替代
/// 「TokenMeter」文字（用户裁定：图标比应用名文案好）。随菜单栏黑白取 primary。
/// size 可调：哨兵/点阵/堆叠条样式用 13pt 作名称前缀位。
struct MenuBarBrandMark: View {
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(Color.primary.opacity(0.9), lineWidth: 1.5)
                .frame(width: 15, height: 15)
            Path { p in
                p.move(to: CGPoint(x: 3.2, y: 9.1))
                p.addLine(to: CGPoint(x: 5.4, y: 5.5))
                p.addLine(to: CGPoint(x: 7.3, y: 8.0))
                p.addLine(to: CGPoint(x: 9.1, y: 4.1))
                p.addLine(to: CGPoint(x: 10.5, y: 9.1))
            }
            .stroke(Color.primary.opacity(0.9), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            .frame(width: 13.5, height: 12.5)
        }
        .frame(width: 16, height: 16)
        .scaleEffect(size / 16)
        .frame(width: size, height: size)
    }
}

/// 按样式分发 cell 渲染：基础族与混合系逐家一 cell；聚合/数字支全家一 cell。
struct MenuBarStyleRouterView: View {
    let projection: MenuBarQuotaModel.MenuBarProjection

    var body: some View {
        HStack(spacing: 9) {
            if projection.usesAggregateStyle {
                if !projection.cells.isEmpty { aggregateQuotas }
                ForEach(projection.accountReadouts, id: \.providerId) { readout in
                    MenuBarBalanceText(balance: readout, includesName: projection.showName)
                }
            } else {
                ForEach(projection.entries) { entry in
                    switch entry {
                    case .account(let readout):
                        MenuBarBalanceText(balance: readout, includesName: projection.showName)
                    case .quota(let cell):
                        HStack(spacing: 4) {
                            if projection.style == .ringdeck || projection.style == .barsdeck {
                                HybridCellView(cell: cell, projection: projection)
                            } else {
                                BasicStyleCellView(cell: cell, projection: projection)
                            }
                            if let pinned = projection.pinnedBalance, pinned.providerId == cell.providerId {
                                MenuBarBalanceText(balance: pinned, includesName: false)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var aggregateQuotas: some View {
        switch projection.style {
        case .grid:
            GridAggregateView(projection: projection)
        case .strip:
            StripAggregateView(projection: projection)
        case .monogram:
            MonogramAggregateView(projection: projection)
        case .sentinel:
            SentinelView(projection: projection)
        case .tagnum:
            TagnumAggregateView(projection: projection)
        case .deck2:
            Deck2AggregateView(projection: projection)
        default:
            EmptyView()
        }
    }
}

private struct MenuBarBalanceText: View {
    let balance: MenuBarQuotaModel.MenuBarProjection.AccountReadout
    let includesName: Bool

    var body: some View {
        Text(includesName ? "\(balance.providerName) \(balance.value)" : balance.value)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(MenuBarToneColor.text)
            .fixedSize()
            .accessibilityLabel(Text(verbatim: balance.accessibilityLabel))
    }
}

/// 菜单栏整体内容：样式化 cell 组 + 组件级今日尾巴（token/花费）。
/// 全空（无 cell 且尾巴隐藏）时退品牌小标。宽度由 applyStatusContent 显式设定。
struct StatusBarContentView: View {
    let projection: MenuBarQuotaModel.MenuBarProjection
    let title: String

    private var tailText: String? {
        if case let .text(text) = projection.tail { return text }
        return nil
    }

    var body: some View {
        HStack(spacing: 9) {
            if !projection.entries.isEmpty { MenuBarStyleRouterView(projection: projection) }
            if let pinned = projection.pinnedBalance, !projection.showsBalanceInline {
                MenuBarBalanceText(balance: pinned, includesName: true)
            }
            if let tailText {
                // 尾巴纯白满亮度（用户裁定：token 量不要灰灰的）。
                StatusBarTitleView(title: tailText)
                    .foregroundStyle(MenuBarToneColor.text)
            } else if projection.entries.isEmpty && projection.pinnedBalance == nil {
                MenuBarBrandMark()
            }
            // 峰谷定价模型的聚合标识，独占最右一块。
            if !projection.peakTiers.isEmpty {
                PeakPhaseBadge(tiers: projection.peakTiers, style: projection.peakBadgeStyle)
            }
        }
    }
}

/// 只负责显示、不拦截鼠标——点击（开弹窗/右键菜单）仍由 NSStatusBarButton 处理。
private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum StatusItemClickAction: Equatable {
    case togglePopover
    case showContextMenu
}

// `NSPopover` 是 final class，没法子类化出一个测试替身；而它的「show」在
// XCTest 的无头环境里（`NSApp.isRunning == false`）会静默不生效，isShown
// 永远是 false，导致没法验证「失活即关闭」这条逻辑。抽出这个协议，测试里
// 注入一个记录调用的替身，绕开对真实 AppKit 渲染管线的依赖。
@MainActor
protocol PopoverPresenting: AnyObject {
    var behavior: NSPopover.Behavior { get set }
    var animates: Bool { get set }
    var isShown: Bool { get }
    var contentSize: NSSize { get set }
    var contentViewController: NSViewController? { get set }
    var appearance: NSAppearance? { get set }
    func show(relativeTo positioningRect: NSRect, of positioningView: NSView, preferredEdge: NSRectEdge)
    func performClose(_ sender: Any?)
}

extension NSPopover: PopoverPresenting {}

@MainActor
final class StatusBarController: NSObject {
    private let store: ProviderStore
    private let resetCards: MenuResetCards
    private let statusItem: NSStatusItem
    private let popover: PopoverPresenting
    private let mainInterfaceLauncher: MainInterfaceLaunching
    private let quitApplication: () -> Void
    private var cancellables: Set<AnyCancellable> = []
    private var titleHosting: NSHostingView<StatusBarContentView>?
    private var globalClickMonitor: Any?
    private var configuredMaxHeight: CGFloat?
    private var currentTitle = "TokenMeter"
    private var projection = MenuBarQuotaModel.MenuBarProjection(
        style: .rings, showName: true, showGlyph: true, showNumber: true,
        windowOrder: .longFirst, entries: [], tail: .hidden, peakTiers: [], peakBadgeStyle: .dotWord
    )

    /// 测试用：当前投影镜像。
    var projectionForTesting: MenuBarQuotaModel.MenuBarProjection { projection }

    /// 菜单栏标题字体：透明的 button.title（管宽度）与 SwiftUI 层（管显示）
    /// 必须同字体两层才对得上；等宽数字避免滚动时横向抖动。
    static let statusTitleFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    init(
        store: ProviderStore,
        mainInterfaceLauncher: MainInterfaceLaunching? = nil,
        quitApplication: (() -> Void)? = nil,
        popover: PopoverPresenting? = nil
    ) {
        self.store = store
        self.resetCards = MenuResetCards(store: store)
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 固定 autosave 身份：无名时系统按 Item-0/Item-1 顺序分配，双实例并存会把
        // 身份挤漂移——Bartender 等按「bundle id + item 名」记显示规则的工具从此
        // 认不出这个 item，直接收进隐藏区（表现为图标凭空消失）。
        self.statusItem.autosaveName = "TokenMeterQuota"
        self.popover = popover ?? NSPopover()
        self.mainInterfaceLauncher = mainInterfaceLauncher ?? ElectronMainInterfaceLauncher()
        self.quitApplication = quitApplication ?? { NSApp.terminate(nil) }

        super.init()

        configureStatusItem()
        configurePopover()
        bindStore()
    }

    func updateTitle(_ title: String) {
        guard let button = statusItem.button else { return }
        // 透明 title 只剩 accessibility/测试镜像的职责：加入额度图形后宽度
        // 不能再靠文字测量，改由 applyStatusContent 按 fittingSize 显式设定。
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: Self.statusTitleFont, .foregroundColor: NSColor.clear]
        )
        currentTitle = title
        applyStatusContent()
    }

    /// 菜单栏内容（额度 cell 组 + token 数字）统一刷新出口：
    /// 更新 SwiftUI 层并按理想尺寸显式设定 item 宽度。
    private func applyStatusContent() {
        guard let hosting = titleHosting else { return }
        hosting.rootView = StatusBarContentView(projection: projection, title: currentTitle)
        // rootView 更新后 intrinsic 需要显式作废再取，否则可能拿到旧值/偏小值，
        // length 偏小会把内容压出省略号（实测）。视图层全 fixedSize 兜底不塌缩。
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        let width = max(hosting.intrinsicContentSize.width, hosting.fittingSize.width)
        statusItem.length = ceil(width) + 8
    }

    /// 测试用：宽度层（透明 title）当前的字符串。
    var titleForTesting: String {
        statusItem.button?.attributedTitle.string ?? ""
    }

    /// 测试用：status item 的 autosave 身份。
    var autosaveNameForTesting: String {
        statusItem.autosaveName
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else {
            return
        }

        button.font = Self.statusTitleFont
        installTitleHosting(on: button)
        // 空 title = 显示品牌图标（今日数据尚未加载;用户裁定图标胜于应用名文案）。
        updateTitle("")
        button.target = self
        button.action = #selector(handleStatusItemClick)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func installTitleHosting(on button: NSStatusBarButton) {
        let hosting = PassthroughHostingView(rootView: StatusBarContentView(projection: projection, title: ""))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            hosting.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
        titleHosting = hosting
    }

    private func configurePopover() {
        popover.behavior = .transient
        configurePopoverChrome()
        NotificationCenter.default.addObserver(
            self, selector: #selector(popoverWillClose), name: NSPopover.willCloseNotification, object: popover
        )

        // `.transient` 理论上会在应用失去激活状态时自动关闭，但 TokenMeter 是
        // LSUIElement（无 Dock 图标的常驻程序）——这类「accessory」应用与常规
        // 应用在「激活/非激活」状态的语义上历来不完全一致，实测点开这个弹窗、
        // 再点进另一个 App（比如仪表盘的 Electron 窗口），弹窗不会自动收起。
        // 显式监听失活通知、手动关掉，不依赖 .transient 自己判断是否该收起。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(closePopoverOnResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
    }

    @objc private func closePopoverOnResignActive() {
        if popover.isShown {
            closePopover()
        }
    }

    /// 关闭的唯一出口：弹窗与全局点击监听一起收。
    private func closePopover() {
        popover.performClose(nil)
        popoverWillClose()
    }

    @objc private func popoverWillClose() {
        resetCards.close()
        removeGlobalClickMonitor()
    }

    /// 失活通知盖不住所有场景：LSUIElement 应用点开弹窗时 app 可能压根没被激活，
    /// 之后点到哪里都等不来 didResignActive（「失活即收起」于是时灵时不灵）。
    /// 全局监听 app 之外的鼠标按下作兜底——只读事件、无需辅助功能权限，
    /// 弹窗内部/状态栏按钮的点击属于本 app，不会走到 global monitor。
    private func installGlobalClickMonitor() {
        guard globalClickMonitor == nil else { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.popover.isShown else { return }
                self.closePopover()
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    /// 测试专用：popover 是 private，用这两个方法间接触发/查看它的状态。
    func showPopoverForTesting() {
        togglePopover()
    }

    var isPopoverShownForTesting: Bool {
        popover.isShown
    }

    private func bindStore() {
        // 额度、外观、今日用量或汇率变化时重建。透明 title 用于宽度和辅助功能。
        store.$providerSnapshots
            .combineLatest(store.$settingsSnapshot, store.$todaySummary, store.$exchangeRate)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _, _ in
                guard let self else { return }
                let next = MenuBarQuotaModel.projection(
                    snapshots: self.store.displayProviderSnapshots,
                    settings: self.store.settingsSnapshot,
                    todaySummary: self.store.todaySummary,
                    peakTiers: self.store.tieredPricingEntries.map {
                        MenuBarQuotaModel.MenuBarProjection.PeakTierEntry(
                            brandName: $0.brandName,
                            modelName: $0.modelName,
                            tier: $0.tier
                        )
                    },
                    displayCurrency: self.store.displayCurrency,
                    usdToCny: self.store.exchangeRate.usdToCny
                )
                guard next != self.projection else { return }
                self.projection = next
                self.updateTitle(next.accessibilityTitle)
            }
            .store(in: &cancellables)
    }

    func statusItemClickAction(for eventType: NSEvent.EventType?) -> StatusItemClickAction {
        eventType == .rightMouseUp ? .showContextMenu : .togglePopover
    }

    func makeContextMenuForTesting() -> NSMenu {
        makeContextMenu()
    }

    @objc private func handleStatusItemClick() {
        switch statusItemClickAction(for: NSApp.currentEvent?.type) {
        case .togglePopover:
            togglePopover()
        case .showContextMenu:
            showContextMenu()
        }
    }

    private func togglePopover() {
        guard let button = statusItem.button else {
            return
        }

        if popover.isShown {
            closePopover()
        } else {
            store.refreshQuotaReport()
            updatePopoverContent(relativeTo: button)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            resetCards.show()
            Task { [weak store] in await store?.reloadDailyNodeSummary() }
            // 主动激活一次，让「失活即收起」的主路径可靠（见 installGlobalClickMonitor 注）。
            NSApp.activate(ignoringOtherApps: true)
            installGlobalClickMonitor()
        }
    }

    private func showContextMenu() {
        guard let button = statusItem.button else {
            return
        }

        let menu = makeContextMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
    }

    private func makeContextMenu() -> NSMenu {
        let strings = store.menuBarStrings
        let menu = NSMenu()

        let openItem = NSMenuItem(
            title: strings(.openApp),
            action: #selector(openMainInterface),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        if store.settingsSnapshot?.menuBarAppearance.pinnedBalanceProviderId != nil {
            let item = NSMenuItem(title: strings("取消固定余额", "Unpin Balance"), action: #selector(clearPinnedBalance), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        // 已发现可安装的新版时，菜单直接给一键更新入口（静默检查的通知也指到这里）。
        if let release = UpdateChecker.pendingRelease,
           UpdateChecker.isNewer(remoteTag: release.tagName, than: UpdateChecker.currentVersion),
           UpdateChecker.installableAssets(from: release.assets) != nil {
            let installItem = NSMenuItem(
                title: strings("更新到 \(release.tagName)", "Update to \(release.tagName)"),
                action: #selector(installPendingUpdate),
                keyEquivalent: ""
            )
            installItem.target = self
            menu.addItem(installItem)
        }
        let updateItem = NSMenuItem(
            title: strings("检查更新…", "Check for Updates…"),
            action: #selector(checkForUpdates),
            keyEquivalent: ""
        )
        updateItem.target = self
        menu.addItem(updateItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: strings("退出 TokenMeter", "Quit TokenMeter"),
            action: #selector(quitTokenMeter),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func openMainInterface() {
        mainInterfaceLauncher.openMainInterface()
    }

    @objc private func clearPinnedBalance() {
        do {
            try store.setPinnedBalanceProvider(nil)
        } catch {
            NSApp.presentError(error)
        }
    }

    @objc private func checkForUpdates() {
        Task { await UpdateChecker.checkInteractively() }
    }

    @objc private func installPendingUpdate() {
        Task { @MainActor in
            guard let release = UpdateChecker.pendingRelease,
                  let assets = UpdateChecker.installableAssets(from: release.assets) else { return }
            await UpdateChecker.runInstall(release: release, assets: assets)
        }
    }

    @objc private func quitTokenMeter() {
        quitApplication()
    }

    /// 启动时用已有统计预排一次版，首次点击即可沿用。窗口仍由菜单按钮打开。
    func preparePopover() {
        guard popover.contentViewController == nil, let button = statusItem.button else { return }
        updatePopoverContent(relativeTo: button)
        guard let view = popover.contentViewController?.view else { return }
        view.setFrameSize(popover.contentSize)
        view.layoutSubtreeIfNeeded()
    }

    private func updatePopoverContent(relativeTo button: NSStatusBarButton?) {
        let screenHeight = button?.window?.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 820
        let maxHeight = max(360, screenHeight - 96)
        guard configuredMaxHeight != maxHeight else { return }
        configuredMaxHeight = maxHeight
        let size = (width: CGFloat(378), initialHeight: min(maxHeight, estimatedContentHeight()), maxHeight: maxHeight)
        popover.contentSize = NSSize(width: size.width, height: size.initialHeight)
        let hosting = NSHostingController(
            rootView: PopoverView(
                store: store,
                resetCards: resetCards,
                initialPanelHeight: size.initialHeight,
                maxPanelHeight: size.maxHeight,
                onPreferredHeightChange: { [weak self] height in
                    self?.updatePopoverHeight(height)
                },
                onOpenMainInterface: { [weak self] in
                    self?.closePopover()
                    self?.mainInterfaceLauncher.openMainInterface()
                },
                onOpenSettings: { [weak self] in
                    self?.closePopover()
                    self?.mainInterfaceLauncher.openSettings()
                },
                onThemeChange: { [weak self] in
                    self?.applyPopoverAppearance()
                }
            )
        )
        // 不用 sizingOptions=[.preferredContentSize]：实测它让 readHeight 的
        // preference 只在首轮探测布局投递一次（content 恒 0、header 报 0），
        // 高度永远停在打开瞬间的估值上、随数据状态在 ~607/~886 间跳。
        // 高度统一走手动通道：readHeight 实测 → onPreferredHeightChange → contentSize。
        popover.contentViewController = hosting
    }

    /// NSPopover 的系统 chrome（外框材质）跟随弹窗主题——否则深色面板外面
    /// 套一圈系统浅色边，颜色对不上。
    private func configurePopoverChrome() {
        popover.animates = false
        applyPopoverAppearance()
    }

    private func applyPopoverAppearance() {
        let isLight = UserDefaults.standard.string(forKey: "menubarTheme") == "light"
        popover.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
    }

    private func updatePopoverHeight(_ height: CGFloat) {
        let currentSize = popover.contentSize
        guard abs(currentSize.height - height) > 0.5 else {
            return
        }

        popover.contentSize = NSSize(width: currentSize.width, height: height)
    }

    /// 打开瞬间的初始高度估值——只求接近，弹窗渲染后 readHeight 的实测值
    /// 立刻修正（PopoverView.panelHeight 跟随内容）。估得越准，首帧跳变越小。
    private func estimatedContentHeight() -> CGFloat {
        let chrome: CGFloat = 192 + 50   // 吸顶头部（PanelHead+Today+SourceLine）+ 底栏
        var height = chrome + 18         // 滚动区上下留白

        if store.settingsSnapshot?.menuBarAppearance.showPeakSection != false {
            let rows = store.peakPricingRows.filter { $0.tier.phase(at: Date()) != .notYetEffective }
            if !rows.isEmpty { height += 45 + CGFloat(rows.count) * 27 }
        }
        let machines = store.dailyNodeSummary?.visibleMachines.count ?? 0
        let agents = PopoverUsageList.agents.savedRowCount(store.dailyAgents.count)
        let models = PopoverUsageList.models.savedRowCount(store.dailyModels?.rows.count ?? 0)
        let sections = [machines, agents, models].filter { $0 > 0 }
        if !sections.isEmpty {
            height += 17 + CGFloat(machines + agents + models + sections.count) * 19
            height += CGFloat(sections.count - 1) * 4
        }
        if models > 0 {
            height += 25   // 合计行和分隔线
        }
        if (store.dailyModels?.total.unknownCost ?? 0) > 0 {
            height += 22
        }

        let snapshots = store.displayProviderSnapshots
        if !snapshots.isEmpty {
            // 订阅额度手风琴：默认第一家展开、其余只剩 summaryRow（约 40）。
            height += 45
            height += estimatedCardHeight(snapshots[0])
            height += CGFloat(max(0, snapshots.count - 1)) * 48
        }
        return height
    }

    private func estimatedCardHeight(_ snapshot: ProviderUsageSnapshot) -> CGFloat {
        var height: CGFloat = 24 + 26

        if snapshot.groups.isEmpty {
            height += 12 + 22
        } else {
            height += 12
            height += estimatedGroupHeight(
                snapshot.groups[0],
                providerTitle: snapshot.displayName,
                hidesSingleGroupTitle: snapshot.groups.count == 1
            )

            let secondaryGroups = Array(snapshot.groups.dropFirst())
            if !secondaryGroups.isEmpty {
                height += 10 + 16
                height += secondaryGroups.reduce(CGFloat(0)) { total, group in
                    total + estimatedGroupHeight(group, providerTitle: snapshot.displayName, hidesSingleGroupTitle: false)
                }
                height += CGFloat(max(0, secondaryGroups.count - 1)) * 9
            }
        }

        if snapshot.providerId == "codex", (snapshot.resetCredits?.availableCount ?? 0) > 0 {
            height += 8 + 47
        }

        return height
    }

    private func estimatedGroupHeight(
        _ group: UsageGroup,
        providerTitle: String,
        hidesSingleGroupTitle: Bool
    ) -> CGFloat {
        var height: CGFloat = 0
        if !hidesSingleGroupTitle && group.title != providerTitle {
            height += 20
        }

        let itemCount = group.items.count
        if itemCount > 0 {
            height += CGFloat(itemCount) * 32
            height += CGFloat(max(0, itemCount - 1)) * 6
        }
        return height
    }
}
