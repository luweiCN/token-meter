import CryptoKit
import Foundation
import Security

struct PairedSource: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let address: String?
    let relay: String?
}

struct PairEvent: Decodable, Sendable {
    let state: String
    let id: String?
    let name: String?
    let verification: String?
    let message: String?
}

struct BridgeReply<Payload: Decodable>: Decodable {
    let event: PairEvent?
    let payload: Payload?
    let error: String?
}

struct BridgeError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) { errorDescription = message }
}

struct DeviceClient: Sendable {
    let directory: String
    private let canCreateKey: Bool

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "paired-sources"), canCreateKey: Bool = true) {
        self.directory = directory.path
        self.canCreateKey = canCreateKey
    }
    private static let work = DispatchQueue(label: "com.luwei.tokenmeter.bridge", qos: .userInitiated, attributes: .concurrent)

    func reports(source: String, device: String, ranges: [UsageRange], plan: PathPlan,
                 quotaEstimates: Bool) async throws -> PathReadBatch<UsageReport> {
        let input = String(decoding: try JSONEncoder().encode(ranges), as: UTF8.self)
        let pathInput = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        return try await result(start: { seed in
            TMStartReports(directory, seed, source, device, input, pathInput, quotaEstimates ? 1 : 0)
        })
    }

    func result<Value: Decodable & Sendable>(
        start: @escaping @Sendable (String) -> UInt64
    ) async throws -> Value {
        let stream = events(start: start, decode: { (reply: BridgeReply<Value>) in reply.payload })
        for try await payload in stream {
            try Task.checkCancellation()
            return payload
        }
        try Task.checkCancellation()
        throw BridgeError(tr("来源设备没有返回结果。"))
    }

    func events<Value: Sendable, Payload: Decodable>(
        start: @escaping @Sendable (String) -> UInt64,
        decode: @escaping @Sendable (BridgeReply<Payload>) -> Value?
    ) -> AsyncThrowingStream<Value, Error> {
        AsyncThrowingStream { continuation in
            let operation = BridgeOperation()
            continuation.onTermination = { _ in operation.close() }
            Self.work.async {
                do {
                    let handle = start(try DeviceKey.seed(createIfMissing: canCreateKey))
                    defer { operation.close() }
                    guard operation.attach(handle) else { return }
                    while let response = TMNext(handle) {
                        let data = try Self.data(from: response)
                        let reply = try JSONDecoder().decode(BridgeReply<Payload>.self, from: data)
                        if let message = reply.error { throw BridgeError(message) }
                        if let value = decode(reply) { continuation.yield(value) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    static func data(from pointer: UnsafeMutablePointer<CChar>?) throws -> Data {
        guard let pointer else { throw BridgeError(tr("无法读取设备连接结果。")) }
        defer { free(pointer) }
        return Data(bytes: pointer, count: strlen(pointer))
    }

    static func perform<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            Self.work.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

private final class BridgeOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: UInt64?
    private var closed = false

    func attach(_ id: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if closed {
            TMClose(id)
            return false
        }
        handle = id
        return true
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        if let handle {
            TMClose(handle)
            self.handle = nil
        }
    }
}

private enum DeviceKey {
    private static let lock = NSLock()

    static func seed(createIfMissing: Bool) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.luwei.tokenmeter.ios",
            kSecAttrAccount as String: "device-key"
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            query.merging([kSecReturnData as String: true]) { _, new in new } as CFDictionary,
            &result
        )
        let data: Data
        switch status {
        case errSecSuccess:
            guard let saved = result as? Data, saved.count == 32 else {
                throw BridgeError(tr("无法读取设备身份。"))
            }
            data = saved
        case errSecItemNotFound where createIfMissing:
            data = Curve25519.Signing.PrivateKey().rawRepresentation
            let insert = query.merging([
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]) { _, new in new }
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else {
                throw BridgeError(tr("设备身份无法保存，请解锁设备后重试。"))
            }
        default:
            throw BridgeError(tr("设备身份无法读取，请解锁设备后重试。"))
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }
}
