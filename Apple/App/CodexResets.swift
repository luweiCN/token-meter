import Foundation
import Observation

struct CodexResetKey: Hashable, Codable {
    let source: String
    let account: String
}

struct CodexCardReading: Codable, Equatable {
    let fetchedAt: Date
    let count: Int
    let expirations: [Date]

    init?(_ snapshot: CodexResetReply.Snapshot?) {
        guard let snapshot, snapshot.providerId == "codex",
              let time = UsageDay.timestamp(snapshot.fetchedAt),
              let credits = snapshot.resetCredits, credits.availableCount >= 0 else { return nil }
        fetchedAt = time
        count = credits.availableCount
        let dates = (credits.credits ?? []).compactMap { $0.expiresAt.flatMap(UsageDay.timestamp) }.sorted()
        expirations = Array(dates.prefix(credits.availableCount))
    }
}

struct CodexResetOperation: Codable {
    let id: String
    let expiresAt: Date?
    var succeeded = false
    var announceResult = true
}

struct CodexResetChoice: Identifiable, Equatable {
    let id = UUID()
    let key: CodexResetKey
    let accountName: String
    let computer: String
    let expiresAt: Date
    let deadline: Date
}

struct CodexResetFeedback: Identifiable {
    enum Kind { case used, unnecessary, unavailable, accountChanged, sourceChanged, disconnected }
    var id = UUID()
    let kind: Kind
    let key: CodexResetKey
}

struct CodexCardState {
    enum Activity { case idle, preparing, sending, checking }
    let status: CodexResetReply.Status?
    let reading: CodexCardReading?
    let operation: CodexResetOperation?
    let activity: Activity
    let historical: Bool
}

@MainActor
@Observable
final class CodexResets {
    private enum SharedResult: String, Codable { case uncertain, refreshPending }

    private struct Record: Codable {
        // Only a published source snapshot can advance the cache across operations.
        var reading: CodexCardReading?
        var operation: CodexResetOperation?
        var shared: SharedResult?
        var pendingSuccessNoticeID: UUID?

        var locked: Bool { operation != nil || shared != nil }
        var refreshPending: Bool { operation?.succeeded == true || shared == .refreshPending }

        func latest(_ candidate: CodexCardReading?) -> CodexCardReading? {
            guard let candidate, candidate.fetchedAt >= (reading?.fetchedAt ?? .distantPast) else { return reading }
            return candidate
        }
    }

    private struct Selection {
        let choice: CodexResetChoice
        let reading: CodexCardReading
        let submission: CodexResetSubmission
    }

    private static let store = SnapshotStore(file: URL.applicationSupportDirectory.appending(path: "codex-reset-readings.json"))
    private var records: [CodexResetKey: Record]?
    private var current: CodexResetKey?
    private var status: CodexResetReply.Status?
    private var preparing: CodexResetKey?
    private var selection: Selection?
    private var previewReading: CodexCardReading?
    private var sending: [CodexResetKey: Task<Void, Never>] = [:]
    private var checking: CodexResetKey?
    private(set) var pageVisible = false
    private var networkAvailable = true
    private var query: Task<Void, Never>?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var lastLogin: CodexResetKey?
    @ObservationIgnored private var pendingReportSource: String?
    private var notice: CodexResetFeedback?
    var restoredFocus: CodexResetKey?
    var choice: CodexResetChoice? { selection?.choice }
    var feedback: CodexResetFeedback? {
        guard pageVisible else { return nil }
        if let notice { return notice }
        guard let current, let id = records?[current]?.pendingSuccessNoticeID else { return nil }
        return CodexResetFeedback(id: id, kind: .used, key: current)
    }

    init() {
        loadRecords()
    }

    private func loadRecords() {
        do {
            let data = try Data(contentsOf: Self.store.file)
            records = try JSONDecoder().decode([CodexResetKey: Record].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            records = [:]
        } catch {
            // A locked or unreadable journal cannot prove that no request is pending.
            records = nil
        }
    }

    private func save(_ record: Record?, for key: CodexResetKey) throws {
        guard var next = records else { throw CocoaError(.fileReadUnknown) }
        next[key] = record
        try Self.store.write(JSONEncoder().encode(next))
        records = next
    }

    func removeReadings(for source: String) {
        guard let records else { return }
        let kept = records.filter { $0.key.source != source || $0.value.locked }
        self.records = kept
        try? Self.store.write(JSONEncoder().encode(kept))
    }

    private func hasPending(account: String) -> Bool {
        records?.contains { $0.key.account == account && $0.value.locked } ?? true
    }

    private func source(in model: MobileModel) -> PairedSource? {
        guard networkAvailable, !model.isRemoving, model.pendingSourceID == nil,
              let snapshot = model.snapshot, snapshot.offlineSince == nil else { return nil }
        return model.sources.first { $0.id == snapshot.sourceID }
    }

    private func matches(_ key: CodexResetKey, in model: MobileModel) -> Bool {
        guard !key.account.isEmpty, model.snapshot?.sourceID == key.source else { return false }
        return model.snapshot?.report.quotaAccounts.contains {
            $0.provider == "codex" && $0.account == key.account
        } == true
    }

    private func sourceIssue(_ status: CodexResetReply.Status?) -> CodexResetReply.Status? {
        switch status {
        case .offline, .unsupportedSource, .unsupportedCLI, .disabled, .paused, .unauthorized,
             .unavailable, .needsLogin, .accountChanged, .sourceChanged:
            return status
        default:
            return nil
        }
    }

    func state(for key: CodexResetKey, in model: MobileModel, now: Date) -> CodexCardState {
        let record = records?[key]
        let reading = current == key ? selection?.reading ?? previewReading ?? record?.reading : record?.reading
        let historical = current?.source == key.source && current != key
        var result = current == key ? status : sourceIssue(status)
        if record?.refreshPending == true {
            result = .succeeded
        } else if record?.shared == .uncertain {
            result = .uncertain
        } else if !networkAvailable || model.snapshot?.offlineSince != nil || status == .offline {
            result = .offline
        } else if record?.operation != nil {
            result = .uncertain
        } else if historical {
            result = .needsLogin
        } else if result == .ready {
            if hasPending(account: key.account) {
                result = .unavailable
            } else if model.snapshot?.isStale(at: now) != false || reading?.expirations.first.map({ $0 > now }) != true {
                result = .stale
            }
        }
        let activity: CodexCardState.Activity
        if result == .succeeded {
            activity = .idle
        } else if sending[key] != nil {
            activity = .sending
        } else {
            activity = preparing == key ? .preparing : checking == key ? .checking : .idle
        }
        return CodexCardState(status: result, reading: reading, operation: record?.operation,
                              activity: activity, historical: historical)
    }

    func setVisible(_ visible: Bool, in model: MobileModel) {
        if visible { current = nil }
        pageVisible = visible
        if !visible {
            notice = nil
            cancel()
        } else if !model.isRefreshing {
            refresh(in: model)
        }
    }

    func networkChanged(available: Bool, in model: MobileModel) {
        let reconnected = !networkAvailable && available
        networkAvailable = available
        if !available { invalidate(in: model, reason: .disconnected) }
        if reconnected, !model.isRefreshing { refresh(in: model) }
    }

    func invalidate(in model: MobileModel, reason: CodexResetFeedback.Kind) {
        if reason == .sourceChanged {
            lastLogin = nil
            pendingReportSource = nil
        }
        let interrupted = preparing ?? choice?.key
        cancel()
        stopRecovery()
        current = nil
        status = reason == .disconnected ? .offline : .unavailable
        if let interrupted, interrupted.source == model.snapshot?.sourceID {
            notice = CodexResetFeedback(kind: reason, key: interrupted)
        }
    }

    func cancel() {
        query?.cancel()
        query = nil
        preparing = nil
        selection = nil
        previewReading = nil
    }

    private func stopRecovery() {
        recovery?.cancel()
        recovery = nil
        checking = nil
    }

    func expire(_ choice: CodexResetChoice, in model: MobileModel) {
        guard self.choice == choice else { return }
        refresh(in: model)
    }

    func presentedSuccess(for key: CodexResetKey, operationID: String) {
        guard pageVisible, var record = records?[key], record.operation?.id == operationID,
              record.operation?.succeeded == true, record.operation?.announceResult == true else { return }
        record.operation?.announceResult = false
        records?[key] = record
        try? save(record, for: key)
    }

    func present(_ message: CodexResetFeedback) -> Bool {
        guard feedback?.id == message.id else { return false }
        if message.kind == .used, var record = records?[message.key], record.pendingSuccessNoticeID == message.id {
            notice = message
            record.pendingSuccessNoticeID = nil
            records?[message.key] = record
            try? save(record, for: message.key)
        }
        return true
    }

    func dismiss(_ message: CodexResetFeedback) {
        if notice?.id == message.id { notice = nil }
    }

    func refresh(in model: MobileModel, official: Bool = false) {
        if records == nil { loadRecords() }
        guard let source = source(in: model) else {
            invalidate(in: model, reason: .disconnected)
            return
        }
        let interrupted = preparing ?? choice?.key
        let expiry = choice?.expiresAt
        cancel()
        stopRecovery()
        if notice?.key.source != source.id { notice = nil }
        status = nil
        guard let previous = records else { status = .unavailable; return }
        let paths = model.paths.readPlan(for: source).plan
        defer { recover(in: model, source: source, paths: paths) }
        guard pageVisible, model.snapshot?.report.quotaAccounts.contains(where: { $0.provider == "codex" }) == true else { return }

        // A receipt names an earlier login. Only a fresh, unscoped read identifies the current account.
        current = nil
        query = Task {
            defer { if !Task.isCancelled { query = nil } }
            let discovery = CodexResetQuery(action: .read)
            let reply = try? await model.client.queryCodexReset(discovery, source: source.id, paths: paths)
            guard !Task.isCancelled, pageVisible, self.source(in: model) == source else { return }
            if let interrupted {
                if interrupted.source != source.id || reply?.status == .sourceChanged {
                    showFeedback(for: .sourceChanged, key: interrupted)
                } else if reply?.status == .accountChanged || reply?.account.map({ $0 != interrupted.account }) == true {
                    showFeedback(for: .accountChanged, key: interrupted)
                } else if reply?.status == .offline {
                    showFeedback(for: .offline, key: interrupted)
                } else if expiry.map({ $0 <= .now }) == true || reply?.status == .noCredit {
                    showFeedback(for: .noCredit, key: interrupted)
                }
            }
            if let account = reply?.account {
                let key = CodexResetKey(source: source.id, account: account)
                if let original = previous[key]?.operation, records?[key]?.operation == nil {
                    if pendingReportSource == source.id { return }
                    if reply?.operationId == original.id {
                        refresh(in: model)
                        return
                    }
                }
            }
            receive(reply, for: discovery, source: source.id, in: model)

            guard official, let key = current, matches(key, in: model),
                  records?[key]?.operation == nil, records?[key]?.shared != .uncertain,
                  let reply, [.ready, .empty, .missingDetails, .missingReading, .stale, .succeeded].contains(reply.status)
            else { return }
            status = nil
            let request = CodexResetQuery(action: .read, account: key.account, refresh: true)
            let update = try? await model.client.queryCodexReset(request, source: source.id, paths: paths)
            guard !Task.isCancelled, pageVisible, self.source(in: model) == source, current == key else { return }
            if update?.status == .accountChanged || update?.account.map({ $0 != key.account }) == true {
                refresh(in: model)
                return
            }
            receive(update, for: request, source: source.id, in: model)
        }
    }

    private func recover(in model: MobileModel, source: PairedSource, paths: PathPlan) {
        let discovery = query
        recovery = Task {
            // Discovery may reveal another receipt, or be cancelled when leaving the quota page.
            await discovery?.value
            guard !Task.isCancelled, let records else { return }
            for (key, record) in records where key.source == source.id {
                guard !Task.isCancelled, self.source(in: model) == source else { return }
                guard let original = record.operation else { continue }
                // The submission outlives the view. A cancelled recovery never cancels the submission.
                await sending[key]?.value
                guard !Task.isCancelled, self.source(in: model) == source else { return }
                guard let operation = self.records?[key]?.operation, operation.id == original.id,
                      operation.expiresAt == original.expiresAt else { continue }
                checking = key
                let request = CodexResetQuery(action: .status, account: key.account, operationId: operation.id,
                                              refresh: operation.succeeded)
                let reply = try? await model.client.queryCodexReset(request, source: key.source, paths: paths)
                if !Task.isCancelled { checking = nil }
                resolve(reply, for: key, operation: operation, in: model)
            }
        }
    }

    private func receive(_ reply: CodexResetReply?, for request: CodexResetQuery, source: String, in model: MobileModel) {
        guard let reply, let account = reply.account, !account.isEmpty else {
            current = nil
            status = sourceIssue(reply?.status) ?? .unavailable
            if let status, [.accountChanged, .sourceChanged, .needsLogin].contains(status) { lastLogin = nil }
            return
        }
        let key = CodexResetKey(source: source, account: account)
        if let notice, notice.key != key, notice.kind != .accountChanged, notice.kind != .sourceChanged {
            self.notice = nil
        }
        current = key
        lastLogin = key
        guard matches(key, in: model) else { status = nil; return }
        var record = records?[key] ?? Record()
        let reading = CodexCardReading(reply.snapshot)
        let latest = record.latest(reading)
        let validReading = reading != nil && reading == latest
        let reportsCards = [.ready, .empty, .missingDetails].contains(reply.status)
        let used = reply.status == .succeeded && reply.refreshPending == true
        let pendingReceipt = used || reply.status == .uncertain
        if pendingReceipt {
            // A receipt belongs only to its account record, even between login discoveries.
            status = nil
        } else if reportsCards && !validReading {
            status = .unavailable
        } else if reply.status == .succeeded {
            status = latest?.count == 0 ? .empty : .stale
        } else {
            status = reply.status
        }
        var shouldUpdateReport = false
        if let operation = record.operation {
            if used, !operation.succeeded {
                resolve(reply, for: key, operation: operation, in: model)
                return
            }
            // A concurrent read may update availability but cannot settle the saved request.
            guard request.action == .read, latest != record.reading, reportsCards || reply.status == .stale else { return }
        } else if pendingReceipt {
            if record.shared == .refreshPending && !used { return }
            if let id = reply.operationId, !id.isEmpty {
                if let expiry = reply.expiresAt.flatMap(UsageDay.timestamp) {
                    record.operation = CodexResetOperation(id: id, expiresAt: expiry, succeeded: used, announceResult: false)
                    record.shared = nil
                } else if record.shared == nil {
                    record.shared = .uncertain
                }
            } else {
                record.shared = used ? .refreshPending : .uncertain
            }
        } else if request.action == .read, validReading, reply.refreshPending != true,
                  reportsCards || reply.status == .succeeded {
            shouldUpdateReport = request.refresh || record.shared == .refreshPending
            record.shared = nil
        }
        if request.action == .read {
            record.reading = latest
        } else if !record.locked {
            previewReading = latest
            return
        }
        do {
            try save(record, for: key)
            if shouldUpdateReport { requestReportUpdate(for: key.source, in: model) }
        } catch {
            if record.locked || records?[key]?.locked != true { records?[key] = record }
            status = .unavailable
        }
    }

    func prepare(_ key: CodexResetKey, accountName: String, in model: MobileModel) {
        guard pageVisible, let source = source(in: model), source.id == key.source, matches(key, in: model),
              current == key, choice == nil, preparing == nil, sending[key] == nil, !model.isRefreshing,
              state(for: key, in: model, now: .now).status == .ready,
              let first = records?[key]?.reading?.expirations.first else { return }
        cancel()
        preparing = key
        restoredFocus = nil
        let paths = model.paths.readPlan(for: source).plan
        query = Task {
            defer { if !Task.isCancelled { query = nil } }
            let request = CodexResetQuery(action: .prepare, account: key.account)
            let reply = try? await model.client.queryCodexReset(request, source: key.source, paths: paths)
            guard !Task.isCancelled, preparing == key, pageVisible, self.source(in: model) == source,
                  matches(key, in: model) else { return }
            preparing = nil
            if let account = reply?.account, account != key.account {
                showFeedback(for: .accountChanged, key: key)
                refresh(in: model)
                return
            }
            guard let reply, reply.status == .prepared else {
                receive(reply, for: request, source: source.id, in: model)
                if let reply, reply.status != .succeeded && reply.status != .uncertain {
                    showFeedback(for: reply.status, key: key)
                    if [.expired, .quotaChanged, .accountChanged].contains(reply.status) { refresh(in: model) }
                }
                return
            }
            guard reply.account == key.account, let reading = CodexCardReading(reply.snapshot),
                  let expires = reply.expiresAt.flatMap(UsageDay.timestamp), expires == first,
                  reading.expirations.first == expires, expires > .now,
                  let until = reply.validUntil.flatMap(UsageDay.timestamp), until > .now,
                  let id = reply.operationId, !id.isEmpty, let secret = reply.confirmation, !secret.isEmpty else {
                if first <= .now { showFeedback(for: .noCredit, key: key) }
                refresh(in: model)
                return
            }
            let label = reply.accountLabel.flatMap { $0 == "Codex" || $0.isEmpty ? nil : $0 } ?? accountName
            let choice = CodexResetChoice(key: key, accountName: label, computer: source.name, expiresAt: expires,
                                          deadline: min(until, expires))
            let submission = CodexResetSubmission(account: key.account, operationId: id, confirmation: secret)
            selection = Selection(choice: choice, reading: reading, submission: submission)
        }
    }

    func confirm(_ choice: CodexResetChoice, in model: MobileModel) {
        guard let selected = selection, selected.choice == choice else { return }
        let key = choice.key
        guard pageVisible, choice.deadline > .now, current == key,
              let source = source(in: model), source.id == key.source, source.name == choice.computer,
              matches(key, in: model), sending[key] == nil, !model.isRefreshing,
              state(for: key, in: model, now: .now).status == .ready,
              var record = records?[key], record.reading?.expirations.first == choice.expiresAt,
              selected.reading.expirations.first == choice.expiresAt else {
            expire(choice, in: model)
            return
        }
        selection = nil
        let operation = CodexResetOperation(id: selected.submission.operationId, expiresAt: choice.expiresAt)
        record.operation = operation
        do {
            try save(record, for: key)
        } catch {
            status = .unavailable
            return
        }
        status = nil
        let paths = model.paths.readPlan(for: source).plan
        sending[key] = Task {
            let reply = try? await model.client.submitCodexReset(selected.submission, source: key.source, paths: paths)
            sending[key] = nil
            resolve(reply, for: key, operation: operation, in: model, directSubmission: true)
        }
    }

    private func resolve(_ reply: CodexResetReply?, for key: CodexResetKey,
                         operation: CodexResetOperation, in model: MobileModel, directSubmission: Bool = false) {
        // The bridge request is bound to key.source. The selected source can change while it runs.
        guard let reply, var record = records?[key], let stored = record.operation, stored.id == operation.id,
              let expiresAt = stored.expiresAt, expiresAt == operation.expiresAt else { return }
        if reply.status == .offline {
            // Only a direct path selection failure proves that the POST was never sent.
            guard directSubmission, reply.account == nil, reply.accountLabel == nil, reply.operationId == nil,
                  reply.expiresAt == nil, reply.snapshot == nil, reply.refreshPending == nil,
                  reply.confirmation == nil, reply.validUntil == nil else { return }
        } else {
            guard reply.account == key.account, reply.operationId == stored.id,
                  reply.expiresAt.flatMap(UsageDay.timestamp) == expiresAt else { return }
        }
        switch reply.status {
        case .succeeded:
            if reply.refreshPending == true {
                record.operation?.succeeded = true
                records?[key] = record
                try? save(record, for: key)
                return
            }
            record.reading = record.latest(CodexCardReading(reply.snapshot))
            if stored.announceResult { record.pendingSuccessNoticeID = UUID() }
        case .offline, .expired, .quotaChanged, .noCredit, .nothingToReset, .needsLogin, .accountChanged,
             .sourceChanged, .disabled, .paused, .unsupportedCLI, .missingReading, .stale, .unavailable, .unauthorized:
            guard !stored.succeeded else { return }
        default:
            return
        }
        record.operation = nil
        let paired = model.sources.contains { $0.id == key.source }
        do {
            try save(paired ? record : nil, for: key)
        } catch {
            if reply.status == .succeeded { records?[key]?.operation?.succeeded = true }
            return
        }
        guard paired else { return }
        if reply.status == .succeeded { requestReportUpdate(for: key.source, in: model) }
        guard pageVisible, lastLogin == key, matches(key, in: model), !model.isRemoving, model.pendingSourceID == nil else { return }
        if reply.status == .offline {
            // The failed probe describes this submission, not the current connection.
            showFeedback(for: .offline, key: key)
            if current == key, status == nil, query == nil, !model.isRefreshing, source(in: model) != nil {
                refresh(in: model)
            }
            return
        }
        guard current == key else { return }
        if stored.announceResult {
            showFeedback(for: reply.status == .expired && expiresAt <= .now ? .noCredit : reply.status, key: key)
        }
        if reply.status == .expired, let status, [.ready, .empty, .missingDetails].contains(status) { return }
        status = reply.status == .succeeded ? (record.reading?.count == 0 ? .empty : nil) : reply.status
        if [.expired, .quotaChanged, .accountChanged].contains(reply.status) {
            refresh(in: model)
        }
    }

    // A report fetch can predate the receipt. Coalesce a follow-up outside the cancellable card query.
    private func requestReportUpdate(for source: String, in model: MobileModel) {
        guard (model.pendingSourceID ?? model.snapshot?.sourceID) == source,
              !model.isRemoving, pendingReportSource != source else { return }
        pendingReportSource = source
        Task { await updateReport(for: source, in: model) }
    }

    private func updateReport(for source: String, in model: MobileModel) async {
        guard pendingReportSource == source else { return }
        if model.isRefreshing || query != nil || selection != nil {
            withObservationTracking {
                _ = model.isRefreshing
                _ = query
                _ = selection
            } onChange: { [weak self, weak model] in
                Task { @MainActor in
                    guard let self, let model else { return }
                    await self.updateReport(for: source, in: model)
                }
            }
            return
        }
        pendingReportSource = nil
        guard self.source(in: model)?.id == source else { return }
        await model.refresh()
    }

    private func showFeedback(for status: CodexResetReply.Status, key: CodexResetKey) {
        let kind: CodexResetFeedback.Kind
        switch status {
        case .nothingToReset: kind = .unnecessary
        case .accountChanged: kind = .accountChanged
        case .sourceChanged: kind = .sourceChanged
        case .offline: kind = .disconnected
        case .noCredit: kind = .unavailable
        default: return
        }
        notice = CodexResetFeedback(kind: kind, key: key)
    }
}
