import Foundation
import WidgetKit

actor WidgetRefresh {
    static let shared = WidgetRefresh()

    private var pending: Task<Void, Never>?
    private var lastAttempt: (source: String, day: String, date: Date)?

    nonisolated static func cachedSnapshot() -> UsageSnapshot? {
        SnapshotStore.shared?.readWithWidgetReading()
    }

    func snapshot() async -> UsageSnapshot? {
        if let pending {
            await pending.value
            return Self.cachedSnapshot()
        }
        guard let store = SnapshotStore.shared, let current = Self.cachedSnapshot(),
              let connections = WidgetConnections.shared, let source = connections.read(current.sourceID) else {
            return Self.cachedSnapshot()
        }

        let now = Date.now
        let day = UsageDay.key(at: now)
        if current.day == day && now.timeIntervalSince(current.receivedAt) < 60 && current.offlineSince == nil {
            return current
        }
        if let lastAttempt, lastAttempt.source == source.id, lastAttempt.day == day,
           now.timeIntervalSince(lastAttempt.date) < 60 {
            return current
        }
        lastAttempt = (source.id, day, now)
        let startedAt = now
        let task = Task {
            let client = DeviceClient(directory: connections.directory, canCreateKey: false)
            guard var report = await Self.fetch(client: client, source: source, day: day) else { return }
            let fetchedLiveDetails = report.hasLiveQuotaDetails
            guard connections.read(source.id) == source,
                  let previous = Self.cachedSnapshot(), previous.sourceID == source.id,
                  UsageDay.key(at: .now) == day else { return }
            let previousDetailsAt = previous.liveQuotaDetailsRequestedAt
            let latestDetailsAt = fetchedLiveDetails ? max(startedAt, previousDetailsAt ?? .distantPast) : previousDetailsAt
            let fresh: UsageSnapshot
            if previous.day == day, previous.offlineSince == nil, previous.receivedAt >= startedAt {
                var merged = previous.report
                guard merged.mergeStrictlyNewerQuotaObservations(
                    from: report,
                    sameDay: previous.day == day,
                    at: .now,
                    refreshMatchingDetails: startedAt > (previousDetailsAt ?? .distantPast)
                ) else { return }
                merged.reconcileCodexWeekReplicas(preservingFrom: previous.report)
                fresh = UsageSnapshot(
                    sourceID: source.id,
                    sourceName: previous.sourceName,
                    day: previous.day,
                    receivedAt: previous.receivedAt,
                    requestedAt: startedAt,
                    isQuotaOverlay: true,
                    quotaDetailsRequestedAt: latestDetailsAt,
                    report: merged,
                    offlineSince: nil,
                    dailyReadings: previous.dailyReadings,
                    historyReadAt: previous.historyReadAt
                )
            } else {
                report.preserveNewerQuotaReadings(
                    from: previous.report, sameDay: previous.day == day,
                    preferMatchingDetails: (previousDetailsAt ?? .distantPast) > startedAt
                )
                report.reconcileCodexWeekReplicas(preservingFrom: previous.report)
                fresh = UsageSnapshot(
                    sourceID: source.id,
                    sourceName: source.name,
                    day: day,
                    receivedAt: .now,
                    requestedAt: startedAt,
                    isQuotaOverlay: false,
                    quotaDetailsRequestedAt: fetchedLiveDetails ? latestDetailsAt : nil,
                    report: report
                )
            }
            do {
                try store.widgetReading.save(fresh)
                if Self.widgetContentChanged(from: previous, to: fresh) {
                    WidgetCenter.shared.reloadAllTimelines()
                }
            } catch {
                return
            }
        }
        pending = task
        await task.value
        pending = nil
        return Self.cachedSnapshot()
    }

    private nonisolated static func widgetContentChanged(from previous: UsageSnapshot, to fresh: UsageSnapshot) -> Bool {
        if previous.isStale(at: fresh.receivedAt) || previous.day != fresh.day { return true }
        let old = previous.report
        let new = fresh.report
        if UsageTotals(old) != UsageTotals(new) || old.agents != new.agents { return true }
        if !old.devices.elementsEqual(new.devices, by: { a, b in
            a.id == b.id && a.name == b.name && a.tokens == b.tokens && a.unknownTokens == b.unknownTokens &&
            a.costMicros == b.costMicros && a.unknownCost == b.unknownCost
        }) { return true }
        return !old.quotaAccounts.elementsEqual(new.quotaAccounts) { a, b in
            a.id == b.id && a.observedAt == b.observedAt && a.todayUsage == b.todayUsage &&
            a.balance == b.balance && a.balanceUnit == b.balanceUnit && a.windows == b.windows
        }
    }

    private nonisolated static func fetch(client: DeviceClient, source: WidgetConnection, day: String) async -> UsageReport? {
        await withTaskGroup(of: UsageReport?.self) { group in
            group.addTask {
                let range = UsageRange(from: day, to: day)
                let batch = try? await client.reports(source: source.id, device: "", ranges: [range], plan: source.plan,
                                                      quotaEstimates: true)
                return batch?.reports?.first
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(12))
                return nil
            }
            let report = await group.next() ?? nil
            group.cancelAll()
            return report
        }
    }
}
