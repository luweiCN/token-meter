import Darwin
import Foundation
import Network
import XCTest
@testable import TokenMeterApp
@testable import TokenMeterCore

@MainActor
final class TokenMeterIPCServerTests: XCTestCase {
    func testSessionEventsPersistIdleAndStop() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }
        let port = try XCTUnwrap(server.boundPort)
        let database = try SQLiteDatabase(path: fixture.databaseURL.path)

        for (event, state) in [("blocked", "running"), ("idle", "idle"), ("stop", "ended")] {
            let response = try await sendJSONLine(
                #"{"id":"session","method":"agent.sessionEvent","params":{"agent":"codex","sessionId":"s1","event":"\#(event)","ownerPid":"\#(getpid())"}}"#,
                to: port
            )
            XCTAssertTrue(response.ok)
            let row = try XCTUnwrap(database.query("SELECT state, blocked, owner_pid FROM live_sessions WHERE session_id = 's1'").first)
            XCTAssertEqual(row.string("state"), state)
            XCTAssertEqual(row.int("blocked"), event == "blocked" ? 1 : 0)
            XCTAssertEqual(row.int("owner_pid"), Int64(getpid()))
        }
    }

    func testPingRespondsWithOkStatusOverOneJsonLine() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let response = try await sendJSONLine(
            #"{"id":"ping-1","method":"ping"}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertEqual(response.id, "ping-1")
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.result?["status"], "ok")
        XCTAssertNil(response.error)
    }

    func testServerRejectsNonLoopbackConnections() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let port = try XCTUnwrap(server.boundPort)
        let addresses = try activeNonLoopbackAddresses()
        guard !addresses.isEmpty else {
            throw XCTSkip("No active non-loopback IPv4 or IPv6 address is available on this machine")
        }

        let address = addresses[0]
        do {
            let response = try await sendJSONLine(
                #"{"id":"non-loopback-ping","method":"ping"}"#,
                to: port,
                host: address
            )
            if response.ok, response.result?["status"] == "ok" {
                XCTFail("non-loopback ping unexpectedly succeeded via \(address):\(port); IPC server must only accept loopback control-plane connections")
            }
        } catch {
            return
        }
    }

    func testUnknownMethodReturnsStructuredErrorAndServerContinues() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let unknown = try await sendJSONLine(
            #"{"id":"bad-1","method":"doesNotExist"}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertEqual(unknown.id, "bad-1")
        XCTAssertFalse(unknown.ok)
        XCTAssertNil(unknown.result)
        XCTAssertEqual(unknown.error, "unknown method")

        let ping = try await sendJSONLine(
            #"{"id":"ping-after-error","method":"ping"}"#,
            to: try XCTUnwrap(server.boundPort)
        )
        XCTAssertTrue(ping.ok, "unknown-method requests must not crash or poison the listener")
        XCTAssertEqual(ping.result?["status"], "ok")
    }

    func testSettingsChangedReloadsProviderStoreSettingsFromSQLite() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let current = try XCTUnwrap(fixture.store.settingsSnapshot)
        XCTAssertNotEqual(current.autoRefreshSeconds, 60)
        let settingsStore = SettingsStore(database: try SQLiteDatabase(path: fixture.databaseURL.path))
        let controller = StatusBarController(store: fixture.store)
        _ = try settingsStore.apply(
            SettingsPatch(autoRefreshSeconds: 60, appLanguage: .zhCN),
            expectedVersion: current.version,
            updatedBy: .electron
        )

        let response = try await sendJSONLine(
            #"{"id":"settings-1","method":"settingsChanged","params":{"version":"2"}}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertEqual(response.id, "settings-1")
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.result?["status"], "settingsApplied")
        XCTAssertNil(response.error)
        XCTAssertEqual(fixture.store.settingsSnapshot?.appLanguage, .zhCN)
        XCTAssertEqual(
            fixture.store.settingsSnapshot?.autoRefreshSeconds,
            60,
            "settingsChanged must reload the same ProviderStore instance from the shared SQLite database"
        )
        XCTAssertEqual(fixture.store.menuBarStrings(.cost), "花费")
        XCTAssertEqual(controller.makeContextMenuForTesting().items.first?.title, "打开应用")

        let update = try settingsStore.apply(
            SettingsPatch(appLanguage: .en), expectedVersion: current.version + 1, updatedBy: .electron
        )
        let english = try await sendJSONLine(
            #"{"id":"settings-2","method":"settingsChanged","params":{"version":"\#(update.requestedVersion)"}}"#,
            to: try XCTUnwrap(server.boundPort)
        )
        XCTAssertTrue(english.ok)
        XCTAssertEqual(fixture.store.menuBarStrings(.cost), "Cost")
        XCTAssertEqual(controller.makeContextMenuForTesting().items.first?.title, "Open App")
    }

    func testSettingsChangedRejectsRequestedVersionNewerThanReloadedSQLiteSnapshot() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let current = try XCTUnwrap(fixture.store.settingsSnapshot)
        let requestedVersion = current.version + 1

        let response = try await sendJSONLine(
            #"{"id":"settings-stale","method":"settingsChanged","params":{"version":"\#(requestedVersion)"}}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertLessThan(
            fixture.store.settingsSnapshot?.version ?? 0,
            requestedVersion,
            "test setup must leave SQLite behind the Electron-requested settings version"
        )
        XCTAssertEqual(response.id, "settings-stale")
        XCTAssertFalse(response.ok, "settingsChanged must not acknowledge a requested version that SQLite has not caught up to")
    }

    func testSettingsChangedRejectsMissingOrInvalidRequestedVersion() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let invalidVersionResponse = try await sendJSONLine(
            #"{"id":"settings-invalid","method":"settingsChanged","params":{"version":"not-a-number"}}"#,
            to: try XCTUnwrap(server.boundPort)
        )
        XCTAssertEqual(invalidVersionResponse.id, "settings-invalid")
        XCTAssertFalse(invalidVersionResponse.ok, "settingsChanged must not acknowledge an unparsable requested version")
        XCTAssertEqual(invalidVersionResponse.error, "invalid settings version")

        let missingVersionResponse = try await sendJSONLine(
            #"{"id":"settings-missing","method":"settingsChanged"}"#,
            to: try XCTUnwrap(server.boundPort)
        )
        XCTAssertEqual(missingVersionResponse.id, "settings-missing")
        XCTAssertFalse(missingVersionResponse.ok, "settingsChanged must not acknowledge a missing requested version")
        XCTAssertEqual(missingVersionResponse.error, "invalid settings version")

        let zeroVersionResponse = try await sendJSONLine(
            #"{"id":"settings-zero","method":"settingsChanged","params":{"version":"0"}}"#,
            to: try XCTUnwrap(server.boundPort)
        )
        XCTAssertEqual(zeroVersionResponse.id, "settings-zero")
        XCTAssertFalse(zeroVersionResponse.ok, "settingsChanged must not acknowledge a nonpositive requested version")
        XCTAssertEqual(zeroVersionResponse.error, "invalid settings version")

        let negativeVersionResponse = try await sendJSONLine(
            #"{"id":"settings-negative","method":"settingsChanged","params":{"version":"-1"}}"#,
            to: try XCTUnwrap(server.boundPort)
        )
        XCTAssertEqual(negativeVersionResponse.id, "settings-negative")
        XCTAssertFalse(negativeVersionResponse.ok, "settingsChanged must not acknowledge a negative requested version")
        XCTAssertEqual(negativeVersionResponse.error, "invalid settings version")
    }

    func testScanNowReturnsFailureWhenLocalIndexIsUnavailable() async throws {
        let store = ProviderStore(
            config: TokenMeterConfig(menuBar: MenuBarConfig(primaryProviderId: nil), providers: []),
            notificationCenter: nil,
            databaseURL: nil
        )
        let server = try await startServer(store: store)
        defer { server.stop() }

        let response = try await sendJSONLine(
            #"{"id":"scan-unavailable","method":"scanNow"}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertEqual(response.id, "scan-unavailable")
        XCTAssertFalse(response.ok, "scanNow must surface local-index unavailability instead of reporting success")
    }

    func testScanNowReturnsFailureWhenEveryEnabledRootFails() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }

        let failingRoot = fixture.homeDirectory.appendingPathComponent("broken-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: failingRoot, withIntermediateDirectories: true)
        try Data(#"{"message":{"role":"assistant","usage":{"input_tokens":1}}}"#.utf8)
            .write(to: failingRoot.appendingPathComponent("missing-session.jsonl"))

        let database = try SQLiteDatabase(path: fixture.databaseURL.path)
        try insertScanRoot(database, id: 1, kind: .claudeJSONL, rootPath: failingRoot.path, displayName: "Broken Claude")

        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let response = try await sendJSONLine(
            #"{"id":"scan-all-fail","method":"scanNow"}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertEqual(response.id, "scan-all-fail")
        XCTAssertFalse(response.ok, "scanNow must fail when every enabled scan root fails to parse")
    }

    func testScanRequestFullStreamsProgressLinesThenFinished() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }

        // 造一个装了两个小 session 文件的 scan root，让 fullRescan 真的有字节可推进。
        let rootDirectory = fixture.homeDirectory.appendingPathComponent("claude-root", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        func claudeSession(_ key: String, input: Int, output: Int) -> Data {
            Data((#"{"sessionId":"\#(key)","cwd":"/repo","timestamp":"2026-07-03T02:00:00Z","type":"assistant","message":{"role":"assistant","model":"claude-sonnet","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"# + "\n").utf8)
        }
        try claudeSession("stream-a", input: 10, output: 20).write(to: rootDirectory.appendingPathComponent("a.jsonl"))
        try claudeSession("stream-b", input: 30, output: 40).write(to: rootDirectory.appendingPathComponent("b.jsonl"))

        let database = try SQLiteDatabase(path: fixture.databaseURL.path)
        try insertScanRoot(database, id: 1, kind: .claudeJSONL, rootPath: rootDirectory.path, displayName: "Claude")

        let server = try await startServer(store: fixture.store)
        defer { server.stop() }

        let lines = try await sendJSONLinesUntilClose(
            #"{"id":"rescan-1","method":"scan.requestFull"}"#,
            to: try XCTUnwrap(server.boundPort)
        )

        XCTAssertGreaterThanOrEqual(lines.count, 2, "全量重扫必须至少发一条 progress 加一条 finished")

        let decoded = try lines.map { try JSONDecoder().decode(ScanStreamLineProbe.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded.last?.kind, "scan.finished")
        XCTAssertEqual(decoded.last?.status, "ok")

        let progressLines = decoded.dropLast()
        XCTAssertFalse(progressLines.isEmpty, "scan.finished 之前必须至少有一条 scan.progress")
        for progress in progressLines {
            XCTAssertEqual(progress.kind, "scan.progress")
        }
        let bytesDone = progressLines.map { $0.bytesDone ?? -1 }
        XCTAssertEqual(bytesDone, bytesDone.sorted(), "progress 的 bytesDone 必须单调不减")

        // 数据真的落库了：两条 session 各一条事件。
        XCTAssertEqual(
            try database.query("SELECT count(*) AS value FROM usage_events")[0].int("value"),
            2,
            "全量重扫必须把事件真正写进库，而不只是发进度"
        )
    }

    private func sendJSONLinesUntilClose(_ line: String, to port: UInt16) async throws -> [String] {
        let data = try await TCPStreamClient(port: port).send(line + "\n")
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    private func startServer(store: ProviderStore) async throws -> TokenMeterIPCServer {
        let server = TokenMeterIPCServer(store: store)
        try server.start(port: 0)
        let deadline = Date().addingTimeInterval(2)
        while server.boundPort == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        _ = try XCTUnwrap(server.boundPort, "server should expose the dynamic TCP port it bound")
        return server
    }

    private func makeFixture() throws -> IPCServerFixture {
        let homeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: homeDirectory, withIntermediateDirectories: true)
        let databaseURL = homeDirectory
            .appendingPathComponent("database", isDirectory: true)
            .appendingPathComponent("tokenmeter.sqlite")
        let store = ProviderStore(
            config: TokenMeterConfig(menuBar: MenuBarConfig(primaryProviderId: nil), providers: []),
            notificationCenter: nil,
            databaseURL: databaseURL
        )
        return IPCServerFixture(homeDirectory: homeDirectory, databaseURL: databaseURL, store: store)
    }

    private func sendJSONLine(_ line: String, to port: UInt16, host: TCPHost = .loopback) async throws -> IPCResponse {
        let data = try await TCPLineClient(host: host, port: port).send(line + "\n")
        XCTAssertEqual(data.last, UInt8(ascii: "\n"), "IPC responses must be newline-terminated JSON lines")
        return try JSONDecoder().decode(IPCResponse.self, from: data.dropLast())
    }

    private func activeNonLoopbackAddresses() throws -> [TCPHost] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { freeifaddrs(interfaces) }

        var addresses: [TCPHost] = []
        var seen = Set<TCPHost>()
        var cursor = interfaces
        while let interface = cursor {
            defer { cursor = interface.pointee.ifa_next }

            let flags = Int32(interface.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let socketAddress = interface.pointee.ifa_addr
            else { continue }

            let host: TCPHost?
            switch Int32(socketAddress.pointee.sa_family) {
            case AF_INET:
                var address = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                    pointer.pointee.sin_addr
                }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                    continue
                }
                host = .ipv4(String(cString: buffer))
            case AF_INET6:
                let socket = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                    pointer.pointee
                }
                var address = socket.sin6_addr
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                    continue
                }
                host = .ipv6(String(cString: buffer), scopeID: socket.sin6_scope_id)
            default:
                host = nil
            }

            if let host, seen.insert(host).inserted {
                addresses.append(host)
            }
        }
        return addresses
    }
}

private func insertScanRoot(
    _ database: SQLiteDatabase,
    id: Int64,
    kind: SourceKind,
    rootPath: String,
    displayName: String
) throws {
    try database.execute(
        """
        INSERT INTO scan_roots(id, kind, root_path, display_name, stable_source_key)
        VALUES (?, ?, ?, ?, ?)
        """,
        [
            .int(id),
            .text(kind.rawValue),
            .text(rootPath),
            .text(displayName),
            .text("\(kind.rawValue):\(rootPath)")
        ]
    )
}

@MainActor
private struct IPCServerFixture {
    let homeDirectory: URL
    let databaseURL: URL
    let store: ProviderStore

    func cleanup() {
        try? FileManager.default.removeItem(at: homeDirectory)
    }
}

private struct ScanStreamLineProbe: Decodable {
    let kind: String
    let status: String?
    let bytesDone: Int64?
}

/// 读到连接关闭为止的流式客户端：全量重扫会发多行（progress…finished）再关连接。
private struct TCPStreamClient {
    let port: UInt16

    func send(_ text: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    continuation.resume(returning: try sendSynchronously(text))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func sendSynchronously(_ text: String) throws -> Data {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TCPLineClientError.socketFailed(errno) }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = withUnsafePointer(to: &timeout) { pointer in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, pointer, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &timeout) { pointer in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, pointer, socklen_t(MemoryLayout<timeval>.size))
        }

        try TCPHost.loopback.connect(fd: fd, port: port)

        let request = Array(text.utf8)
        try request.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let result = Darwin.send(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent, 0)
                guard result > 0 else { throw TCPLineClientError.sendFailed(errno) }
                sent += result
            }
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let received = Darwin.recv(fd, &chunk, chunk.count, 0)
            if received == 0 { break } // EOF: server 发完 finished 后关连接
            guard received > 0 else { throw TCPLineClientError.closedBeforeNewline }
            response.append(contentsOf: chunk[0..<received])
            guard response.count <= 1024 * 1024 else { throw TCPLineClientError.responseTooLarge }
        }
        return response
    }
}

private struct TCPLineClient {
    let host: TCPHost
    let port: UInt16

    func send(_ text: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    continuation.resume(returning: try sendSynchronously(text))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func sendSynchronously(_ text: String) throws -> Data {
        let fd = socket(host.addressFamily, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TCPLineClientError.socketFailed(errno) }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = withUnsafePointer(to: &timeout) { pointer in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, pointer, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &timeout) { pointer in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, pointer, socklen_t(MemoryLayout<timeval>.size))
        }

        try host.connect(fd: fd, port: port)

        let request = Array(text.utf8)
        try request.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let result = Darwin.send(fd, buffer.baseAddress!.advanced(by: sent), buffer.count - sent, 0)
                guard result > 0 else { throw TCPLineClientError.sendFailed(errno) }
                sent += result
            }
        }

        var response = Data()
        var byte = UInt8(0)
        while true {
            let received = Darwin.recv(fd, &byte, 1, 0)
            guard received > 0 else { throw TCPLineClientError.closedBeforeNewline }
            response.append(byte)
            if byte == UInt8(ascii: "\n") {
                return response
            }
            guard response.count <= 64 * 1024 else { throw TCPLineClientError.responseTooLarge }
        }
    }
}

private enum TCPHost: Hashable, CustomStringConvertible {
    case ipv4(String)
    case ipv6(String, scopeID: UInt32)

    static let loopback = TCPHost.ipv4("127.0.0.1")

    var addressFamily: Int32 {
        switch self {
        case .ipv4:
            return AF_INET
        case .ipv6:
            return AF_INET6
        }
    }

    var description: String {
        switch self {
        case .ipv4(let host):
            return host
        case .ipv6(let host, let scopeID) where scopeID != 0:
            return "[\(host)%\(scopeID)]"
        case .ipv6(let host, _):
            return "[\(host)]"
        }
    }

    func connect(fd: Int32, port: UInt16) throws {
        switch self {
        case .ipv4(let host):
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
                throw TCPLineClientError.invalidAddress(host)
            }

            try withUnsafePointer(to: &address) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    try connectWithTimeout(
                        fd: fd,
                        address: sockaddrPointer,
                        length: socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        case .ipv6(let host, let scopeID):
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_scope_id = scopeID
            guard inet_pton(AF_INET6, host, &address.sin6_addr) == 1 else {
                throw TCPLineClientError.invalidAddress(host)
            }

            try withUnsafePointer(to: &address) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    try connectWithTimeout(
                        fd: fd,
                        address: sockaddrPointer,
                        length: socklen_t(MemoryLayout<sockaddr_in6>.size)
                    )
                }
            }
        }
    }
}

private func connectWithTimeout(fd: Int32, address: UnsafePointer<sockaddr>, length: socklen_t) throws {
    let originalFlags = fcntl(fd, F_GETFL, 0)
    guard originalFlags >= 0 else { throw TCPLineClientError.connectFailed(errno) }
    guard fcntl(fd, F_SETFL, originalFlags | O_NONBLOCK) >= 0 else {
        throw TCPLineClientError.connectFailed(errno)
    }
    defer { _ = fcntl(fd, F_SETFL, originalFlags) }

    let result = Darwin.connect(fd, address, length)
    if result == 0 { return }

    let connectError = errno
    guard connectError == EINPROGRESS else {
        throw TCPLineClientError.connectFailed(connectError)
    }

    var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
    let pollResult = poll(&descriptor, 1, 1_000)
    guard pollResult != 0 else { throw TCPLineClientError.connectTimedOut }
    guard pollResult > 0 else { throw TCPLineClientError.connectFailed(errno) }

    var socketError: Int32 = 0
    var optionLength = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &optionLength) == 0 else {
        throw TCPLineClientError.connectFailed(errno)
    }
    guard socketError == 0 else { throw TCPLineClientError.connectFailed(socketError) }
}

private enum TCPLineClientError: Error, CustomStringConvertible {
    case socketFailed(Int32)
    case invalidAddress(String)
    case connectFailed(Int32)
    case connectTimedOut
    case sendFailed(Int32)
    case closedBeforeNewline
    case responseTooLarge

    var description: String {
        switch self {
        case .socketFailed(let code):
            return "socket failed: \(String(cString: strerror(code)))"
        case .invalidAddress(let address):
            return "invalid numeric address: \(address)"
        case .connectFailed(let code):
            return "connect failed: \(String(cString: strerror(code)))"
        case .connectTimedOut:
            return "connect timed out"
        case .sendFailed(let code):
            return "send failed: \(String(cString: strerror(code)))"
        case .closedBeforeNewline:
            return "connection closed before newline-terminated JSON response"
        case .responseTooLarge:
            return "response exceeded 64 KiB without a newline"
        }
    }
}
