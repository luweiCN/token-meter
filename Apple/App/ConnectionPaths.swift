import Foundation
import Network
import Observation

struct PathState {
    var checks: [String: PathCheck] = [:]
    var active: String?
    var checkedAt: Date?
    var selectedAt: Date?
}

@MainActor
@Observable
final class MobilePaths {
    private let key = "mobile-device-paths"
    private var plans: [String: PathPlan]
    private var states: [String: PathState] = [:]
    @ObservationIgnored private var revisions: [String: Int] = [:]
    @ObservationIgnored private var latestRead: [String: Date] = [:]

    init() {
        plans = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: PathPlan].self, from: $0) } ?? [:]
    }

    func plan(for source: PairedSource) -> PathPlan {
        if let saved = plans[source.id] { return saved }
        var paths: [DevicePath] = []
        if let address = source.address, !address.isEmpty {
            paths.append(DevicePath(id: "paired", kind: .paired, address: address))
        }
        if let relay = source.relay, !relay.isEmpty {
            paths.append(DevicePath(id: "relay", kind: .relay, address: relay))
        }
        return PathPlan(paths: paths)
    }

    func state(for source: String) -> PathState { states[source] ?? PathState() }

    func readPlan(for source: PairedSource) -> (plan: PathPlan, revision: Int, startedAt: Date) {
        var plan = plan(for: source)
        let status = state(for: source.id)
        if plan.mode == .auto, let date = status.selectedAt, Date.now.timeIntervalSince(date) < 5 * 60 {
            plan.preferred = status.active
        }
        return (plan, revisions[source.id, default: 0], .now)
    }

    func accept<Value>(_ batch: PathReadBatch<Value>, for source: PairedSource, revision: Int, startedAt: Date) {
        guard revisions[source.id, default: 0] == revision,
              latestRead[source.id].map({ $0 <= startedAt }) ?? true else { return }
        latestRead[source.id] = startedAt
        let previous = state(for: source.id)
        var next = previous
        for item in batch.checks ?? [] { next.checks[item.id] = item }
        next.active = batch.active
        next.checkedAt = .now
        if previous.active != next.active || plan(for: source).mode == .ordered || previous.selectedAt == nil
            || startedAt.timeIntervalSince(previous.selectedAt ?? startedAt) >= 5 * 60 {
            next.selectedAt = .now
        }
        states[source.id] = next
    }

    func test(_ source: PairedSource, client: DeviceClient) async throws {
        let plan = plan(for: source)
        let startedAt = Date.now
        let revision = revisions[source.id, default: 0]
        let checks = try await client.checkPaths(source: source.id, paths: plan.paths)
        try Task.checkCancellation()
        guard revisions[source.id, default: 0] == revision,
              latestRead[source.id].map({ $0 <= startedAt }) ?? true else { return }
        latestRead[source.id] = startedAt
        let results = Dictionary(uniqueKeysWithValues: checks.map { ($0.id, $0) })
        let current = state(for: source.id).active
        let valid = plan.paths.compactMap { results[$0.id] }.filter { $0.status == .available }
        let best = valid.min { ($0.milliseconds ?? Int.max) < ($1.milliseconds ?? Int.max) }
        let chosen: PathCheck?
        if plan.mode == .ordered {
            chosen = valid.first
        } else if let selected = valid.first(where: { $0.id == current }), let best,
                  (selected.milliseconds ?? 0) - (best.milliseconds ?? 0) < 12 {
            chosen = selected
        } else {
            chosen = best
        }
        states[source.id] = PathState(checks: results, active: chosen?.id, checkedAt: .now, selectedAt: .now)
    }

    func save(_ verified: PathCheck, for source: PairedSource) -> Bool {
        var plan = plan(for: source)
        let candidate = verified.path
        guard verified.status == .available, candidate.kind == .direct,
              !hasDuplicate(candidate, in: plan.paths) else { return false }
        if let index = plan.paths.firstIndex(where: { $0.id == candidate.id }) {
            guard plan.paths[index].kind != .relay else { return false }
            plan.paths[index] = candidate
        } else {
            guard plan.paths.count < 8 else { return false }
            plan.paths.append(candidate)
        }
        update(plan, for: source.id)
        var next = state(for: source.id)
        next.checks[candidate.id] = verified
        next.checkedAt = .now
        states[source.id] = next
        return true
    }

    func hasDuplicate(_ candidate: DevicePath, in paths: [DevicePath]) -> Bool {
        paths.contains { $0.id != candidate.id && $0.address.caseInsensitiveCompare(candidate.address) == .orderedSame }
    }

    func setStrategy(_ mode: PathStrategy, for source: PairedSource) {
        var plan = plan(for: source)
        plan.mode = mode
        update(plan, for: source.id)
    }

    func setOrder(_ paths: [DevicePath], for source: PairedSource) {
        var plan = plan(for: source)
        guard Set(plan.paths) == Set(paths), plan.paths.count == paths.count else { return }
        plan.paths = paths
        update(plan, for: source.id)
    }

    func remove(_ path: DevicePath, from source: PairedSource) {
        var plan = plan(for: source)
        guard plan.paths.count > 1, plan.paths.contains(path) else { return }
        plan.paths.removeAll { $0.id == path.id }
        update(plan, for: source.id)
        var next = state(for: source.id)
        next.checks[path.id] = nil
        states[source.id] = next
    }

    func retain(_ allowed: Set<String>) {
        let before = plans.count
        plans = plans.filter { allowed.contains($0.key) }
        if plans.count != before { persist() }
        states = states.filter { allowed.contains($0.key) }
        revisions = revisions.filter { allowed.contains($0.key) }
        latestRead = latestRead.filter { allowed.contains($0.key) }
    }

    func allowReselection(for sources: [PairedSource]) {
        for source in sources {
            revisions[source.id, default: 0] += 1
            states[source.id]?.selectedAt = nil
        }
    }

    nonisolated static func networkChanges() -> AsyncStream<Bool> {
        AsyncStream { updates in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                updates.yield(path.status == .satisfied)
            }
            updates.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.luwei.tokenmeter.network-changes"))
        }
    }

    private func update(_ plan: PathPlan, for id: String) {
        plans[id] = plan
        revisions[id, default: 0] += 1
        if let active = states[id]?.active, !plan.paths.contains(where: { $0.id == active }) {
            states[id]?.active = nil
        }
        states[id]?.selectedAt = nil
        persist()
        if let widgets = WidgetConnections.shared, var connection = widgets.read(id) {
            connection.plan = plan
            try? widgets.save(connection)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(plans) { UserDefaults.standard.set(data, forKey: key) }
    }
}
