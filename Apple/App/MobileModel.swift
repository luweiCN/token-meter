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
    private(set) var isRemoving = false
    private(set) var issue: String?
    private(set) var insightIssue: String?
    private(set) var isLoadingActivity = false
    private(set) var activityIssue: String?
    private(set) var pendingSourceID: String?
    private(set) var lastReads = UserDefaults.standard.dictionary(forKey: "mobile-source-reads") as? [String: Date] ?? [:]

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
    private var deviceReadings: [DeviceUsageReading] = []
    private var savedInsights: UsageInsights?
    private var insightRequest: UUID?
    private var activityRequest: UUID?
    private var generation = 0
    @ObservationIgnored private var snapshotWriteRevision = 0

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
            let connected = try await client.sources()
            try Task.checkCancellation()
            guard generation == revision else { return }
            if !isLoaded {
                snapshot = cache.readWithWidgetReading()
                savedInsights = try? JSONDecoder().decode(UsageInsights.self, from: Data(contentsOf: insightFile))
                deviceReadings = (try? JSONDecoder().decode([DeviceUsageReading].self, from: Data(contentsOf: deviceReadingFile))) ?? []
                if let snapshot, lastReads[snapshot.sourceID] == nil { lastReads[snapshot.sourceID] = snapshot.receivedAt }
                isLoaded = true
            }
            sources = connected
            let allowed = Set(connected.map(\.id))
            paths.retain(allowed)
            if let savedInsights, !allowed.contains(savedInsights.sourceID) { try clearInsights() }
            if let snapshot, !allowed.contains(snapshot.sourceID) {
                codexResets.invalidate(in: self, reason: .sourceChanged)
                codexAuto.invalidate()
                codexAuto.remove(source: snapshot.sourceID)
                codexAuto.entry = nil
                try WidgetConnections.shared?.remove(snapshot.sourceID)
                self.snapshot = nil
                try clearSnapshot()
            }
            if let snapshot, let source = connected.first(where: { $0.id == snapshot.sourceID }) {
                prepareWidgetConnection(source)
            }
            if deviceReadings.contains(where: { !allowed.contains($0.sourceID) }) {
                deviceReadings.removeAll { !allowed.contains($0.sourceID) }
                try saveDeviceReadings()
            }
            let retainedReads = lastReads.filter { allowed.contains($0.key) }
            if retainedReads.count != lastReads.count {
                lastReads = retainedReads
                storeLastReads()
            }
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
        for source in candidates {
            do {
                var report = try await readReports(source: source.id, ranges: [UsageRange(from: day, to: day)], quotaEstimates: true)[0]
                let widgetCache = cache.widgetReading
                let widgetReading = await Task.detached(priority: .utility) { widgetCache.read() }.value
                try Task.checkCancellation()
                guard generation == revision else { return }
                var newestCached: UsageSnapshot?
                if let previous = snapshot, previous.sourceID == source.id {
                    report.preserveNewerQuotaReadings(from: previous.report)
                    newestCached = previous
                }
                if let widgetReading, widgetReading.sourceID == source.id {
                    report.preserveNewerQuotaReadings(from: widgetReading.report)
                    if newestCached.map({ widgetReading.receivedAt > $0.receivedAt }) ?? true {
                        newestCached = widgetReading
                    }
                }
                report.reconcileCodexWeekReplicas(preservingFrom: newestCached?.report)
                let history = savedInsights.flatMap { $0.sourceID == source.id && $0.day <= day ? $0 : nil }
                let fresh = UsageSnapshot(
                    sourceID: source.id, sourceName: source.name, day: day,
                    receivedAt: .now, report: report, dailyReadings: history?.days, historyReadAt: history?.readAt
                )
                snapshot = fresh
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
        issue = tr("请让来源设备上线，再重试读取。")
        if var saved = snapshot, saved.offlineSince == nil {
            saved.offlineSince = .now
            snapshot = saved
            if (try? await persistSnapshot(widgetSnapshot ?? saved)) == true { reloadWidgets() }
        }
    }

    private func storeLastReads() {
        UserDefaults.standard.set(lastReads, forKey: "mobile-source-reads")
    }

    func remove(_ source: PairedSource) async {
        guard !isRemoving else { return }
        codexResets.invalidate(in: self, reason: .sourceChanged)
        codexAuto.invalidate()
        codexAuto.entry = nil
        isRemoving = true
        generation += 1
        isRefreshing = false
        defer { isRemoving = false }
        do {
            try WidgetConnections.shared?.remove(source.id)
            if savedInsights?.sourceID == source.id { try clearInsights() }
            if snapshot?.sourceID == source.id || cache.read()?.sourceID == source.id {
                try clearSnapshot()
                snapshot = nil
            }
            if deviceReadings.contains(where: { $0.sourceID == source.id }) {
                deviceReadings.removeAll { $0.sourceID == source.id }
                try saveDeviceReadings()
            }
            try await client.remove(source.id)
            codexResets.removeReadings(for: source.id)
            codexAuto.remove(source: source.id)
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
              snapshot?.offlineSince == nil else { throw ReadingError(message: tr("连接此方案的来源后读取估算。")) }
        let ticket = paths.readPlan(for: source)
        let result = try await client.previewQuotaPlan(source: id, request: request, paths: ticket.plan)
        try Task.checkCancellation()
        guard snapshot?.sourceID == id, sources.contains(where: { $0.id == id }) else { throw CancellationError() }
        paths.accept(result, for: source, revision: ticket.revision, startedAt: ticket.startedAt)
        if let response = result.reports?.first { return response }
        let message = result.error == "HTTP 405" || result.error == "HTTP 403"
            ? tr("请更新 Mac 的 TokenMeter 并检查配对授权。")
            : result.error == "HTTP 404" ? tr("来源的账号或参考额度已更新。请刷新后重试。") : tr("暂时无法读取 Mac 的额度估算。")
        throw ReadingError(message: message)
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
        snapshotWriteRevision += 1
        let revision = snapshotWriteRevision
        let payload = await Task.detached(priority: .utility) { try JSONEncoder().encode(value) }.result
        // A newer refresh or removal takes precedence over an older encoded snapshot.
        guard snapshotWriteRevision == revision else { return false }
        try cache.write(payload.get())
        return true
    }

    private func clearSnapshot() throws {
        snapshotWriteRevision += 1
        try cache.clear()
        reloadWidgets()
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
