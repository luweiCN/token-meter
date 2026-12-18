import Foundation

struct SnapshotStore: Sendable {
    let file: URL

    static var shared: Self? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TokenMeterAppGroup") as? String,
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return nil
        }
        return Self(file: directory.appending(path: "usage-snapshot.json"))
    }

    static var localFallback: Self {
        Self(file: URL.applicationSupportDirectory.appending(path: "usage-snapshot.json"))
    }

    static var application: Self {
        shared ?? localFallback
    }

    var widgetReading: Self {
        Self(file: file.deletingLastPathComponent().appending(path: "widget-reading.json"))
    }

    func read() -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(UsageSnapshot.self, from: data)
    }

    static func readApplicationSnapshot(allowed: Set<String>? = nil, current: UsageSnapshot? = nil) -> UsageSnapshot? {
        let isAllowed: (UsageSnapshot) -> Bool = { snap in
            allowed.map { $0.contains(snap.sourceID) } ?? true
        }
        let sharedApp = shared?.read().flatMap { isAllowed($0) ? $0 : nil }
        let fallbackApp: UsageSnapshot?
        if shared?.file != localFallback.file,
           let local = localFallback.read(),
           isAllowed(local) {
            fallbackApp = local
        } else {
            fallbackApp = nil
        }
        let diskApp: UsageSnapshot?
        switch (sharedApp, fallbackApp) {
        case (let first?, let second?) where first.sourceID == second.sourceID:
            diskApp = mergeSnapshots(first, second)
        case (let first?, let second?):
            diskApp = second.receivedAt > first.receivedAt ? second : first
        case (let first?, nil):
            diskApp = first
        case (nil, let second?):
            diskApp = second
        case (nil, nil):
            diskApp = nil
        }
        let baseApp: UsageSnapshot?
        if let current, isAllowed(current) {
            if let diskApp, diskApp.sourceID == current.sourceID {
                baseApp = mergeSnapshots(current, diskApp)
            } else {
                baseApp = current
            }
        } else {
            baseApp = diskApp
        }
        guard var latestApp = baseApp else { return nil }
        let widgetStore = (shared ?? localFallback).widgetReading
        if WidgetConnections.shared?.read(latestApp.sourceID) != nil,
           let reading = widgetStore.read(),
           reading.sourceID == latestApp.sourceID {
            return mergeSnapshots(latestApp, reading)
        }
        if latestApp.report.codexReplicaState == nil {
            latestApp.report.reconcileCodexWeekReplicas()
        }
        return latestApp
    }

    static func mergeSnapshots(_ lhs: UsageSnapshot, _ rhs: UsageSnapshot) -> UsageSnapshot {
        guard lhs.sourceID == rhs.sourceID else { return lhs }
        if let incremental = mergeOverlappingIncremental(lhs, rhs) {
            return incremental
        }
        let pickRHS: Bool
        if lhs.receivedAt != rhs.receivedAt {
            pickRHS = rhs.receivedAt > lhs.receivedAt
        } else if lhs.day != rhs.day {
            pickRHS = rhs.day > lhs.day
        } else if (lhs.offlineSince != nil) != (rhs.offlineSince != nil) {
            pickRHS = rhs.offlineSince != nil
        } else {
            pickRHS = rhs.report.hasLiveQuotaDetails && !lhs.report.hasLiveQuotaDetails
        }
        var primary = pickRHS ? rhs : lhs
        let secondary = pickRHS ? lhs : rhs
        let beforeMerge = primary.report
        let fresherDetails = secondary.hasFresherQuotaDetails(than: primary)
        let changed = primary.report.preserveNewerQuotaReadings(
            from: secondary.report, sameDay: primary.day == secondary.day, preferMatchingDetails: fresherDetails
        )
        if changed && fresherDetails { primary.quotaDetailsRequestedAt = secondary.liveQuotaDetailsRequestedAt }
        if changed || primary.report.codexReplicaState == nil {
            primary.report.reconcileCodexWeekReplicas(preservingFrom: beforeMerge)
        }
        if let secondaryDays = secondary.dailyReadings,
           primary.dailyReadings == nil || (secondary.historyReadAt ?? .distantPast) > (primary.historyReadAt ?? .distantPast) {
            primary.dailyReadings = secondaryDays
            primary.historyReadAt = secondary.historyReadAt
        }
        return primary
    }

    private static func mergeOverlappingIncremental(_ lhs: UsageSnapshot, _ rhs: UsageSnapshot) -> UsageSnapshot? {
        let base: UsageSnapshot
        let overlay: UsageSnapshot
        if !lhs.isQuotaOverlay && rhs.isQuotaOverlay {
            base = lhs
            overlay = rhs
        } else if lhs.isQuotaOverlay && !rhs.isQuotaOverlay {
            base = rhs
            overlay = lhs
        } else if !lhs.isQuotaOverlay && !rhs.isQuotaOverlay {
            if lhs.requestedAt == nil, let requestedAt = rhs.requestedAt,
               lhs.day == rhs.day, lhs.receivedAt >= requestedAt {
                base = lhs
                overlay = rhs
            } else if rhs.requestedAt == nil, let requestedAt = lhs.requestedAt,
                      rhs.day == lhs.day, rhs.receivedAt >= requestedAt {
                base = rhs
                overlay = lhs
            } else {
                return nil
            }
        } else {
            return nil
        }
        var primary = base
        let beforeMerge = primary.report
        let fresherDetails = overlay.hasFresherQuotaDetails(than: base)
        let changed = primary.report.mergeStrictlyNewerQuotaObservations(
            from: overlay.report,
            sameDay: base.day == overlay.day,
            at: .now,
            refreshMatchingDetails: fresherDetails
        )
        if changed && fresherDetails { primary.quotaDetailsRequestedAt = overlay.liveQuotaDetailsRequestedAt }
        if changed || primary.report.codexReplicaState == nil {
            primary.report.reconcileCodexWeekReplicas(preservingFrom: beforeMerge)
        }
        if let overlayDays = overlay.dailyReadings,
           primary.dailyReadings == nil || (overlay.historyReadAt ?? .distantPast) > (primary.historyReadAt ?? .distantPast) {
            primary.dailyReadings = overlayDays
            primary.historyReadAt = overlay.historyReadAt
        }
        return primary
    }

    func readWithWidgetReading() -> UsageSnapshot? {
        guard var appReading = read() else { return nil }
        guard WidgetConnections.shared?.read(appReading.sourceID) != nil,
              let reading = widgetReading.read(), reading.sourceID == appReading.sourceID else {
            if appReading.report.codexReplicaState == nil {
                appReading.report.reconcileCodexWeekReplicas()
            }
            return appReading
        }
        return Self.mergeSnapshots(appReading, reading)
    }

    func save(_ snapshot: UsageSnapshot) throws {
        try write(JSONEncoder().encode(snapshot))
    }

    func write(_ payload: Data) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear() throws {
        do {
            try FileManager.default.removeItem(at: file)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    func clearWithWidgetReading() throws {
        var failure: Error?
        do { try clear() } catch { failure = error }
        do { try widgetReading.clear() } catch { if failure == nil { failure = error } }
        if let failure { throw failure }
    }
}

enum MobileRoute {
    static func url(page: String, item: String? = nil, section: String? = nil, window: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "tokenmeter"
        components.host = "show"
        components.path = "/" + page
        var query: [URLQueryItem] = []
        if let item { query.append(URLQueryItem(name: "item", value: item)) }
        if let section { query.append(URLQueryItem(name: "section", value: section)) }
        if let window { query.append(URLQueryItem(name: "window", value: window)) }
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }
}
