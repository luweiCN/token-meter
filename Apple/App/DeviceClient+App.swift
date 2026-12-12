import Foundation

struct CodexResetQuery: Encodable, Sendable {
    enum Action: String, Encodable, Sendable { case read, prepare, status }
    let action: Action
    var account: String?
    var operationId: String?
    var refresh: Bool = false
}

struct CodexResetSubmission: Encodable, Sendable {
    let account: String
    let operationId: String
    let confirmation: String
    let confirmed = true
}

struct CodexResetReply: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
        case ready, empty, missingDetails, missingReading, stale, prepared
        case disabled, paused, needsLogin, accountChanged, sourceChanged, unauthorized
        case unsupportedSource, unsupportedCLI, expired, quotaChanged, noCredit, nothingToReset
        case offline, unavailable, uncertain, succeeded
    }

    struct Snapshot: Decodable, Sendable {
        struct Group: Decodable, Sendable {
            struct Item: Decodable, Sendable { let resetAt: String? }
            let id: String
            let items: [Item]?
        }
        struct Credits: Decodable, Sendable {
            struct Card: Decodable, Sendable { let expiresAt: String? }
            let availableCount: Int
            let credits: [Card]?
        }
        let providerId: String
        let fetchedAt: String
        let groups: [Group]?
        let resetCredits: Credits?
    }

    let status: Status
    let account: String?
    let accountLabel: String?
    let snapshot: Snapshot?
    let operationId: String?
    let confirmation: String?
    let expiresAt: String?
    let validUntil: String?
    let refreshPending: Bool?
}

extension DeviceClient {
    func codexAuto(_ request: CodexAutoRequest, source: String, paths: PathPlan) async throws -> CodexAutoReply {
        let input = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let plan = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        return try await result(start: { seed in TMStartCodexAuto(directory, seed, source, input, plan) })
    }

    func queryCodexReset(_ query: CodexResetQuery, source: String, paths: PathPlan) async throws -> CodexResetReply {
        let input = String(decoding: try JSONEncoder().encode(query), as: UTF8.self)
        let plan = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        return try await result(start: { seed in TMStartCodexResetQuery(directory, seed, source, input, plan) })
    }

    func submitCodexReset(_ submission: CodexResetSubmission, source: String, paths: PathPlan) async throws -> CodexResetReply {
        let input = String(decoding: try JSONEncoder().encode(submission), as: UTF8.self)
        let plan = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        return try await result(start: { seed in TMStartCodexResetSubmit(directory, seed, source, input, plan) })
    }

    func pair(_ input: String, name: String) -> AsyncThrowingStream<PairEvent, Error> {
        #if DEBUG && targetEnvironment(simulator)
        let marker = "tokenmeter-test-relay="
        let process = ProcessInfo.processInfo
        let localRelay = process.environment["TOKENMETER_TEST_RELAY_PORT"].flatMap(UInt16.init)
            .map { "http://127.0.0.1:\($0)" }
        let relay = localRelay ?? process.arguments.first { $0.hasPrefix(marker) }
            .map { String($0.dropFirst(marker.count)) } ?? ""
        #else
        let relay = ""
        #endif
        return events(start: { seed in
            TMStartPair(directory, seed, name, relay, input)
        }, decode: { (reply: BridgeReply<String>) in reply.event })
    }

    func previewQuotaPlan(source: String, request: QuotaPlanRequest, paths: PathPlan) async throws -> PathReadBatch<QuotaPlanResponse> {
        let input = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let pathInput = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        return try await result(start: { seed in TMStartQuotaPlan(directory, seed, source, input, pathInput) })
    }

    func checkPaths(source: String, paths: [DevicePath]) async throws -> [PathCheck] {
        let input = String(decoding: try JSONEncoder().encode(paths), as: UTF8.self)
        return try await result(start: { seed in TMCheckPaths(directory, seed, source, input) })
    }

    func sources() async throws -> [PairedSource] {
        try await Self.perform {
            let data = try Self.data(from: TMListSources(directory))
            if let sources = try? JSONDecoder().decode([PairedSource].self, from: data) {
                return sources
            }
            let reply = try JSONDecoder().decode(BridgeReply<String>.self, from: data)
            throw BridgeError(reply.error ?? tr("无法读取已连接的设备。"))
        }
    }

    func remove(_ source: String) async throws {
        try await Self.perform {
            let reply = try JSONDecoder().decode(BridgeReply<String>.self, from: Self.data(from: TMRemoveSource(directory, source)))
            if let message = reply.error { throw BridgeError(message) }
        }
    }
}
