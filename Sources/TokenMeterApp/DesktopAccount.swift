import Darwin
import Foundation
import TokenMeterCore

struct DesktopAccountFeed {
    let home: URL
    var executable = TokenMeterPaths.cliExecutableURL
    private var directory: URL { TokenMeterPaths.baseDirectory(homeDirectory: home) }
    private var stateArguments: [String] {
        ["--home", home.path, "--state", directory.appendingPathComponent("node").path]
    }

    var snapshotURL: URL { TokenMeterPaths.accountSnapshotsURL(homeDirectory: home) }
    var resetReceiptsURL: URL { directory.appendingPathComponent("menubar-reset", isDirectory: true) }

    func resetStatusMessage() -> String {
        struct Status: Decodable { let message: String }
        let file = directory.appendingPathComponent("node/codex-reset-status.json")
        return (try? JSONDecoder().decode(Status.self, from: Data(contentsOf: file)))?.message ?? "自动使用暂不可用"
    }

    func queryReset(_ query: CodexResetQuery) async -> CodexResetReply {
        do {
            let input = try Self.resetInput(query)
            return try await exchangeReset(input, submit: false, timeout: query.needsFreshReading ? 45 : 15)
        } catch AccountRefreshProcess.Failure.unsupported {
            return CodexResetReply(status: .unsupportedSource)
        } catch {
            return CodexResetReply(status: .unavailable)
        }
    }

    func submitReset(_ input: Pipe) async -> CodexResetReply {
        do {
            return try await exchangeReset(input, submit: true, timeout: 75)
        } catch {
            return CodexResetReply(status: .uncertain)
        }
    }

    // 请求至多 4 KiB。启动前写完并关闭，旧 CLI 即使立即退出也不会触发 SIGPIPE。
    static func resetInput(_ request: some Encodable) throws -> Pipe {
        let data = try JSONEncoder().encode(request)
        guard data.count <= 4096 else { throw AccountRefreshProcess.Failure.invalidReport }
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: data)
        try pipe.fileHandleForWriting.close()
        return pipe
    }

    private static func drain(_ pipe: Pipe) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try pipe.fileHandleForReading.readToEnd() ?? Data() })
            }
        }
    }

    private func exchangeReset(_ input: Pipe, submit: Bool, timeout: Int) async throws -> CodexResetReply {
        guard let executable else { throw AccountRefreshProcess.Failure.unavailable }
        let arguments = stateArguments + [submit ? "_codex-reset-submit" : "_codex-reset-query"]
        return try await withThrowingTaskGroup(of: CodexResetReply.self) { group in
            group.addTask {
                let task = AccountRefreshProcess()
                let output = Pipe()
                let errors = Pipe()
                // 进程运行期间并行排空管道。响应可能含短期确认材料，不能借用报表临时文件。
                async let stdout = Self.drain(output)
                async let stderr = Self.drain(errors)
                do {
                    defer {
                        try? output.fileHandleForWriting.close()
                        try? errors.fileHandleForWriting.close()
                    }
                    try await withTaskCancellationHandler {
                        try await task.run(executable: executable, arguments: arguments, input: input,
                                           output: output.fileHandleForWriting, errors: errors.fileHandleForWriting)
                    } onCancel: {
                        task.cancel(force: true)
                    }
                } catch AccountRefreshProcess.Failure.refreshFailed {
                    if !submit, try await stderr == Data("token-meter: invalid command; see token-meter --help\n".utf8) {
                        throw AccountRefreshProcess.Failure.unsupported
                    }
                    throw AccountRefreshProcess.Failure.refreshFailed
                }
                let data = try await stdout
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return try decoder.decode(CodexResetReply.self, from: data)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw AccountRefreshProcess.Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let reply = try await group.next() else { throw CancellationError() }
            return reply
        }
    }

    func refresh(_ providerID: String?) async throws {
        guard let executable else { throw AccountRefreshProcess.Failure.unavailable }
        let task = AccountRefreshProcess()
        let arguments = stateArguments + ["quota-refresh"] + [providerID].compactMap { $0 }
        do {
            try await withTaskCancellationHandler {
                try await task.run(executable: executable, arguments: arguments)
            } onCancel: {
                task.cancel()
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    func readQuotaReport(timeout: TimeInterval = 12) async throws -> PopoverQuotaReport {
        guard let executable else { throw AccountRefreshProcess.Failure.unavailable }
        let arguments = stateArguments + ["_quota-report"]
        return try await withThrowingTaskGroup(of: PopoverQuotaReport.self) { group in
            group.addTask {
                // A report can exceed a pipe buffer. Keep stdout private and drain it after exit.
                let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                guard FileManager.default.createFile(
                    atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]
                ) else { throw AccountRefreshProcess.Failure.unavailable }
                defer { try? FileManager.default.removeItem(at: output) }
                let handle = try FileHandle(forWritingTo: output)
                defer { try? handle.close() }
                let task = AccountRefreshProcess()
                try await withTaskCancellationHandler {
                    try await task.run(executable: executable, arguments: arguments, output: handle)
                } onCancel: {
                    task.cancel(force: true)
                }
                let report = try JSONDecoder().decode(PopoverQuotaReport.self, from: Data(contentsOf: output))
                guard report.groups != nil || report.accounts != nil else {
                    throw AccountRefreshProcess.Failure.invalidReport
                }
                return report
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw AccountRefreshProcess.Failure.timedOut
            }
            defer { group.cancelAll() }
            guard let report = try await group.next() else { throw CancellationError() }
            return report
        }
    }
}

private final class AccountRefreshProcess: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unavailable, refreshFailed, timedOut, invalidReport, unsupported
        var errorDescription: String? {
            switch self {
            case .unavailable, .unsupported: return "无法启动 TokenMeter 命令行程序，请检查应用安装。"
            case .refreshFailed: return "TokenMeter 命令行未能完成额度刷新。"
            case .timedOut: return "TokenMeter 额度估算查询超时。"
            case .invalidReport: return "TokenMeter 额度估算数据不可用。"
            }
        }
    }

    private let lock = NSLock()
    private let child = Process()
    private var cancelled = false

    func run(executable: URL, arguments: [String], input: Pipe? = nil, output: FileHandle = .nullDevice,
             errors: FileHandle = .nullDevice) async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                self.lock.lock()
                defer { self.lock.unlock() }
                guard !self.cancelled else { result.resume(throwing: CancellationError()); return }
                let child = self.child
                child.executableURL = executable
                child.arguments = arguments
                child.standardInput = input ?? FileHandle.nullDevice
                child.standardOutput = output
                child.standardError = errors
                child.terminationHandler = { process in
                    if process.terminationReason == .exit, process.terminationStatus == 0 {
                        result.resume()
                    } else {
                        result.resume(throwing: Failure.refreshFailed)
                    }
                }
                do { try child.run() } catch {
                    child.terminationHandler = nil
                    result.resume(throwing: Failure.unavailable)
                }
            }
        }
        try Task.checkCancellation()
    }

    func cancel(force: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        guard child.isRunning else { return }
        if force {
            Darwin.kill(child.processIdentifier, SIGKILL)
        } else {
            child.terminate()
        }
    }
}

/// The CLI atomically replaces the file. Watching its parent also follows replacements.
@MainActor
final class SnapshotWatcher {
    private struct FileRevision: Equatable {
        let inode: NSNumber?
        let modified: Date?
        let size: NSNumber?

        init?(file: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
            inode = attributes[.systemFileNumber] as? NSNumber
            modified = attributes[.modificationDate] as? Date
            size = attributes[.size] as? NSNumber
        }
    }

    private let file: URL
    private let directory: URL
    private let onChange: @MainActor () -> Void
    private var fileRevision: FileRevision?
    private var watchedDirectory: URL?
    private var source: DispatchSourceFileSystemObject?
    private var pending: Task<Void, Never>?

    init(file: URL, onChange: @escaping @MainActor () -> Void) {
        self.file = file
        directory = file.deletingLastPathComponent().standardizedFileURL
        self.onChange = onChange
        fileRevision = FileRevision(file: file)
        watchExistingDirectory()
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }

    private func watchExistingDirectory() {
        // On first run the daemon may still be creating its cache directory.
        var target = directory
        while !FileManager.default.fileExists(atPath: target.path) && target.path != "/" {
            target.deleteLastPathComponent()
        }
        guard watchedDirectory != target else { return }
        source?.cancel()
        source = nil
        watchedDirectory = nil
        let descriptor = open(target.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor != -1 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        watch.setCancelHandler { close(descriptor) }
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.source?.data else { return }
                if !event.isDisjoint(with: [.delete, .rename, .revoke]) {
                    self.watchedDirectory = nil
                }
                self.watchExistingDirectory()
                self.pending?.cancel()
                self.pending = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                    guard let self else { return }
                    let revision = FileRevision(file: self.file)
                    guard self.fileRevision != revision else { return }
                    self.fileRevision = revision
                    self.onChange()
                }
            }
        }
        source = watch
        watchedDirectory = target
        watch.resume()
    }
}
