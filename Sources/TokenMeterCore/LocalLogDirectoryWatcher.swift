import CoreServices
import Darwin
import Foundation

package final class LocalLogDirectoryWatcher {
    private struct PathBinding: Equatable {
        let target: String
        let directory: String
    }

    private final class StreamContext {
        weak var watcher: LocalLogDirectoryWatcher?
        init(_ watcher: LocalLogDirectoryWatcher) { self.watcher = watcher }
    }

    private let queue = DispatchQueue(label: "TokenMeter.LocalLogDirectoryWatcher", qos: .utility)
    private let queueKey = DispatchSpecificKey<Bool>()
    private let debounce: TimeInterval
    private let onChange: @Sendable (Set<Int64>) -> Void
    private var roots: [Int64: Set<String>] = [:]
    private var bindings: [Int64: [PathBinding]] = [:]
    private var stream: FSEventStreamRef?
    private var pending: Set<Int64> = []
    private var delivery: DispatchWorkItem?
    private var needsRebind = false

    package init(debounce: TimeInterval = 1.5, onChange: @escaping @Sendable (Set<Int64>) -> Void) {
        self.debounce = debounce
        self.onChange = onChange
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { onQueue { stopStream() } }

    package func update(roots newRoots: [(rootId: Int64, paths: [String])]) {
        onQueue {
            roots = newRoots.reduce(into: [:]) { $0[$1.rootId, default: []].formUnion($1.paths) }
            pending.formIntersection(roots.keys)
            if roots.isEmpty {
                delivery?.cancel()
                delivery = nil
            }
            bind()
        }
    }

    private func onQueue(_ action: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            action()
        } else {
            queue.sync(execute: action)
        }
    }

    private func bind() {
        let next = roots.mapValues { paths in paths.sorted().compactMap(Self.binding) }
        guard needsRebind || next != bindings || stream == nil else { return }
        needsRebind = false
        bindings = next
        stopStream()
        let directories = Set(bindings.values.joined().map(\.directory)).sorted()
        guard !directories.isEmpty else { return }

        let callbackContext = StreamContext(self)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(callbackContext).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<StreamContext>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                if let info { Unmanaged<StreamContext>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        )
        guard let created = withExtendedLifetime(callbackContext, {
            FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
                guard let info,
                      let watcher = Unmanaged<StreamContext>.fromOpaque(info).takeUnretainedValue().watcher else { return }
                let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
                watcher.receive(count: count, paths: paths, flags: flags)
            }, &context, directories as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags)
        }) else { return }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }
        stream = created
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func receive(count: Int, paths: UnsafePointer<UnsafePointer<CChar>?>, flags: UnsafePointer<FSEventStreamEventFlags>) {
        let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
        let recursive = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
        let historyDone = FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)
        var changed: Set<Int64> = []
        for index in 0..<count {
            let flag = flags[index]
            if (flag & dropped) != 0 {
                changed.formUnion(bindings.keys)
                continue
            }
            guard (flag & historyDone) == 0, let path = paths[index] else { continue }
            let pathString = String(cString: path)
            let directoryEvent = (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) != 0
            let structureChanged = (flag & FSEventStreamEventFlags(
                kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
            )) != 0
            for (id, paths) in bindings where paths.contains(where: { binding in
                if (flag & recursive) != 0 {
                    return Self.contains(pathString, in: binding.target) || Self.contains(binding.target, in: pathString)
                }
                if directoryEvent && pathString == binding.target && binding.target == binding.directory {
                    return structureChanged
                }
                return Self.contains(pathString, in: binding.target)
                    || (directoryEvent && binding.target != binding.directory && Self.contains(binding.target, in: pathString))
            }) {
                changed.insert(id)
            }
            if (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)) != 0 {
                needsRebind = true
            }
        }
        guard !changed.isEmpty else { return }
        pending.formUnion(changed)
        delivery?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let ids = pending
            pending.removeAll()
            delivery = nil
            bind()
            if !ids.isEmpty { onChange(ids) }
        }
        delivery = task
        queue.asyncAfter(deadline: .now() + debounce, execute: task)
    }

    private static func binding(for path: String) -> PathBinding? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var parent = url
        var remaining: [String] = []
        var isDirectory: ObjCBool = false
        while !FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            guard parent.path != "/" else { return nil }
            remaining.append(parent.lastPathComponent)
            parent.deleteLastPathComponent()
        }
        // Foundation 会把 /private/var 标准化回 /var，FSEvents 返回真实路径。
        guard let resolved = realpath(parent.path, nil) else { return nil }
        defer { free(resolved) }
        let directory = String(cString: resolved)
        let target = remaining.isEmpty ? directory : (directory == "/" ? "" : directory) + "/" + remaining.reversed().joined(separator: "/")
        return PathBinding(target: target, directory: directory)
    }

    private static func contains(_ path: String, in directory: String) -> Bool {
        path == directory || path.hasPrefix(directory == "/" ? "/" : directory + "/")
    }
}
