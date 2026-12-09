import XCTest
@testable import TokenMeterCore

final class LocalLogDirectoryWatcherTests: XCTestCase {
    func testDebouncesRealWritesAndTargetsOnlyTheAffectedRoot() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let watched = base.appendingPathComponent("agent")
        let sibling = base.appendingPathComponent("agent-backup")
        for directory in [watched, sibling] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let changed = expectation(description: "one debounced callback")
        changed.assertForOverFulfill = true
        let watcher = LocalLogDirectoryWatcher(debounce: 0.7) { ids in
            XCTAssertEqual(ids, [5])
            changed.fulfill()
        }
        watcher.update(roots: [(5, [watched.path]), (6, [sibling.path])])
        defer { watcher.update(roots: []) }
        for index in 0..<4 {
            try Data("record".utf8).write(to: watched.appendingPathComponent("\(index).jsonl"))
        }
        wait(for: [changed], timeout: 4)
    }

    func testMissingDirectoryBecomesWatchedAfterCreation() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let watched = base.appendingPathComponent("not-yet/nested")

        let created = expectation(description: "directory creation")
        let appended = expectation(description: "write underneath rebound directory")
        let log = watched.appendingPathComponent("session.jsonl")
        let watcher = LocalLogDirectoryWatcher(debounce: 0.15) { ids in
            XCTAssertEqual(ids, [7])
            if FileManager.default.fileExists(atPath: log.path) {
                appended.fulfill()
            } else {
                created.fulfill()
            }
        }
        watcher.update(roots: [(7, [watched.path])])
        defer { watcher.update(roots: []) }
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        wait(for: [created], timeout: 4)
        try Data("record".utf8).write(to: log)
        wait(for: [appended], timeout: 4)
    }
}
