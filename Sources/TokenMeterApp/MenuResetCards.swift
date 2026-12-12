import Foundation
import Network
import TokenMeterCore

struct CodexResetQuery: Encodable {
    enum Action: String, Encodable { case read, prepare, status }
    let action: Action
    var account: String?
    var operationId: String?
    var refresh: Bool?
    var needsFreshReading: Bool { action == .prepare || refresh == true }
}

enum CodexResetStatus: String, Decodable {
    case ready, empty, missingDetails, missingReading, stale, prepared
    case disabled, paused, needsLogin, accountChanged, sourceChanged, unauthorized
    case unsupportedSource, unsupportedCLI, expired, quotaChanged, noCredit, nothingToReset
    case offline, unavailable, uncertain, succeeded
}

struct CodexResetReply: Decodable {
    let status: CodexResetStatus
    var account: String?
    var accountLabel: String?
    var snapshot: ProviderUsageSnapshot?
    var operationId: String?
    var confirmation: String?
    var expiresAt: Date?
    var validUntil: Date?
    var refreshPending: Bool?
}

private struct ResetSubmission: Encodable {
    let account: String
    let operationId: String
    let confirmation: String
    let confirmed = true
}

struct ResetCardReading: Codable, Equatable {
    let summary: ResetCreditSummary
    let fetchedAt: Date

    init(summary: ResetCreditSummary, fetchedAt: Date) {
        self.summary = summary
        self.fetchedAt = fetchedAt
    }

    init?(_ snapshot: ProviderUsageSnapshot?) {
        guard let snapshot, snapshot.providerId == "codex", let summary = snapshot.resetCredits,
              summary.availableCount >= 0 else { return nil }
        self.init(summary: summary, fetchedAt: snapshot.fetchedAt)
    }

    func items(at now: Date) -> [ResetCreditDisplayItem] {
        let valid = ResetCreditDisplay.items(for: summary, now: now).filter { $0.credit.expiresAt != nil }
        return Array(valid.prefix(summary.availableCount))
    }
}

private struct ResetOperation: Equatable {
    let source: String
    let account: String
    let id: String
    let expiresAt: Date
}

// 本机每个账号只保留一条未决操作。即使设备身份变化，也不能替换旧来源的记录。
private struct ResetReceipt: Codable {
    let source: String
    let account: String
    let operationId: String
    let expiresAt: Date
    let reading: ResetCardReading
    var refreshPending = false

    var operation: ResetOperation {
        ResetOperation(source: source, account: account, id: operationId, expiresAt: expiresAt)
    }

    static func load(from url: URL) throws -> Self? {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func save(to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(self)
        if refreshPending {
            guard try Self.load(from: url)?.operation == operation else {
                throw CocoaError(.fileWriteFileExists)
            }
            try data.write(to: url, options: .atomic)
        } else {
            try data.write(to: url, options: .withoutOverwriting)
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct ResetCardState {
    enum Activity { case loading, preparing, using, checking, refreshing }
    struct Selection {
        let id: String
        let label: String
        let item: ResetCreditDisplayItem
        let validUntil: Date
    }

    var reading: ResetCardReading?
    var status: CodexResetStatus = .missingReading
    var online = false
    var activity: Activity?
    var selection: Selection?
    var notice: CodexResetStatus?

    static func readOnly(_ snapshot: ProviderUsageSnapshot) -> Self? {
        guard let summary = snapshot.resetCredits, summary.availableCount > 0 else { return nil }
        return Self(reading: ResetCardReading(summary: summary, fetchedAt: snapshot.fetchedAt))
    }

    var pending: Bool { status == .uncertain || status == .succeeded }
    var visible: Bool {
        if notice != nil || pending || selection != nil || activity == .using { return true }
        if let reading { return reading.summary.availableCount > 0 }
        return status != .empty && status != .paused && status != .disabled
    }

    func canPrepare(at now: Date) -> Bool {
        online && status == .ready && activity == nil && selection == nil && notice == nil
            && reading?.items(at: now).first != nil
    }
}

extension ProviderStore {
    var menuResetContext: MenuResetCards.Context? {
        guard isProviderEnabled("codex") else { return nil }
        return .init(source: localDeviceID, account: codexSnapshotAccount,
                     snapshot: providerSnapshots.first { $0.providerId == "codex" }, paused: isScanPaused)
    }
}

@MainActor
final class MenuResetCards: ObservableObject {
    struct Context: Equatable {
        let source: String?
        let account: String?
        let snapshot: ProviderUsageSnapshot?
        let paused: Bool
    }

    @Published private(set) var state = ResetCardState()
    private weak var store: ProviderStore?
    private let feed: DesktopAccountFeed
    private var presented = false
    private var expanded = false
    private var context: Context?
    private var monitor: NWPathMonitor?
    private var request: Task<Void, Never>?
    private var expiration: Task<Void, Never>?
    private var generation = 0
    private var account: String?
    private var target: ResetCredit?
    private var submission: ResetSubmission?
    private var receipt: ResetReceipt?
    private var observedOperation: ResetOperation?
    private var operation: ResetOperation? { receipt?.operation ?? observedOperation }

    init(store: ProviderStore) {
        self.store = store
        feed = store.accountFeed
    }

    private var currentContext: Context? {
        presented && expanded ? store?.menuResetContext : nil
    }

    var deviceName: String? {
        guard let node = store?.dailyNodeSummary, node.includesRemote else { return nil }
        return node.devices.first { $0.local && $0.id == context?.source }?.name
    }

    func show() {
        presented = true
        update()
    }

    func close() {
        presented = false
        update()
    }

    func setExpanded(_ value: Bool) {
        expanded = value
        update()
    }

    func update() {
        let next = currentContext
        guard context != next else { return }
        if let next, let previous = context, previous.source == next.source,
           previous.account == next.account, previous.paused == next.paused {
            context = next
            if state.activity == .using || state.activity == .checking || state.activity == .refreshing { return }
            if state.selection != nil || state.activity == .preparing {
                let current = ResetCardReading(next.snapshot)
                if next.snapshot?.status != .ok || current?.summary != ResetCardReading(previous.snapshot)?.summary
                    || next.snapshot?.groups != previous.snapshot?.groups {
                    cancelSelection()
                } else {
                    return
                }
            }
            if monitor != nil { read() }
            return
        }

        generation += 1
        request?.cancel()
        expiration?.cancel()
        monitor?.cancel()
        monitor = nil
        submission = nil
        target = nil
        receipt = nil
        observedOperation = nil
        account = nil
        context = next
        state = ResetCardState(reading: ResetCardReading(next?.snapshot))
        guard let next else { return }
        if let cached = next.account, Self.validID(cached),
           let source = next.source, Self.validID(source) {
            do {
                try restore(account: cached)
                if receipt != nil { account = cached }
            } catch {
                state.status = .uncertain
            }
        }
        if !state.pending {
            if next.paused { state.status = .paused }
            else { state.activity = .loading }
        }
        let path = NWPathMonitor()
        monitor = path
        path.pathUpdateHandler = { [weak self, weak path] change in
            Task { @MainActor in
                guard let self, let path, self.monitor === path else { return }
                self.connectionChanged(online: change.status == .satisfied)
            }
        }
        path.start(queue: .main)
    }

    private func connectionChanged(online: Bool) {
        let changed = state.online != online
        state.online = online
        if !online {
            cancelSelection()
            if state.activity == .using { state.status = .uncertain }
            else if state.status == .ready { state.status = .stale }
        }
        guard state.activity != .using, state.activity != .checking, state.activity != .refreshing else { return }
        if changed || state.activity == .loading || state.pending { read() }
    }

    private static func validID(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func receiptURL(_ account: String) -> URL {
        feed.resetReceiptsURL.appendingPathComponent(account + ".json")
    }

    private func restore(account: String) throws {
        let saved = try ResetReceipt.load(from: receiptURL(account))
        guard let saved else { return }
        guard saved.account == account, saved.source == context?.source else {
            throw CocoaError(.fileReadCorruptFile)
        }
        receipt = saved
        state.reading = saved.reading
        state.status = saved.refreshPending ? .succeeded : .uncertain
    }

    func read() {
        guard let context, state.activity == nil || state.activity == .loading else { return }
        if let operation {
            check(operation, refresh: false)
            return
        }
        if context.paused {
            state.status = .paused
            state.activity = nil
            return
        }
        let checking = state.online && state.status == .uncertain
        query(CodexResetQuery(action: .read, account: account), activity: checking ? .checking : state.activity)
    }

    func retry() {
        guard state.activity == nil, state.online, context == currentContext else { return }
        if let operation {
            check(operation, refresh: state.status == .succeeded)
            return
        }
        let refresh = state.status != .uncertain
        query(CodexResetQuery(action: .read, account: account, refresh: refresh),
              activity: refresh ? .refreshing : .checking)
    }

    func prepare(_ displayed: ResetCredit?) {
        let now = Date()
        guard let account, state.canPrepare(at: now), context == currentContext,
              let displayed, state.reading?.items(at: now).first?.credit == displayed else { return }
        target = displayed
        query(CodexResetQuery(action: .prepare, account: account), activity: .preparing)
    }

    private func check(_ operation: ResetOperation, refresh: Bool) {
        guard operation.account == account, operation.source == currentContext?.source else { return }
        query(CodexResetQuery(action: .status, account: operation.account, operationId: operation.id, refresh: refresh),
              activity: refresh ? .refreshing : .checking)
    }

    // 来源由当前本机 CLI 上下文确定，回执的三个字段都必须来自响应。
    private func receivedOperation(_ reply: CodexResetReply) -> ResetOperation? {
        guard let source = context?.source, Self.validID(source), source == currentContext?.source,
              let owner = reply.account, owner == account, let id = reply.operationId, id.count == 36,
              let expires = reply.expiresAt else { return nil }
        return ResetOperation(source: source, account: owner, id: id, expiresAt: expires)
    }

    private func query(_ query: CodexResetQuery, activity: ResetCardState.Activity?) {
        request?.cancel()
        state.activity = activity
        let generation = generation
        request = Task { [weak self, feed] in
            let reply = await feed.queryReset(query)
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            if self.context != self.currentContext {
                self.update()
                guard !Task.isCancelled, generation == self.generation else { return }
            }
            self.state.activity = nil
            if let id = query.operationId {
                self.receiveResult(reply, id: id, submitted: false)
            } else {
                self.receiveReading(reply, query: query)
            }
        }
    }

    private func receiveReading(_ reply: CodexResetReply, query: CodexResetQuery) {
        let preparing = query.action == .prepare
        defer { if preparing { target = nil } }
        let reading = ResetCardReading(reply.snapshot)
        if let selection = state.selection {
            if reply.status == .ready, reply.account == account,
               reading?.items(at: .now).first?.credit == selection.item.credit { return }
            cancelSelection()
        }
        guard let owner = reply.account, Self.validID(owner),
              query.account == nil || owner == query.account else {
            guard !state.pending else { return }
            state.status = reply.account == nil ? reply.status : .accountChanged
            if state.status == .accountChanged || state.status == .needsLogin { account = nil }
            if [.ready, .prepared, .succeeded].contains(state.status) { state.status = .unavailable }
            if !state.pending && (preparing || query.refresh == true) { state.notice = state.status }
            return
        }
        if let cached = context?.account, cached != owner {
            guard !state.pending else { return }
            account = owner
            state.status = .accountChanged
            if query.refresh == true { reloadQuotas() }
            return
        }
        account = owner
        do {
            try restore(account: owner)
        } catch {
            state.status = .uncertain
            return
        }
        if let receipt {
            check(receipt.operation, refresh: false)
            return
        }

        if reply.status == .uncertain || (reply.status == .succeeded && (reply.refreshPending == true || reading == nil)) {
            if context?.account != owner && !state.pending { state.reading = nil }
            if state.status != .succeeded { state.status = reply.status }
            if let reading { state.reading = reading }
            observedOperation = receivedOperation(reply)
            return
        }
        if state.pending && (![.ready, .empty, .missingDetails, .succeeded].contains(reply.status) || reading == nil) { return }
        if state.pending || query.refresh == true { reloadQuotas() }
        if let reading { state.reading = reading }

        if preparing, reply.status == .prepared {
            receiveSelection(reply, reading: reading, owner: owner)
            return
        }
        if reply.status == .ready {
            guard reading != nil, let source = context?.source, Self.validID(source), context?.account == owner,
                  context?.snapshot?.status == .ok, reading == ResetCardReading(context?.snapshot) else {
                state.status = .stale
                return
            }
        }
        if reply.status == .succeeded {
            state.status = .stale
            if query.refresh == true { read() }
            return
        }
        state.status = reply.status
        if preparing || (query.refresh == true && [.unavailable, .offline, .needsLogin, .missingReading].contains(reply.status)) {
            state.notice = reply.status
        }
    }

    private func receiveSelection(_ reply: CodexResetReply, reading: ResetCardReading?, owner: String) {
        let now = Date()
        guard state.online, context?.account == owner, let label = reply.accountLabel, !label.isEmpty,
              let id = reply.operationId, let secret = reply.confirmation, id.count == 36, secret.count == 36,
              let validUntil = reply.validUntil, validUntil > now, let expires = reply.expiresAt,
              let first = reading?.items(at: now).first, first.credit.expiresAt == expires,
              target == first.credit else {
            state.status = .stale
            state.notice = .noCredit
            return
        }
        submission = ResetSubmission(account: owner, operationId: id, confirmation: secret)
        let deadline = min(validUntil, expires)
        state.selection = .init(id: id, label: label.replacingOccurrences(of: "***", with: "•••"),
                                item: first, validUntil: deadline)
        expiration = Task { [weak self] in
            try? await Task.sleep(for: .seconds(deadline.timeIntervalSince(now)))
            guard !Task.isCancelled, self?.state.selection?.id == id else { return }
            self?.cancelSelection()
            self?.read()
        }
    }

    func cancelSelection() {
        guard state.selection != nil || state.activity == .preparing else { return }
        request?.cancel()
        expiration?.cancel()
        submission = nil
        target = nil
        state.selection = nil
        state.activity = nil
    }

    func confirm(_ id: String) {
        guard let choice = state.selection, choice.id == id, let submission, submission.operationId == id,
              let reading = state.reading, let expires = choice.item.credit.expiresAt, let source = context?.source,
              let account, account == submission.account, state.activity == nil, receipt == nil else { return }
        cancelSelection()
        guard state.online, choice.validUntil > Date(), context == currentContext, context?.account == account else {
            read()
            return
        }
        let saved = ResetReceipt(source: source, account: account, operationId: id, expiresAt: expires, reading: reading)
        let input: Pipe
        do {
            input = try DesktopAccountFeed.resetInput(submission)
            try saved.save(to: receiptURL(account))
        } catch {
            state.status = .unavailable
            state.notice = .unavailable
            return
        }
        receipt = saved
        state.activity = .using
        let generation = generation
        // 已确认的命令不隶属于视图或只读请求。关闭后由原核对号恢复，不重发。
        Task { [weak self, feed] in
            let reply = await feed.submitReset(input)
            guard let self, self.generation == generation, self.receipt?.operationId == id else { return }
            self.update()
            guard self.generation == generation else { return }
            self.state.activity = nil
            self.receiveResult(reply, id: id, submitted: true)
        }
    }

    private func receiveResult(_ reply: CodexResetReply, id: String, submitted: Bool) {
        guard let account, let operation, operation.id == id else { return }
        let status = receivedOperation(reply) == operation ? reply.status : .uncertain
        let local = receipt != nil
        let reading = ResetCardReading(reply.snapshot)
        if status == .succeeded && (reply.refreshPending == true || reading == nil) {
            state.status = .succeeded
            if var saved = receipt, !saved.refreshPending {
                saved.refreshPending = true
                receipt = saved
                try? saved.save(to: receiptURL(account))
            }
            return
        }
        let rejected = [.expired, .quotaChanged, .noCredit, .nothingToReset, .needsLogin, .accountChanged,
                        .paused, .disabled, .unsupportedCLI, .unavailable, .missingReading].contains(status)
        let knownSuccess = state.status == .succeeded || receipt?.refreshPending == true
        guard status == .succeeded || (!knownSuccess && rejected) else {
            state.status = knownSuccess ? .succeeded : .uncertain
            if submitted && state.online { check(operation, refresh: false) }
            return
        }
        if local {
            do {
                let url = receiptURL(account)
                guard let saved = try ResetReceipt.load(from: url), saved.operation == operation else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if saved.refreshPending && status != .succeeded {
                    receipt = saved
                    state.status = .succeeded
                    return
                }
                try FileManager.default.removeItem(at: url)
            } catch {
                state.status = status == .succeeded ? .succeeded : .uncertain
                return
            }
        }
        receipt = nil
        observedOperation = nil
        if status == .succeeded {
            state.reading = reading
            reloadQuotas()
        }
        state.status = .stale
        if local { state.notice = status }
        read()
    }

    func dismissNotice() {
        state.notice = nil
    }

    private func reloadQuotas() {
        Task { [weak store] in await store?.reloadAccountSnapshots(fromFileChange: true) }
    }
}
