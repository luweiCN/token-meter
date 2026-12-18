import Foundation
import Observation
import WidgetKit

struct DeviceUsageReading: Codable, Sendable {
    let sourceID: String
    let deviceID: String
    let range: UsageRange
    let readAt: Date
    let refreshedAt: Date
    let report: UsageReport
}

@MainActor
@Observable
final class MobileModel {
    private(set) var snapshot: UsageSnapshot?
    private(set) var sources: [PairedSource] = []
    private(set) var isRefreshing = false
    private(set) var isLoaded = false
    private(set) var sourcesLoaded = false
    private(set) var isRemoving = false
    private(set) var issue: String?
    private(set) var insightIssue: String?
    private(set) var isLoadingActivity = false
    private(set) var activityIssue: String?
    private(set) var pendingSourceID: String?
    private(set) var lastReads = UserDefaults.standard.dictionary(forKey: "mobile-source-reads") as? [String: Date] ?? [:]
    private(set) var quotaPlanEstimates: [QuotaPlanEstimateKey: CachedQuotaPlanEstimate] = [:]
    private(set) var livePlanResults: [QuotaPlanRequestKey: QuotaPlanLiveResult] = [:]

    var awaitsFirstReading: Bool { snapshot == nil && (!isLoaded || isRefreshing) }
    let client = DeviceClient()
    let paths = MobilePaths()
    let codexResets = CodexResets()
    let codexAuto = CodexAutoSettings()

    var autoSource: PairedSource? {
        guard !isRemoving, pendingSourceID == nil || pendingSourceID == snapshot?.sourceID else { return nil }
        if let id = snapshot?.sourceID { return sources.first { $0.id == id } }
        return sources.count == 1 ? sources.first : nil
    }

    private let cache = SnapshotStore.application
    private let insightFile = URL.applicationSupportDirectory.appending(path: "usage-insights.json")
    private let deviceReadingFile = URL.applicationSupportDirectory.appending(path: "device-readings.json")
    private let planEstimateStore = QuotaPlanEstimateStore.application
    private var deviceReadings: [DeviceUsageReading] = []
    private var savedInsights: UsageInsights?
    private var localCacheLoaded = false
    private var insightRequest: UUID?
    private var activityRequest: UUID?
    private var generation = 0
    @ObservationIgnored private var snapshotWriteRevision = 0
    @ObservationIgnored private var inFlightPlanTasks: [QuotaPlanRequestKey: (id: UUID, task: Task<Void, Never>)] = [:]

    var insights: UsageInsights? {
        guard let savedInsights, let snapshot,
              savedInsights.sourceID == snapshot.sourceID, savedInsights.day == snapshot.day else { return nil }
        return savedInsights
    }

    var activityDays: [UsageDayReading] {
        insights?.days ?? snapshot?.dailyReadings ?? []
    }

    var widgetSnapshot: UsageSnapshot? {
        guard var snapshot else { return nil }
        if let insights {
            snapshot.dailyReadings = insights.days
            snapshot.historyReadAt = insights.readAt
        }
        return snapshot
    }

    func refresh(preferred: String? = nil, refreshResetCards: Bool = false) async {
        guard !isRemoving, preferred != nil || !isRefreshing else { return }
        if let preferred, preferred != snapshot?.sourceID {
            codexResets.invalidate(in: self, reason: .sourceChanged)
            codexAuto.invalidate()
            codexAuto.entry = nil
        }
        generation += 1
        let revision = generation
        var received = false
        isRefreshing = true
        pendingSourceID = preferred
        issue = nil
        defer {
            if generation == revision {
                isRefreshing = false
                pendingSourceID = nil
                if received {
                    codexResets.refresh(in: self, official: refreshResetCards)
                } else if !Task.isCancelled {
                    codexResets.invalidate(in: self, reason: .disconnected)
                }
            }
        }

        do {
            let connected = try await loadSourcesWithInitialRetry()
            try Task.checkCancellation()
            guard generation == revision else { return }
            sourcesLoaded = true
            isLoaded = true
            sources = connected
            let allowed = Set(connected.map(\.id))
            paths.retain(allowed)

            if !localCacheLoaded {
                savedInsights = try? JSONDecoder().decode(UsageInsights.self, from: Data(contentsOf: insightFile))
                deviceReadings = (try? JSONDecoder().decode([DeviceUsageReading].self, from: Data(contentsOf: deviceReadingFile))) ?? []
                quotaPlanEstimates = planEstimateStore.load()
                localCacheLoaded = true
            }

            let currentSnapshot = snapshot
            let diskSnapshot = await Task.detached(priority: .utility) {
                SnapshotStore.readApplicationSnapshot(allowed: allowed, current: currentSnapshot)
            }.value
            try Task.checkCancellation()
            guard generation == revision else { return }

            if let savedInsights, !allowed.contains(savedInsights.sourceID) { try? clearInsights() }
            if let current = snapshot, !allowed.contains(current.sourceID) {
                codexResets.invalidate(in: self, reason: .sourceChanged)
                codexAuto.invalidate()
                codexAuto.remove(source: current.sourceID)
                codexAuto.entry = nil
                try? WidgetConnections.shared?.remove(current.sourceID)
                try? clearSnapshot(for: current.sourceID)
            }
            purgeUnauthorizedDiskSnapshots(allowed: allowed)

            if let diskSnapshot {
                snapshot = diskSnapshot
            }
            syncLivePlanStateWithSnapshot()
            if let snapshot {
                if (lastReads[snapshot.sourceID] ?? .distantPast) < snapshot.receivedAt {
                    lastReads[snapshot.sourceID] = snapshot.receivedAt
                    storeLastReads()
                }
                if let source = connected.first(where: { $0.id == snapshot.sourceID }) {
                    prepareWidgetConnection(source)
                }
            }
            if deviceReadings.contains(where: { !allowed.contains($0.sourceID) }) {
                deviceReadings.removeAll { !allowed.contains($0.sourceID) }
                try? saveDeviceReadings()
            }
            let retainedReads = lastReads.filter { allowed.contains($0.key) }
            if retainedReads.count != lastReads.count {
                lastReads = retainedReads
                storeLastReads()
            }
            let savedPlans = LocalQuotaPlan.read(UserDefaults.standard.data(forKey: LocalQuotaPlan.storageKey) ?? Data())
            retainQuotaPlanEstimates(allowed: allowed, plans: savedPlans)
        } catch is CancellationError {
            return
        } catch {
            isLoaded = true
            issue = tr("无法读取本机的连接。请稍后重试。")
            return
        }

        let target = preferred ?? snapshot?.sourceID
        let candidates = sources.filter { target == nil || $0.id == target }
        let day = UsageDay.key(at: .now)
        var lastAttemptStartedAt = Date.now
        for source in candidates {
            let fetchStartedAt = Date.now
            lastAttemptStartedAt = fetchStartedAt
            do {
                var report = try await readReports(source: source.id, ranges: [UsageRange(from: day, to: day)], quotaEstimates: true)[0]
                let fetchedLiveDetails = report.hasLiveQuotaDetails
                let widgetReading = await readAuthorizedWidgetReading(for: source.id)
                try Task.checkCancellation()
                guard generation == revision else { return }
                let previousApp = snapshot.flatMap { $0.sourceID == source.id ? $0 : nil }
                let detailsAt = previousApp?.liveQuotaDetailsRequestedAt
                if let previousApp {
                    report.preserveNewerQuotaReadings(
                        from: previousApp.report, sameDay: previousApp.day == day,
                        preferMatchingDetails: (detailsAt ?? .distantPast) > fetchStartedAt
                    )
                }
                report.reconcileCodexWeekReplicas(preservingFrom: previousApp?.report)
                let history = savedInsights.flatMap { $0.sourceID == source.id && $0.day <= day ? $0 : nil }
                var fresh = UsageSnapshot(
                    sourceID: source.id, sourceName: source.name, day: day,
                    receivedAt: .now,
                    quotaDetailsRequestedAt: fetchedLiveDetails ? max(fetchStartedAt, detailsAt ?? .distantPast) : nil,
                    report: report,
                    dailyReadings: history?.days, historyReadAt: history?.readAt
                )
                if let widgetReading, widgetReading.sourceID == source.id {
                    fresh = SnapshotStore.mergeSnapshots(fresh, widgetReading)
                }
                snapshot = fresh
                syncLivePlanStateWithSnapshot()
                received = true
                lastReads[source.id] = fresh.receivedAt
                storeLastReads()
                prepareWidgetConnection(source)
                do {
                    if try await persistSnapshot(fresh) { reloadWidgets() }
                } catch {
                    if generation == revision { issue = tr("已读取用量。无法更新离线缓存或小组件。") }
                }
                return
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == revision else { return }
            }
        }
        guard !candidates.isEmpty || preferred != nil else { return }
        if let snapshot, let preferred, preferred != snapshot.sourceID {
            issue = tr("无法读取该来源，仍显示「\(String(describing: snapshot.sourceName))」的用量。")
            return
        }
        if var saved = snapshot {
            if let widgetReading = await readAuthorizedWidgetReading(for: saved.sourceID),
               widgetReading.sourceID == saved.sourceID,
               generation == revision, !Task.isCancelled {
                let widgetSupersedesSaved = !widgetReading.isQuotaOverlay &&
                    (saved.day != widgetReading.day ||
                        (widgetReading.requestedAt.map { saved.receivedAt < $0 } ?? true))
                if widgetSupersedesSaved,
                   widgetReading.receivedAt >= lastAttemptStartedAt,
                   widgetReading.day == day, widgetReading.offlineSince == nil {
                    let merged = SnapshotStore.mergeSnapshots(saved, widgetReading)
                    snapshot = merged
                    syncLivePlanStateWithSnapshot()
                    received = true
                    if (lastReads[merged.sourceID] ?? .distantPast) < merged.receivedAt {
                        lastReads[merged.sourceID] = merged.receivedAt
                        storeLastReads()
                    }
                    if (try? await persistSnapshot(widgetSnapshot ?? merged)) == true { reloadWidgets() }
                    return
                }
                saved = SnapshotStore.mergeSnapshots(saved, widgetReading)
            }
            guard generation == revision, !Task.isCancelled else { return }
            issue = tr("请让来源设备上线，再重试读取。")
            if saved.offlineSince == nil {
                saved.offlineSince = .now
                snapshot = saved
                syncLivePlanStateWithSnapshot()
                if (try? await persistSnapshot(widgetSnapshot ?? saved)) == true { reloadWidgets() }
            } else {
                snapshot = saved
                syncLivePlanStateWithSnapshot()
            }
            return
        }
        issue = tr("请让来源设备上线，再重试读取。")
    }

    private func storeLastReads() {
        UserDefaults.standard.set(lastReads, forKey: "mobile-source-reads")
    }

    func remove(_ source: PairedSource) async {
        guard !isRemoving else { return }
        if snapshot?.sourceID == source.id {
            codexResets.invalidate(in: self, reason: .sourceChanged)
            codexAuto.invalidate()
            codexAuto.entry = nil
        }
        isRemoving = true
        generation += 1
        isRefreshing = false
        defer { isRemoving = false }
        do {
            try WidgetConnections.shared?.remove(source.id)
            if savedInsights?.sourceID == source.id { try clearInsights() }
            try clearSnapshot(for: source.id)
            if deviceReadings.contains(where: { $0.sourceID == source.id }) {
                deviceReadings.removeAll { $0.sourceID == source.id }
                try saveDeviceReadings()
            }
            try await client.remove(source.id)
            codexResets.removeReadings(for: source.id)
            codexAuto.remove(source: source.id)
            removeQuotaPlanEstimates(source: source.id)
            sources.removeAll { $0.id == source.id }
            paths.retain(Set(sources.map(\.id)))
            lastReads[source.id] = nil
            storeLastReads()
            issue = nil
        } catch {
            issue = tr("无法移除这条连接。请稍后重试。")
            return
        }
        isRemoving = false
        await refresh()
    }

    private func readReports(source id: String, device: String = "", ranges: [UsageRange],
                             quotaEstimates: Bool = false) async throws -> [UsageReport] {
        guard let source = sources.first(where: { $0.id == id }) else { throw CancellationError() }
        let ticket = paths.readPlan(for: source)
        let batch = try await client.reports(source: id, device: device, ranges: ranges, plan: ticket.plan,
                                             quotaEstimates: quotaEstimates)
        try Task.checkCancellation()
        guard sources.contains(where: { $0.id == id }) else { throw CancellationError() }
        paths.accept(batch, for: source, revision: ticket.revision, startedAt: ticket.startedAt)
        guard let reports = batch.reports, reports.count == ranges.count else {
            if ranges.contains(where: \.hasTime), batch.error == "HTTP 400" { throw DeviceReadingError.unsupportedTime }
            throw ReadingError(message: batch.error ?? tr("来源设备返回的日期范围不完整。"))
        }
        if zip(ranges, reports).contains(where: { $0.0.hasTime && $0.1.timePrecision == nil }) {
            throw DeviceReadingError.unsupportedTime
        }
        return reports
    }

    private struct ReadingError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func previewQuotaPlan(source id: String, request: QuotaPlanRequest) async throws -> QuotaPlanResponse {
        guard let source = sources.first(where: { $0.id == id }), snapshot?.sourceID == id,
              snapshot?.offlineSince == nil else {
            throw QuotaPlanPreviewError.transient(tr("连接此方案的来源后读取估算。"))
        }
        let ticket = paths.readPlan(for: source)
        let result: PathReadBatch<QuotaPlanResponse>
        do {
            result = try await client.previewQuotaPlan(source: id, request: request, paths: ticket.plan)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if error.localizedDescription.contains("authorization") {
                throw QuotaPlanPreviewError.invalidated(tr("请更新 Mac 的 TokenMeter 并检查配对授权。"))
            }
            throw QuotaPlanPreviewError.transient(tr("暂时无法读取 Mac 的额度估算。"))
        }
        try Task.checkCancellation()
        guard snapshot?.sourceID == id, sources.contains(where: { $0.id == id }) else { throw CancellationError() }
        paths.accept(result, for: source, revision: ticket.revision, startedAt: ticket.startedAt)
        if let response = result.reports?.first { return response }
        let unauthorized = result.error == "HTTP 405" || result.error == "HTTP 403" ||
            (result.checks?.contains(where: { $0.status == .unauthorized || $0.status == .mismatch }) == true &&
             result.checks?.contains(where: { $0.status == .available }) != true)
        if unauthorized {
            throw QuotaPlanPreviewError.invalidated(tr("请更新 Mac 的 TokenMeter 并检查配对授权。"))
        }
        if result.error == "HTTP 404" || result.error == "HTTP 400" {
            throw QuotaPlanPreviewError.invalidated(tr("来源的账号或参考额度已更新。请刷新后重试。"))
        }
        throw QuotaPlanPreviewError.transient(tr("暂时无法读取 Mac 的额度估算。"))
    }

    func quotaPlanDisplayState(
        plan: LocalQuotaPlan,
        configuration: LocalQuotaPlan.Configuration,
        quota: UsageReport.Quota?,
        window: UsageReport.Quota.Window?,
        at date: Date,
        offlineMessage: String = tr("连接此方案的来源后读取估算。")
    ) -> QuotaPlanDisplayState {
        if configuration.target.window != nil, let window, window.hasReset(at: date) {
            return QuotaPlanDisplayState(
                result: .unavailable(tr("重置后尚未收到新读数")),
                cachedAt: nil,
                matchesCurrentReading: false,
                needsRefresh: false
            )
        }
        guard let snapshot, snapshot.sourceID == plan.source,
              sources.contains(where: { $0.id == plan.source }),
              let context = quotaPlanContext(
                plan: plan, configuration: configuration, quota: quota, window: window, snapshot: snapshot
              ) else {
            return QuotaPlanDisplayState(
                result: .unavailable(offlineMessage),
                cachedAt: nil,
                matchesCurrentReading: false,
                needsRefresh: false
            )
        }
        let online = snapshot.offlineSince == nil
        let live = livePlanResults[context.requestKey]
        let cached = context.confirmedCacheKey.flatMap { quotaPlanEstimates[$0] }.flatMap { entry in
            entry.isValid(in: snapshot, quota: quota, window: window, configuration: configuration, at: date) ? entry : nil
        }

        if case .estimate(let estimate) = live,
           CachedQuotaPlanEstimate.isUsableEstimate(estimate, entries: configuration.entries) {
            let stale = snapshot.isStale(at: date)
            return QuotaPlanDisplayState(
                result: .estimate(estimate),
                cachedAt: stale ? (context.readingObservedAt ?? snapshot.receivedAt) : nil,
                matchesCurrentReading: true,
                needsRefresh: false
            )
        }
        if case .invalidated(let message) = live {
            return QuotaPlanDisplayState(
                result: .unavailable(message),
                cachedAt: nil,
                matchesCurrentReading: false,
                needsRefresh: false
            )
        }
        if let cached {
            let fresh = cached.isFresh(
                in: snapshot,
                readingObservedAt: context.readingObservedAt,
                readingRemainingPercent: window?.remainingPercent,
                budgetMicros: context.budgetMicros,
                at: date
            )
            let matchesReading = cached.matchesReading(
                observedAt: context.readingObservedAt,
                remainingPercent: window?.remainingPercent,
                budgetMicros: context.budgetMicros
            )
            let needsRefresh = online && !fresh && live == nil
            return QuotaPlanDisplayState(
                result: .estimate(cached.estimate),
                cachedAt: fresh ? nil : cached.displayTimestamp,
                matchesCurrentReading: fresh || matchesReading,
                needsRefresh: needsRefresh
            )
        }
        if case .transientFailure(let message) = live {
            return QuotaPlanDisplayState(
                result: .unavailable(message),
                cachedAt: nil,
                matchesCurrentReading: false,
                needsRefresh: false
            )
        }
        if !online {
            return QuotaPlanDisplayState(
                result: .unavailable(offlineMessage),
                cachedAt: nil,
                matchesCurrentReading: false,
                needsRefresh: false
            )
        }
        return QuotaPlanDisplayState(
            result: nil,
            cachedAt: nil,
            matchesCurrentReading: false,
            needsRefresh: true
        )
    }

    func ensureQuotaPlanEstimate(
        plan: LocalQuotaPlan,
        configuration: LocalQuotaPlan.Configuration,
        quota: UsageReport.Quota?,
        window: UsageReport.Quota.Window?,
        at date: Date,
        force: Bool = false
    ) {
        guard let snapshot, snapshot.sourceID == plan.source, snapshot.offlineSince == nil,
              sources.contains(where: { $0.id == plan.source }),
              let context = quotaPlanContext(
                plan: plan, configuration: configuration, quota: quota, window: window, snapshot: snapshot
              ) else { return }
        if configuration.target.window != nil, let window, window.hasReset(at: date) { return }
        let requestKey = context.requestKey
        if !force {
            if livePlanResults[requestKey] != nil { return }
            if let confirmedKey = context.confirmedCacheKey,
               let cached = quotaPlanEstimates[confirmedKey],
               cached.isValid(in: snapshot, quota: quota, window: window, configuration: configuration, at: date),
               cached.isFresh(
                in: snapshot,
                readingObservedAt: context.readingObservedAt,
                readingRemainingPercent: window?.remainingPercent,
                budgetMicros: context.budgetMicros,
                at: date
               ) {
                livePlanResults[requestKey] = .estimate(cached.estimate)
                return
            }
        }
        if inFlightPlanTasks[requestKey] != nil { return }
        if force { livePlanResults.removeValue(forKey: requestKey) }

        let token = UUID()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runQuotaPlanFetch(requestKey: requestKey, token: token, plan: plan, configuration: configuration)
        }
        inFlightPlanTasks[requestKey] = (id: token, task: task)
    }

    func retryQuotaPlanEstimates(planID: UUID) {
        livePlanResults = livePlanResults.filter { key, value in
            guard key.cacheKey.planID == planID else { return true }
            if case .estimate = value { return true }
            return false
        }
    }

    private func quotaPlanContext(
        plan: LocalQuotaPlan,
        configuration: LocalQuotaPlan.Configuration,
        quota: UsageReport.Quota?,
        window: UsageReport.Quota.Window?,
        snapshot: UsageSnapshot
    ) -> (requestKey: QuotaPlanRequestKey, confirmedCacheKey: QuotaPlanEstimateKey?, readingObservedAt: Date?, budgetMicros: Int64?)? {
        guard let liveKey = QuotaPlanEstimateKey.make(
            sourceID: plan.source,
            plan: plan,
            configuration: configuration,
            report: snapshot.report,
            quota: quota,
            window: window,
            allowUnconfirmed: true
        ) else { return nil }
        let confirmedKey = QuotaPlanEstimateKey.make(
            sourceID: plan.source,
            plan: plan,
            configuration: configuration,
            report: snapshot.report,
            quota: quota,
            window: window,
            allowUnconfirmed: false
        )
        let readingObservedAt: Date? = if let window, let quota {
            quota.observed(window)
        } else if liveKey.isBalance {
            quota?.observation
        } else {
            nil
        }
        let budgetMicros: Int64? = if let window {
            window.projection?.fullCostMicros
        } else if liveKey.isBalance {
            quota?.balanceEstimate?.costMicros
        } else {
            nil
        }
        let requestKey = QuotaPlanRequestKey(
            cacheKey: liveKey,
            snapshotReceivedAt: snapshot.receivedAt,
            readingObservedAt: readingObservedAt,
            reviewCutoff: liveKey.provider == "antigravity" ? window?.reviewCutoff : nil,
            budgetMicros: budgetMicros
        )
        return (requestKey, confirmedKey, readingObservedAt, budgetMicros)
    }

    private func verifyLivePlanContext(
        for requestKey: QuotaPlanRequestKey,
        token: UUID,
        at now: Date
    ) -> (snapshot: UsageSnapshot, quota: UsageReport.Quota?, window: UsageReport.Quota.Window?, isConfirmed: Bool)? {
        guard inFlightPlanTasks[requestKey]?.id == token else { return nil }
        let key = requestKey.cacheKey
        guard let liveSnapshot = snapshot,
              liveSnapshot.sourceID == key.sourceID,
              liveSnapshot.receivedAt == requestKey.snapshotReceivedAt,
              sources.contains(where: { $0.id == key.sourceID }) else { return nil }
        let savedPlans = LocalQuotaPlan.read(UserDefaults.standard.data(forKey: LocalQuotaPlan.storageKey) ?? Data())
        guard QuotaPlanEstimateStore.matchesAnyPlan(key, in: savedPlans, snapshot: liveSnapshot, allowUnconfirmed: true) else {
            return nil
        }
        if key.account.isEmpty && !key.isBalance && key.windowID == nil {
            return (liveSnapshot, nil, nil, true)
        }
        guard let liveQuota = liveSnapshot.report.quotaAccounts.first(where: {
            $0.provider == key.provider && $0.account == key.account
        }) else { return nil }
        let isConfirmed = liveSnapshot.report.isConfirmedQuotaAccount(liveQuota)
        if let windowID = key.windowID {
            guard let liveWindow = liveQuota.windows?.first(where: { $0.id == windowID }),
                  !liveWindow.hasReset(at: now),
                  liveWindow.resetAt == key.resetAt,
                  liveQuota.observed(liveWindow) == requestKey.readingObservedAt,
                  (key.provider != "antigravity" || liveWindow.reviewCutoff == requestKey.reviewCutoff),
                  liveWindow.projection?.fullCostMicros == requestKey.budgetMicros else { return nil }
            return (liveSnapshot, liveQuota, liveWindow, isConfirmed)
        }
        if key.isBalance {
            guard let balance = liveQuota.balance, !balance.isEmpty,
                  balance == key.balance,
                  liveQuota.balanceUnit == key.balanceUnit,
                  liveQuota.observation == requestKey.readingObservedAt,
                  liveQuota.balanceEstimate?.costMicros == requestKey.budgetMicros else { return nil }
            return (liveSnapshot, liveQuota, nil, isConfirmed)
        }
        return nil
    }

    private func runQuotaPlanFetch(
        requestKey: QuotaPlanRequestKey,
        token: UUID,
        plan: LocalQuotaPlan,
        configuration: LocalQuotaPlan.Configuration
    ) async {
        defer {
            if inFlightPlanTasks[requestKey]?.id == token {
                inFlightPlanTasks.removeValue(forKey: requestKey)
            }
        }
        let key = requestKey.cacheKey
        let definition = LocalQuotaPlan.Definition(id: plan.id, name: plan.name, entries: configuration.entries)
        let needsBudget = configuration.entries.contains { $0.mode == .share }

        do {
            let response = try await previewQuotaPlan(
                source: plan.source,
                request: QuotaPlanRequest(configuration.target, plan: definition)
            )
            guard !Task.isCancelled,
                  let verified = verifyLivePlanContext(for: requestKey, token: token, at: .now) else { return }

            let hasBudgetTarget = key.windowID != nil || key.isBalance
            let budgetMismatch: Bool
            if needsBudget {
                budgetMismatch = requestKey.budgetMicros != response.budgetMicros
            } else if hasBudgetTarget {
                if let expectedBudget = requestKey.budgetMicros {
                    budgetMismatch = response.budgetMicros != expectedBudget
                } else {
                    budgetMismatch = verified.snapshot.report.hasLiveQuotaDetails && response.budgetMicros != nil
                }
            } else {
                budgetMismatch = false
            }
            if budgetMismatch {
                livePlanResults[requestKey] = .transientFailure(tr("来源的账号或参考额度已更新。请刷新后重试。"))
                return
            }

            let explicitlyNoBudget = needsBudget && response.budgetMicros == nil &&
                verified.snapshot.report.hasLiveQuotaDetails &&
                (key.windowID != nil
                    ? (verified.window?.projection?.fullCostMicros == nil)
                    : (key.isBalance ? verified.quota?.balanceEstimate?.costMicros == nil : false))

            guard let estimate = response.estimate else {
                if explicitlyNoBudget {
                    if verified.isConfirmed { removeQuotaPlanEstimate(for: key) }
                    livePlanResults[requestKey] = .invalidated(
                        tr("参考额度还没有金额预估，暂时无法按比例分配。填写 Token 数量可以直接估算费用。")
                    )
                } else {
                    livePlanResults[requestKey] = .transientFailure(tr("来源暂未返回方案结果。"))
                }
                return
            }

            if let error = estimate.error {
                if verified.isConfirmed { removeQuotaPlanEstimate(for: key) }
                livePlanResults[requestKey] = .invalidated(error)
                return
            }

            if CachedQuotaPlanEstimate.isUsableEstimate(estimate, entries: configuration.entries) {
                livePlanResults[requestKey] = .estimate(estimate)
                if verified.isConfirmed {
                    let entry = CachedQuotaPlanEstimate(
                        key: key,
                        estimate: estimate,
                        estimatedAt: .now,
                        snapshotReceivedAt: requestKey.snapshotReceivedAt,
                        readingObservedAt: requestKey.readingObservedAt,
                        readingRemainingPercent: verified.window?.remainingPercent,
                        budgetMicros: response.budgetMicros,
                        isFromDiskCache: false
                    )
                    if QuotaPlanEstimateStore.shouldAccept(entry, over: quotaPlanEstimates[key]) {
                        quotaPlanEstimates[key] = entry
                        persistQuotaPlanEstimates()
                    }
                }
                return
            }

            if explicitlyNoBudget {
                if verified.isConfirmed { removeQuotaPlanEstimate(for: key) }
                livePlanResults[requestKey] = .invalidated(
                    tr("参考额度还没有金额预估，暂时无法按比例分配。填写 Token 数量可以直接估算费用。")
                )
            } else {
                livePlanResults[requestKey] = .transientFailure(tr("来源暂未返回方案结果。"))
            }
        } catch is CancellationError {
            return
        } catch let error as QuotaPlanPreviewError {
            guard !Task.isCancelled,
                  let verified = verifyLivePlanContext(for: requestKey, token: token, at: .now) else { return }
            switch error {
            case .invalidated(let message):
                if verified.isConfirmed { removeQuotaPlanEstimate(for: key) }
                livePlanResults[requestKey] = .invalidated(message)
            case .transient(let message):
                livePlanResults[requestKey] = .transientFailure(message)
            }
        } catch {
            guard !Task.isCancelled,
                  verifyLivePlanContext(for: requestKey, token: token, at: .now) != nil else { return }
            livePlanResults[requestKey] = .transientFailure(error.localizedDescription)
        }
    }

    private func syncLivePlanStateWithSnapshot() {
        guard let snapshot else {
            cancelPlanTasks { _ in true }
            livePlanResults = [:]
            return
        }
        cancelPlanTasks { key in
            key.cacheKey.sourceID != snapshot.sourceID || key.snapshotReceivedAt != snapshot.receivedAt
        }
        livePlanResults = livePlanResults.filter { key, _ in
            key.cacheKey.sourceID == snapshot.sourceID && key.snapshotReceivedAt == snapshot.receivedAt
        }
        let before = quotaPlanEstimates.count
        quotaPlanEstimates = quotaPlanEstimates.filter { !$0.value.isWithdrawn(in: snapshot) }
        if quotaPlanEstimates.count != before {
            persistQuotaPlanEstimates()
        }
    }

    private func cancelPlanTasks(where predicate: (QuotaPlanRequestKey) -> Bool) {
        let keys = inFlightPlanTasks.keys.filter(predicate)
        for key in keys {
            inFlightPlanTasks.removeValue(forKey: key)?.task.cancel()
        }
    }

    func reconcileQuotaPlanEstimates(plans: [LocalQuotaPlan]) {
        let allowed = Set(sources.map(\.id))
        retainQuotaPlanEstimates(allowed: allowed, plans: plans)
    }

    func removeQuotaPlanEstimates(planID: UUID) {
        cancelPlanTasks { $0.cacheKey.planID == planID }
        livePlanResults = livePlanResults.filter { $0.key.cacheKey.planID != planID }
        let before = quotaPlanEstimates.count
        quotaPlanEstimates = quotaPlanEstimates.filter { $0.key.planID != planID }
        if quotaPlanEstimates.count != before {
            persistQuotaPlanEstimates()
        }
    }

    func removeQuotaPlanEstimates(source sourceID: String) {
        cancelPlanTasks { $0.cacheKey.sourceID == sourceID }
        livePlanResults = livePlanResults.filter { $0.key.cacheKey.sourceID != sourceID }
        let before = quotaPlanEstimates.count
        quotaPlanEstimates = quotaPlanEstimates.filter { $0.key.sourceID != sourceID }
        if quotaPlanEstimates.count != before {
            persistQuotaPlanEstimates()
        }
    }

    private func removeQuotaPlanEstimate(for key: QuotaPlanEstimateKey) {
        if quotaPlanEstimates.removeValue(forKey: key) != nil {
            persistQuotaPlanEstimates()
        }
    }

    private func retainQuotaPlanEstimates(allowed: Set<String>, plans: [LocalQuotaPlan]) {
        let now = Date.now
        cancelPlanTasks { key in
            !allowed.contains(key.cacheKey.sourceID) ||
                !QuotaPlanEstimateStore.matchesAnyPlan(key.cacheKey, in: plans, snapshot: snapshot, allowUnconfirmed: true)
        }
        livePlanResults = livePlanResults.filter { key, _ in
            allowed.contains(key.cacheKey.sourceID) &&
                QuotaPlanEstimateStore.matchesAnyPlan(key.cacheKey, in: plans, snapshot: snapshot, allowUnconfirmed: true)
        }
        let before = quotaPlanEstimates.count
        quotaPlanEstimates = quotaPlanEstimates.filter { key, entry in
            guard allowed.contains(key.sourceID),
                  CachedQuotaPlanEstimate.isUsableEstimate(entry.estimate, entries: key.entries),
                  QuotaPlanEstimateStore.matchesAnyPlan(key, in: plans, snapshot: snapshot) else { return false }
            if key.windowID != nil, let resetAt = key.resetAt,
               let resetDate = UsageDay.timestamp(resetAt), resetDate <= now {
                return false
            }
            return true
        }
        if quotaPlanEstimates.count != before {
            persistQuotaPlanEstimates()
        }
    }

    private func persistQuotaPlanEstimates() {
        do {
            try planEstimateStore.save(quotaPlanEstimates)
        } catch {
            // In-memory estimates remain usable; the next write will retry persistence.
        }
    }

    private func loadSourcesWithInitialRetry() async throws -> [PairedSource] {
        do {
            return try await client.sources()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard !sourcesLoaded else { throw error }
            try await Task.sleep(for: .milliseconds(250))
            return try await client.sources()
        }
    }

    private func readAuthorizedWidgetReading(for sourceID: String) async -> UsageSnapshot? {
        guard WidgetConnections.shared?.read(sourceID) != nil else { return nil }
        let widgetCache = (SnapshotStore.shared ?? cache).widgetReading
        let reading = await Task.detached(priority: .utility) { widgetCache.read() }.value
        guard let reading, reading.sourceID == sourceID else { return nil }
        return reading
    }

    private func purgeUnauthorizedDiskSnapshots(allowed: Set<String>) {
        var clearedAny = false
        if let shared = SnapshotStore.shared, shared.file != SnapshotStore.localFallback.file {
            if let snap = shared.read(), !allowed.contains(snap.sourceID) {
                try? WidgetConnections.shared?.remove(snap.sourceID)
                try? shared.clear()
                clearedAny = true
            }
            if let widget = shared.widgetReading.read(), !allowed.contains(widget.sourceID) {
                try? WidgetConnections.shared?.remove(widget.sourceID)
                try? shared.widgetReading.clear()
                clearedAny = true
            }
        }
        if let local = SnapshotStore.localFallback.read(), !allowed.contains(local.sourceID) {
            try? WidgetConnections.shared?.remove(local.sourceID)
            try? SnapshotStore.localFallback.clear()
            clearedAny = true
        }
        if let localWidget = SnapshotStore.localFallback.widgetReading.read(), !allowed.contains(localWidget.sourceID) {
            try? WidgetConnections.shared?.remove(localWidget.sourceID)
            try? SnapshotStore.localFallback.widgetReading.clear()
            clearedAny = true
        }
        if clearedAny { reloadWidgets() }
    }

    func usage(source: String, range: UsageRange, device: String = "") async throws -> UsageReport {
        try await usage(source: source, ranges: [range], device: device)[0]
    }

    func usage(source: String, ranges: [UsageRange], device: String = "") async throws -> [UsageReport] {
        guard snapshot?.sourceID == source else { throw CancellationError() }
        let reports = try await readReports(source: source, device: device, ranges: ranges)
        try Task.checkCancellation()
        guard snapshot?.sourceID == source, sources.contains(where: { $0.id == source }) else { throw CancellationError() }
        return reports
    }

    func deviceReading(source: String, device: String, range: UsageRange) -> DeviceUsageReading? {
        deviceReadings.first { $0.sourceID == source && $0.deviceID == device && $0.range == range }
    }

    @discardableResult
    func refreshDeviceReading(snapshot requested: UsageSnapshot, device: String, range: UsageRange,
                              force: Bool = false) async throws -> DeviceUsageReading {
        if !force, let cached = deviceReading(source: requested.sourceID, device: device, range: range),
           cached.refreshedAt == requested.receivedAt {
            return cached
        }
        guard requested.offlineSince == nil else { throw DeviceReadingError.offline }
        let report = try await usage(source: requested.sourceID, range: range, device: device)
        guard snapshot?.receivedAt == requested.receivedAt else { throw CancellationError() }
        let reading = DeviceUsageReading(sourceID: requested.sourceID, deviceID: device, range: range,
                                         readAt: .now, refreshedAt: requested.receivedAt, report: report)
        deviceReadings.removeAll {
            ($0.sourceID == requested.sourceID && $0.deviceID == device && $0.range == range) ||
            Date.now.timeIntervalSince($0.readAt) > 31 * 86_400
        }
        deviceReadings.append(reading)
        do {
            try saveDeviceReadings()
        } catch {
            // The authorized reading can still be displayed for this session.
        }
        return reading
    }

    enum DeviceReadingError: Error { case offline, unsupportedTime }

    private func persistSnapshot(_ value: UsageSnapshot) async throws -> Bool {
        var persisted = value
        persisted.requestedAt = nil
        persisted.isQuotaOverlay = false
        snapshotWriteRevision += 1
        let revision = snapshotWriteRevision
        let payload = await Task.detached(priority: .utility) { try JSONEncoder().encode(persisted) }.result
        // A newer refresh or removal takes precedence over an older encoded snapshot.
        guard snapshotWriteRevision == revision else { return false }
        let data = try payload.get()
        if let shared = SnapshotStore.shared, shared.file != SnapshotStore.localFallback.file {
            var sharedError: Error?
            do { try shared.write(data) } catch { sharedError = error }
            try? SnapshotStore.localFallback.write(data)
            if let sharedError { throw sharedError }
            return true
        }
        try SnapshotStore.localFallback.write(data)
        return true
    }

    private func clearSnapshot(for sourceID: String) throws {
        var clearedAny = false
        var failure: Error?
        if let shared = SnapshotStore.shared, shared.file != SnapshotStore.localFallback.file {
            if shared.read()?.sourceID == sourceID {
                clearedAny = true
                do { try shared.clear() } catch { failure = error }
            }
            if shared.widgetReading.read()?.sourceID == sourceID {
                clearedAny = true
                do { try shared.widgetReading.clear() } catch { if failure == nil { failure = error } }
            }
        }
        if SnapshotStore.localFallback.read()?.sourceID == sourceID {
            clearedAny = true
            do { try SnapshotStore.localFallback.clear() } catch { if failure == nil { failure = error } }
        }
        if SnapshotStore.localFallback.widgetReading.read()?.sourceID == sourceID {
            clearedAny = true
            do { try SnapshotStore.localFallback.widgetReading.clear() } catch { if failure == nil { failure = error } }
        }
        if snapshot?.sourceID == sourceID {
            snapshotWriteRevision += 1
            snapshot = nil
            syncLivePlanStateWithSnapshot()
            clearedAny = true
        } else if clearedAny && snapshot == nil {
            snapshotWriteRevision += 1
        }
        if clearedAny { reloadWidgets() }
        if let failure { throw failure }
    }

    private func reloadWidgets() {
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func prepareWidgetConnection(_ source: PairedSource) {
        try? WidgetConnections.shared?.save(WidgetConnection(source: source, plan: paths.plan(for: source)))
    }

    private func saveDeviceReadings() throws {
        if deviceReadings.isEmpty {
            guard FileManager.default.fileExists(atPath: deviceReadingFile.path) else { return }
            try FileManager.default.removeItem(at: deviceReadingFile)
        } else {
            try FileManager.default.createDirectory(at: deviceReadingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(deviceReadings).write(to: deviceReadingFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func loadInsights() async {
        guard let snapshot, snapshot.offlineSince == nil,
              let dates = InsightDates(day: snapshot.day) else { return }
        if let insights, insights.readAt >= snapshot.receivedAt, insights.recentModels != nil { return }

        let request = UUID()
        insightRequest = request
        insightIssue = nil

        let current = UsageRange(from: snapshot.day, to: snapshot.day)
        let recent = UsageRange(from: dates.days.first?.from ?? snapshot.day, to: snapshot.day)
        var seen: Set<UsageRange> = [current]
        let ranges = (dates.days + [dates.week, dates.previous, recent]).filter { seen.insert($0).inserted }
        do {
            let reports = try await readReports(source: snapshot.sourceID, ranges: ranges)
            try Task.checkCancellation()
            guard insightRequest == request, self.snapshot?.receivedAt == snapshot.receivedAt,
                  sources.contains(where: { $0.id == snapshot.sourceID }) else { return }
            var byRange = Dictionary(uniqueKeysWithValues: zip(ranges, reports))
            byRange[current] = snapshot.report
            let days = dates.days.compactMap { range in
                byRange[range].map { UsageDayReading(day: range.from, totals: UsageTotals($0)) }
            }
            guard days.count == dates.days.count, let weekly = byRange[dates.week],
                  let previous = byRange[dates.previous] else {
                insightIssue = tr("日期范围不完整。")
                return
            }
            let yearDays = Set(UsageYear(through: snapshot.day)?.days ?? [])
            var retained = activityDays.reduce(into: [String: UsageDayReading]()) {
                if yearDays.contains($1.day) { $0[$1.day] = $1 }
            }
            for day in days { retained[day.day] = day }
            let fresh = UsageInsights(
                sourceID: snapshot.sourceID, day: snapshot.day, readAt: .now,
                days: retained.values.sorted { $0.day < $1.day },
                week: dates.week, weeklyReport: weekly, previousWeek: dates.previous,
                previousTotals: UsageTotals(previous), recentModels: byRange[recent]?.agents
            )
            try await saveInsights(fresh)
        } catch {
            guard !Task.isCancelled, insightRequest == request else { return }
            insightIssue = tr("暂时无法更新趋势和周报。")
        }
    }

    func loadActivity() async {
        guard let snapshot, snapshot.offlineSince == nil, let insights,
              let year = UsageYear(through: snapshot.day) else { return }
        let read = Set(insights.days.map(\.day))
        let missing = year.days.filter { !read.contains($0) }.reversed()
            .map { UsageRange(from: $0, to: $0) }
        activityIssue = nil
        guard !missing.isEmpty else { return }

        let request = UUID()
        activityRequest = request
        isLoadingActivity = true
        defer {
            if activityRequest == request {
                isLoadingActivity = false
                reloadWidgets()
            }
        }

        do {
            var buffered: [UsageDayReading] = []
            let monthStart = UsageMonth(through: snapshot.day)?.days.first ?? snapshot.day
            for start in stride(from: 0, to: missing.count, by: 7) {
                let ranges = Array(missing[start..<min(start + 7, missing.count)])
                let reports = try await readReports(source: snapshot.sourceID, ranges: ranges)
                try Task.checkCancellation()
                guard activityRequest == request, self.snapshot?.receivedAt == snapshot.receivedAt,
                      self.snapshot?.offlineSince == nil, var latest = self.insights,
                      latest.readAt == insights.readAt else { return }
                buffered.append(contentsOf: zip(ranges, reports).map {
                    UsageDayReading(day: $0.from, totals: UsageTotals($1))
                })
                let lastBatch = start + ranges.count == missing.count
                if ranges[0].from >= monthStart || buffered.count >= 28 || lastBatch {
                    latest.days.append(contentsOf: buffered)
                    latest.days.sort { $0.day < $1.day }
                    try await saveInsights(latest)
                    buffered.removeAll(keepingCapacity: true)
                }
            }
        } catch {
            if !Task.isCancelled, activityRequest == request,
               self.snapshot?.receivedAt == snapshot.receivedAt {
                activityIssue = tr("部分日期暂时无法读取。")
            }
        }
    }

    private func saveInsights(_ value: UsageInsights) async throws {
        savedInsights = value
        try FileManager.default.createDirectory(at: insightFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: insightFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        if let snapshot = widgetSnapshot, snapshot.sourceID == value.sourceID, snapshot.day == value.day,
           try await persistSnapshot(snapshot), !isLoadingActivity {
            reloadWidgets()
        }
    }

    private func clearInsights() throws {
        do {
            try FileManager.default.removeItem(at: insightFile)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
        }
        savedInsights = nil
    }
}
