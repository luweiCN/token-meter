import Foundation

struct WidgetConnection: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let address: String?
    let relay: String?
    var plan: PathPlan

    init(source: PairedSource, plan: PathPlan) {
        id = source.id
        name = source.name
        address = source.address
        relay = source.relay
        self.plan = plan
    }
}

struct WidgetConnections: Sendable {
    let directory: URL

    static var shared: Self? {
        SnapshotStore.shared.map { Self(directory: $0.file.deletingLastPathComponent().appending(path: "widget-sources")) }
    }

    func read(_ id: String) -> WidgetConnection? {
        guard let file = file(id), let data = try? Data(contentsOf: file),
              let connection = try? JSONDecoder().decode(WidgetConnection.self, from: data),
              connection.id == id else { return nil }
        return connection
    }

    func save(_ connection: WidgetConnection) throws {
        guard let file = file(connection.id), read(connection.id) != connection else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(connection).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func remove(_ id: String) throws {
        guard let file = file(id) else { return }
        do {
            try FileManager.default.removeItem(at: file)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    private func file(_ id: String) -> URL? {
        guard id.utf8.count == 64, id.utf8.allSatisfy("0123456789abcdef".utf8.contains) else { return nil }
        return directory.appending(path: id + ".json")
    }
}
