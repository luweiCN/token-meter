import Foundation

extension DeviceClient {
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
