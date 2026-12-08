import AppKit
import Combine
import TokenMeterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: ProviderStore?
    private var statusBarController: StatusBarController?
    private var refreshTimer: Timer?
    private var liveSessionTimer: Timer?
    private var logWatcher: LocalLogDirectoryWatcher?
    private var watchedScanTask: Task<Void, Never>?
    private var pendingLogRoots: Set<Int64> = []
    private var accountWatcher: SnapshotWatcher?
    private var usageWatcher: SnapshotWatcher?
    private let mainInterface = ElectronMainInterfaceLauncher()
    private var exchangeRateTimer: Timer?
    private var pricingRefreshTimer: Timer?
    private var startupTask: Task<Void, Never>?
    private var ipcServer: TokenMeterIPCServer?
    private let usageNotificationCenter: UsageNotificationDelivering
    private var cancellables: Set<AnyCancellable> = []
    private var isTerminating = false
    /// 测试可替换，避免 AppDelegate 生命周期测试访问真实网络。
    var refreshPricingSnapshot: () async -> PricingSnapshotUpdateOutcome = {
        await PricingSnapshotUpdater.refreshIfDue()
    }

    override init() {
        usageNotificationCenter = UsageNotificationCenter()
        super.init()
    }

    init(usageNotificationCenter: UsageNotificationDelivering) {
        self.usageNotificationCenter = usageNotificationCenter
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        isTerminating = false
        Task.detached(priority: .utility) { DesktopNode.installIfNeeded() }
        let store = ProviderStore(notificationCenter: usageNotificationCenter)
        store.seedDefaultScanRoots()
        self.store = store
        self.statusBarController = StatusBarController(store: store, mainInterfaceLauncher: mainInterface)
        accountWatcher = SnapshotWatcher(file: store.accountFeed.snapshotURL) { [weak store] in
            Task { @MainActor in await store?.reloadAccountSnapshots(fromFileChange: true) }
        }
        usageWatcher = SnapshotWatcher(file: DesktopNode.summaryURL(in: DesktopNode.directory)) { [weak store] in
            Task { @MainActor in await store?.reloadDailyNodeSummary() }
        }
        let ipcServer = TokenMeterIPCServer(store: store)
        try? ipcServer.start()
        self.ipcServer = ipcServer
        ipcServer.onAgentSessionEvent = { [weak self] in self?.updateLiveSessionTimer() }
        ipcServer.reapAgentSessions()
        updateLiveSessionTimer()
        bindLogWatcher(to: store)

        startupTask?.cancel()
        startupTask = Task { [weak self] in
            guard let self, !Task.isCancelled,
                  let store = self.store,
                  let ipcServer = self.ipcServer else { return }
            await store.reloadAccountSnapshots()
            guard !Task.isCancelled else { return }
            store.refreshQuotaReport()
            await store.reloadTodaySummary()
            guard !Task.isCancelled else { return }
            self.statusBarController?.preparePopover()
            await store.refreshNotificationAuthorizationState()
            guard !Task.isCancelled else { return }
            let pricingOutcome = await self.refreshPricingSnapshot()
            guard !Task.isCancelled, !self.isTerminating else { return }
            if pricingOutcome == .updated {
                store.reloadPricingMetadata()
            }
            self.schedulePricingRefreshTimer(after: self.nextPricingRefreshDelay(for: pricingOutcome))
            guard !Task.isCancelled else { return }
            await store.refreshScheduledLocalIndex()
            guard !Task.isCancelled else { return }
            await store.refreshExchangeRate()
            guard !Task.isCancelled else { return }
            ipcServer.broadcastDataChanged()
        }

        scheduleRefreshTimer(interval: refreshInterval(for: store.settingsSnapshot))
        scheduleExchangeRateTimer()
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .sink { [weak store] _ in
                Task { @MainActor in await store?.reloadTodaySummary() }
            }
            .store(in: &cancellables)
        bindSettingsTimer(to: store)
        bindHooksInstaller(to: store)
        // 静默更新检查（24h 节流）：有新版发系统通知；手动入口在右键菜单。
        UpdateChecker.autoCheckIfDue()
    }

    /// enabledAgentKinds 一变（含启动的首个快照）就对账 hooks 装卸：
    /// 开 = 注入上报条目，关 = 移除。sync 幂等，多跑无害。
    private func bindHooksInstaller(to store: ProviderStore) {
        let installer = AgentHooksInstaller.bundled()
        store.$settingsSnapshot
            .compactMap { $0?.enabledAgentKinds }
            .removeDuplicates()
            .sink { kinds in
                installer.sync(enabledKinds: Set(kinds))
            }
            .store(in: &cancellables)
    }

    private func bindLogWatcher(to store: ProviderStore) {
        let watcher = LocalLogDirectoryWatcher { [weak self] ids in
            Task { @MainActor in self?.scheduleWatchedScan(ids) }
        }
        logWatcher = watcher
        store.$settingsSnapshot
            .sink { [weak self] settings in self?.updateLogWatcher(settings: settings) }
            .store(in: &cancellables)
    }

    private func updateLogWatcher(settings: SettingsSnapshot?) {
        if let roots = try? store?.watchedLogRoots(settings: settings) {
            logWatcher?.update(roots: roots)
        }
    }

    private func scheduleWatchedScan(_ ids: Set<Int64>) {
        guard !isTerminating, let store, !store.isScanPaused else { return }
        pendingLogRoots.formUnion(ids)
        guard watchedScanTask == nil else { return }
        watchedScanTask = Task { [weak self] in
            guard let self else { return }
            defer { self.watchedScanTask = nil }
            while !Task.isCancelled && !self.pendingLogRoots.isEmpty {
                let ids = self.pendingLogRoots
                self.pendingLogRoots.removeAll()
                let result = await store.refreshLocalAgentIndex(rootIDs: ids)
                guard !Task.isCancelled else { return }
                if result.changed { self.ipcServer?.broadcastDataChanged() }
                if result.busy {
                    // 保留扫描进行中抵达的文件事件，与外部索引器共用扫描锁。
                    self.pendingLogRoots.formUnion(ids)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func updateLiveSessionTimer() {
        guard store?.hasActiveAgentSessions == true else {
            liveSessionTimer?.invalidate()
            liveSessionTimer = nil
            return
        }
        guard liveSessionTimer == nil else { return }
        liveSessionTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.ipcServer?.reapAgentSessions()
                self?.updateLiveSessionTimer()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.count == 1, let url = urls.first, ElectronMainInterfaceLauncher.isPairingInvitation(url) else { return }
        mainInterface.openPairingInvitation(url)
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        startupTask?.cancel()
        startupTask = nil
        ipcServer?.stop()
        refreshTimer?.invalidate()
        liveSessionTimer?.invalidate()
        liveSessionTimer = nil
        logWatcher = nil
        watchedScanTask?.cancel()
        pendingLogRoots.removeAll()
        accountWatcher = nil
        usageWatcher = nil
        exchangeRateTimer?.invalidate()
        pricingRefreshTimer?.invalidate()
        cancellables.removeAll()
    }

    private func bindSettingsTimer(to store: ProviderStore) {
        store.$settingsSnapshot
            .dropFirst()
            .map { [weak self] snapshot in
                self?.refreshInterval(for: snapshot) ?? 300
            }
            .removeDuplicates()
            .sink { [weak self] interval in
                self?.scheduleRefreshTimer(interval: interval)
            }
            .store(in: &cancellables)
    }

    private func scheduleRefreshTimer(interval: TimeInterval) {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateLogWatcher(settings: self?.store?.settingsSnapshot)
                await self?.store?.reloadAccountSnapshots()
                await self?.store?.refreshScheduledLocalIndex()
                self?.ipcServer?.broadcastDataChanged()
            }
        }
    }

    /// 汇率每 6 小时试一次（provider 内部有 24h 新鲜窗口，过期才真的联网），
    /// 失败静默退回缓存/兜底，不影响额度显示。
    private func scheduleExchangeRateTimer() {
        exchangeRateTimer?.invalidate()
        exchangeRateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.store?.refreshExchangeRate()
            }
        }
    }

    /// 成功后按快照检查周期排程，网络或校验失败时提前重试。
    /// 新快照落盘后立即跑一轮本地索引，扫描器只重算变价模型。
    private func schedulePricingRefreshTimer(after delay: TimeInterval) {
        guard !isTerminating else { return }
        pricingRefreshTimer?.invalidate()
        pricingRefreshTimer = Timer.scheduledTimer(withTimeInterval: max(60, delay), repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let outcome = await self.refreshPricingSnapshot()
                guard !Task.isCancelled, !self.isTerminating else { return }
                if outcome == .updated {
                    self.store?.reloadPricingMetadata()
                    await self.store?.refreshScheduledLocalIndex()
                    self.ipcServer?.broadcastDataChanged()
                }
                self.schedulePricingRefreshTimer(after: self.nextPricingRefreshDelay(for: outcome))
            }
        }
    }

    private func nextPricingRefreshDelay(for outcome: PricingSnapshotUpdateOutcome) -> TimeInterval {
        outcome == .failed ? 15 * 60 : PricingSnapshotUpdater.timeUntilNextCheck()
    }

    private func refreshInterval(for snapshot: SettingsSnapshot?) -> TimeInterval {
        TimeInterval(snapshot?.autoRefreshSeconds ?? 300)
    }
}
