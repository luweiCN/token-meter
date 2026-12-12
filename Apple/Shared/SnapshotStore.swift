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

    static var application: Self {
        shared ?? Self(file: URL.applicationSupportDirectory.appending(path: "usage-snapshot.json"))
    }

    var widgetReading: Self {
        Self(file: file.deletingLastPathComponent().appending(path: "widget-reading.json"))
    }

    func read() -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(UsageSnapshot.self, from: data)
    }

    func readWithWidgetReading() -> UsageSnapshot? {
        guard var appReading = read() else { return nil }
        guard WidgetConnections.shared?.read(appReading.sourceID) != nil,
              var reading = widgetReading.read(), reading.sourceID == appReading.sourceID else {
            if appReading.report.codexReplicaState == nil {
                appReading.report.reconcileCodexWeekReplicas()
            }
            return appReading
        }
        if reading.receivedAt > appReading.receivedAt {
            let beforeMerge = reading.report
            if reading.report.preserveNewerQuotaReadings(from: appReading.report) || reading.report.codexReplicaState == nil {
                reading.report.reconcileCodexWeekReplicas(preservingFrom: beforeMerge)
            }
            reading.dailyReadings = appReading.dailyReadings
            reading.historyReadAt = appReading.historyReadAt
            return reading
        }
        let beforeMerge = appReading.report
        if appReading.report.preserveNewerQuotaReadings(from: reading.report) || appReading.report.codexReplicaState == nil {
            appReading.report.reconcileCodexWeekReplicas(preservingFrom: beforeMerge)
        }
        return appReading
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
