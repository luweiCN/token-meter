import Foundation
import Observation

enum CodexAutoLead: Int, Codable, CaseIterable {
    case five = 5, ten = 10, fifteen = 15, thirty = 30, hour = 60

    var title: String {
        self == .hour ? mobileText("1 小时", "1 hour") : mobileText("\(rawValue) 分钟", "\(rawValue) minutes")
    }

    var short: String {
        self == .hour ? title : mobileText(title, "\(rawValue) min")
    }
}

struct CodexAutoRequest: Encodable, Sendable {
    enum Action: String, Encodable { case read, set, status }
    let action: Action
    var account: String?
    var version: String?
    var changeId: String?
    var enabled: Bool?
    var leadMinutes: CodexAutoLead?
}

struct CodexAutoProgress: Codable, Sendable {
    let group: String
    let generation: UInt64
    let enabled: [UInt64]
    let lead: [UInt64]

    var valid: Bool {
        group.utf8.count == 64 && group.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
            (1...64).contains(generation) && (1...32).contains(enabled.count) && lead.count == enabled.count
    }
}

struct CodexAutoValue: Codable, Sendable {
    let source: String
    let account: String
    let accountLabel: String
    let executor: String
    let executorName: String
    var enabled: Bool
    var leadMinutes: CodexAutoLead
    let version: String
    let enabledVersion: String
    let leadVersion: String
    var enabledConfirmed: Bool
    var leadConfirmed: Bool
    let checkedAt: String?
    let checkStatus: String?
    let expiresAt: String?
    let waitingForExpiry: Bool?
    let progress: CodexAutoProgress?

    var key: CodexResetKey { .init(source: source, account: account) }
    var confirmed: Bool { enabledConfirmed && leadConfirmed }
    var summary: String {
        enabled ? mobileText("已开启 · 提前 \(leadMinutes.title)", "On · \(leadMinutes.short) before expiry")
            : mobileText("已关闭 · 预选 \(leadMinutes.title)", "Off · \(leadMinutes.short) selected")
    }
}

struct CodexAutoReply: Decodable, Sendable {
    enum Status: String, Decodable {
        case ready, saved, rejected, conflict, uncertain, offline, unauthorized, unsupportedSource
        case sourceChanged, needsLogin, unavailable
    }
    let status: Status
    let source: String?
    let account: String?
    let changeId: String?
    let value: CodexAutoValue?
    let onlyOffline: Bool

    private enum CodingKeys: CodingKey { case status, source, account, changeId }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        status = try fields.decode(Status.self, forKey: .status)
        onlyOffline = status == .offline &&
            (try? decoder.singleValueContainer().decode([String: String].self)) == ["status": "offline"]
        source = try fields.decodeIfPresent(String.self, forKey: .source)
        account = try fields.decodeIfPresent(String.self, forKey: .account)
        changeId = try fields.decodeIfPresent(String.self, forKey: .changeId)
        if let view = try? CodexAutoValue(from: decoder), view.progress?.valid != false,
           ![view.account, view.accountLabel, view.executor, view.executorName, view.version,
             view.enabledVersion, view.leadVersion].contains(where: \.isEmpty) {
            value = view
        } else {
            value = nil
        }
    }
}

@MainActor
@Observable
final class CodexAutoSettings {
    enum Entry: Hashable, Identifiable {
        case settings, quota(CodexResetKey)
        var id: Self { self }
    }

    enum Edit: Codable, Equatable {
        case enabled(Bool), lead(CodexAutoLead)
    }

    private struct Change: Codable {
        let id: String
        let edit: Edit
    }

    struct CardEvidence: Codable {
        let observedAt: Date
        let expiry: Date?
    }

    private struct Reading: Codable {
        let value: CodexAutoValue
        let readAt: Date
        var card: CardEvidence?

        init(_ value: CodexAutoValue, at: Date, previous: Reading?, current: Bool = true) {
            self.value = value
            readAt = at
            if let prior = previous?.value, prior.key == value.key, prior.executor == value.executor,
               prior.progress?.group == value.progress?.group, prior.progress?.generation == value.progress?.generation {
                card = previous?.card
            }
            // A disabled policy may not have inspected cards at all.
            guard current, value.confirmed, let checked = value.checkedAt.flatMap(UsageDay.timestamp),
                  checked <= at, checked >= (card?.observedAt ?? .distantPast) else { return }
            if let expiry = value.expiresAt.flatMap(UsageDay.timestamp), expiry > checked {
                card = CardEvidence(observedAt: checked, expiry: expiry)
            } else if value.checkStatus == "succeeded" || value.checkStatus == "noCredit" {
                card = CardEvidence(observedAt: checked, expiry: nil)
            }
        }
    }

    private struct TurnOff: Codable {
        let executor: String
        let name: String
        let version: String
    }

    private struct Scope: Hashable, Codable {
        let account: String
        let executor: String
        let group: String
    }

    private struct Field<Value: Codable & Equatable>: Codable {
        var value: Value
        var version: String
        var confirmed: Bool
        var readAt: Date
        var clock: [UInt64]
        var awaitingMerge = false

        mutating func accept(_ incoming: Self) -> Bool {
            guard incoming.clock.count == clock.count else { return false }
            let counters = zip(incoming.clock, clock)
            guard counters.allSatisfy({ $0 >= $1 }) else {
                if counters.contains(where: { $0 > $1 }) {
                    // Keep the displayed value but require the next read to cover both branches.
                    clock = counters.map(max)
                    awaitingMerge = true
                }
                return false
            }
            let same = incoming.version == version && incoming.value == value
            guard awaitingMerge || incoming.clock != clock || same else { return false }
            let acknowledged = same && confirmed
            self = incoming
            confirmed = confirmed || acknowledged
            return true
        }
    }

    private struct SharedReading: Codable {
        let generation: UInt64
        var enabled: Field<Bool>
        var lead: Field<CodexAutoLead>
        // The enabled frontier also bounds any unconfirmed close and its successors.
        var closing = false

        init(_ value: CodexAutoValue, progress: CodexAutoProgress, at: Date) {
            generation = progress.generation
            enabled = Field(value: value.enabled, version: value.enabledVersion, confirmed: value.enabledConfirmed,
                            readAt: at, clock: progress.enabled)
            lead = Field(value: value.leadMinutes, version: value.leadVersion, confirmed: value.leadConfirmed,
                         readAt: at, clock: progress.lead)
        }

        func matches(_ value: CodexAutoValue) -> Bool {
            !enabled.awaitingMerge && !lead.awaitingMerge &&
                enabled.version == value.enabledVersion && enabled.value == value.enabled &&
                lead.version == value.leadVersion && lead.value == value.leadMinutes
        }
    }

    private struct Journal: Codable {
        var readings: [String: Reading] = [:]
        var pending: [CodexResetKey: Change] = [:]
        var shared: [Scope: SharedReading]?
        // Older journals have opaque versions only.
        var turnOff: [String: TurnOff] = [:]
        var replacedEnables: [String: Set<String>] = [:]

        func history(for value: CodexAutoValue) -> SharedReading? {
            if let progress = value.progress {
                return shared?[Scope(account: value.account, executor: value.executor, group: progress.group)]
            }
            return shared?.first { scope, history in
                scope.account == value.account && scope.executor == value.executor && history.matches(value)
            }?.value
        }

        mutating func accept(_ value: CodexAutoValue, canConfirm: Bool) -> Bool {
            guard let progress = value.progress else { return acceptLegacy(value, canConfirm: canConfirm) }
            let at = Date.now
            let scope = Scope(account: value.account, executor: value.executor, group: progress.group)
            let update = SharedReading(value, progress: progress, at: at)
            var history = shared?[scope] ?? update
            var current = false
            if progress.generation > history.generation {
                history = update
                history.closing = true
            }
            if progress.generation == history.generation {
                let enabledAccepted = history.enabled.accept(update.enabled)
                let leadAccepted = history.lead.accept(update.lead)
                current = enabledAccepted && leadAccepted
                if !value.enabled && ((enabledAccepted && !history.enabled.confirmed) ||
                                     (history.enabled.awaitingMerge && !value.enabledConfirmed)) {
                    history.closing = true
                }
                if let off = turnOff[value.account], off.executor == value.executor,
                   !value.enabled, off.version == value.enabledVersion, history.enabled.clock.count == progress.enabled.count,
                   enabledAccepted || history.enabled.clock != progress.enabled {
                    // An exact legacy close can acquire its clock even if the merged view arrived first.
                    history.closing = true
                    turnOff[value.account] = nil
                }
                if current && canConfirm && value.enabledConfirmed { history.closing = false }
            }
            if shared == nil { shared = [:] }
            shared?[scope] = history
            readings[value.source] = Reading(value, at: at, previous: readings[value.source], current: current)
            return current
        }

        private mutating func acceptLegacy(_ value: CodexAutoValue, canConfirm: Bool) -> Bool {
            let known = shared?.filter { $0.key.account == value.account && $0.key.executor == value.executor } ?? [:]
            if !known.isEmpty {
                let prior = readings[value.source]
                guard let (scope, saved) = known.first(where: { $0.value.matches(value) }) else {
                    if prior?.value.key != value.key || prior?.value.executor != value.executor {
                        readings[value.source] = Reading(value, at: .now, previous: nil, current: false)
                    }
                    return false
                }
                var exact = saved
                exact.enabled.confirmed = saved.enabled.confirmed || value.enabledConfirmed
                exact.lead.confirmed = saved.lead.confirmed || value.leadConfirmed
                if canConfirm && !value.enabled && value.enabledConfirmed { exact.closing = false }
                shared?[scope] = exact
                readings[value.source] = Reading(value, at: .now, previous: prior)
                return true
            }
            var fresh = value
            var current = true
            for item in readings.values where item.value.account == value.account && item.value.executor == value.executor {
                let old = item.value
                if old.enabled && !value.enabled && (old.source == value.source || turnOff[value.account]?.version == value.enabledVersion) {
                    replacedEnables[value.account, default: []].insert(old.enabledVersion)
                }
                let sameEnabled = old.enabledVersion == value.enabledVersion && old.enabled == value.enabled
                let sameLead = old.leadVersion == value.leadVersion && old.leadMinutes == value.leadMinutes
                if sameEnabled && old.enabledConfirmed { fresh.enabledConfirmed = true }
                if sameLead && old.leadConfirmed { fresh.leadConfirmed = true }
                if old.source != value.source && (!sameEnabled || !sameLead) { current = false }
            }
            if !fresh.enabled {
                if let off = turnOff[fresh.account] {
                    if current, canConfirm, value.enabledConfirmed, off.executor == fresh.executor, off.version == fresh.enabledVersion {
                        turnOff[fresh.account] = nil
                    }
                } else if !fresh.enabledConfirmed {
                    turnOff[fresh.account] = TurnOff(executor: fresh.executor, name: fresh.executorName, version: fresh.enabledVersion)
                }
            }
            readings[value.source] = Reading(fresh, at: .now, previous: readings[value.source], current: current)
            return current
        }
    }

    struct State {
        var value: CodexAutoValue?
        var readAt: Date?
        var card: CardEvidence?
        var issue: CodexAutoReply.Status?
        var saving: Edit?
        var checking: Edit?
        var closingOn: String?
        var verifying = false
        var editable = false
    }

    private static let store = SnapshotStore(file: URL.applicationSupportDirectory.appending(path: "codex-auto.json"))
    private var journal: Journal?
    private var sourceID: String?
    private var issue: CodexAutoReply.Status?
    private var writing: String?
    private var validated = false
    @ObservationIgnored private var revision = 0
    var entry: Entry?
    var restoredFocus: Entry?
    private(set) var failure: UUID?
    private(set) var networkAvailable = true
    private(set) var networkRevision = 0

    init() { load() }

    private func load() {
        do {
            journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: Self.store.file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            journal = Journal()
        } catch {
            journal = nil
        }
    }

    private func persist(_ next: Journal) throws {
        try Self.store.write(JSONEncoder().encode(next))
        journal = next
    }

    func invalidate(network: Bool? = nil) {
        if let network {
            networkAvailable = network
            networkRevision += 1
        }
        revision += 1
        writing = nil
        validated = false
        issue = networkAvailable ? nil : .offline
        failure = nil
    }

    func remove(source: String) {
        guard var next = journal else { return }
        next.readings[source] = nil
        journal = next
        try? persist(next)
    }

    func state(for entry: Entry, source: PairedSource?) -> State {
        guard let source else { return State(issue: .offline) }
        var state = State(issue: source.id == sourceID ? issue : nil)
        if !networkAvailable { state.issue = .offline }
        guard let journal, let reading = journal.readings[source.id] else { return state }
        var value = reading.value
        if case .quota(let key) = entry, key != value.key { return State(issue: .needsLogin) }
        state.readAt = reading.readAt
        state.card = reading.card
        if let history = journal.history(for: value) {
            // The two best observations may come from different sources. Only a complete
            // current reply owns a usable write version.
            value.enabled = history.enabled.value
            value.leadMinutes = history.lead.value
            value.enabledConfirmed = history.enabled.confirmed
            value.leadConfirmed = history.lead.confirmed
            state.readAt = min(history.enabled.readAt, history.lead.readAt)
            if history.closing { state.closingOn = value.executorName }
        } else if value.progress == nil, journal.shared?.contains(where: {
            $0.key.account == value.account && $0.key.executor == value.executor && $0.value.closing
        }) == true {
            state.closingOn = value.executorName
        } else if value.enabled, journal.turnOff[value.account] == nil,
                  journal.replacedEnables[value.account]?.contains(value.enabledVersion) == true {
            return State(issue: .unavailable)
        }
        state.value = value
        if let off = journal.turnOff[value.account], off.executor == value.executor { state.closingOn = off.name }
        state.verifying = source.id != sourceID || !validated
        if let pending = journal.pending.first(where: { $0.key.account == value.account })?.value {
            if writing == pending.id { state.saving = pending.edit } else { state.checking = pending.edit }
        }
        state.editable = !state.verifying && networkAvailable && state.issue == nil &&
            state.checking == nil && writing == nil
        return state
    }

    func open(_ target: Entry) {
        restoredFocus = nil
        entry = target
    }

    func sync(in model: MobileModel) async {
        guard let source = model.autoSource else { invalidate(); sourceID = nil; return }
        if sourceID != source.id {
            invalidate()
            sourceID = source.id
        }
        guard networkAvailable, writing == nil else { return }
        if journal == nil { load() }
        guard let journal else { issue = .unavailable; return }
        let saved = journal.readings[source.id]?.value
        let pending = saved.flatMap { journal.pending[$0.key] }
        let request = pending.map { CodexAutoRequest(action: .status, account: saved?.account, changeId: $0.id) }
            ?? CodexAutoRequest(action: .read)
        await perform(request, source: source, in: model)
        // After reauthorization the latest binding must be proven before looking up its old change.
        if request.action == .read, !Task.isCancelled, validated, writing == nil,
           source.id == model.autoSource?.id, let key = self.journal?.readings[source.id]?.value.key,
           let change = self.journal?.pending[key] {
            await perform(.init(action: .status, account: key.account, changeId: change.id), source: source, in: model)
        }
    }

    func set(_ edit: Edit, from value: CodexAutoValue, in model: MobileModel) {
        guard let source = model.autoSource, let entry, var next = journal else { return }
        let state = state(for: entry, source: source)
        guard state.editable, state.value?.key == value.key, state.value?.version == value.version,
              state.value?.enabled == value.enabled, state.value?.leadMinutes == value.leadMinutes else { return }
        let change = Change(id: UUID().uuidString.lowercased(), edit: edit)
        var request = CodexAutoRequest(action: .set, account: value.account, version: value.version, changeId: change.id)
        switch edit {
        case .enabled(let enabled):
            guard enabled != value.enabled, state.closingOn == nil else { return }
            request.enabled = enabled
        case .lead(let minutes):
            guard minutes != value.leadMinutes else { return }
            request.leadMinutes = minutes
        }
        next.pending[value.key] = change
        do {
            try persist(next)
        } catch {
            failure = UUID()
            return
        }
        revision += 1
        writing = change.id
        Task {
            guard !Task.isCancelled, writing == change.id, model.autoSource?.id == source.id else {
                withdrawUnsent(change.id, for: value.key)
                return
            }
            await perform(request, source: source, in: model)
        }
    }

    private func withdrawUnsent(_ id: String, for key: CodexResetKey) {
        guard var next = journal, next.pending[key]?.id == id else { return }
        if writing == id { writing = nil }
        next.pending[key] = nil
        do {
            try persist(next)
        } catch {
            // Keep the original ID for status recovery if removal could not be recorded.
            validated = false
            issue = .unavailable
        }
        failure = UUID()
    }

    private func perform(_ request: CodexAutoRequest, source: PairedSource, in model: MobileModel) async {
        revision += 1
        let ticket = revision
        let plan = model.paths.readPlan(for: source).plan
        let reply = try? await model.client.codexAuto(request, source: source.id, paths: plan)
        let key = request.account.map { CodexResetKey(source: source.id, account: $0) }
        if request.action == .set, reply?.onlyOffline == true, let key, let id = request.changeId {
            // A failed route probe belongs to this set, even after switching sources.
            withdrawUnsent(id, for: key)
            if ticket == revision, model.autoSource?.id == source.id {
                validated = false
                issue = .offline
            }
            return
        }
        guard !Task.isCancelled, ticket == revision, model.autoSource?.id == source.id, var next = journal else { return }
        writing = nil
        let change = key.flatMap { next.pending[$0] }
        let matches = reply?.source == source.id && reply?.changeId == request.changeId &&
            (key == nil || (reply?.account == key?.account && change?.id == request.changeId))
        let rejected = reply?.status == .rejected || reply?.status == .conflict
        let accepted = request.action == .read ? reply?.status == .ready : reply?.status == .saved
        if let reply, matches, accepted || (change != nil && rejected), let value = reply.value {
            if let key { next.pending[key] = nil }
            let switchReceipt: Bool
            if case .enabled = change?.edit { switchReceipt = accepted } else { switchReceipt = false }
            validated = next.accept(value, canConfirm: request.action == .read || switchReceipt)
            issue = nil
            if rejected { failure = UUID() }
        } else if let key, let change, rejected, reply?.source == source.id,
                  reply?.changeId == change.id, change.id == request.changeId,
                  reply?.account == nil || reply?.account == key.account {
            next.pending[key] = nil
            failure = UUID()
        } else {
            validated = false
            switch reply?.status {
            case .unauthorized, .sourceChanged, .needsLogin, .unsupportedSource:
                issue = reply?.status
                next.readings[source.id] = nil
            case .offline:
                issue = .offline
            default:
                issue = .unavailable
            }
        }
        do {
            try persist(next)
        } catch {
            // Preserve the old change ID until the receipt is durable.
            if next.readings[source.id] == nil { journal?.readings[source.id] = nil }
            validated = false
            issue = .unavailable
        }
    }

    func clearFailure(_ id: UUID) {
        if failure == id { failure = nil }
    }
}
