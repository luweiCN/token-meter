import Foundation

enum DevicePathKind: String, Codable, Sendable {
    case paired, direct, relay

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "paired": self = .paired
        case "relay": self = .relay
        case "lan", "tailip", "taildns", "ddns", "direct": self = .direct
        default: throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown connection path kind")
        }
    }
}

struct DevicePath: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let kind: DevicePathKind
    let address: String
    var name: String? = nil

    var title: String { name ?? (kind == .relay ? tr("TokenMeter 中继") : displayAddress) }
    var symbol: String { kind == .relay ? "point.3.connected.trianglepath.dotted" : "link" }
    var displayAddress: String {
        guard kind == .relay else { return address }
        return URL(string: address)?.host ?? tr("由配对添加")
    }
}

enum PathStrategy: String, Codable, CaseIterable, Sendable {
    case auto, ordered

    var title: String { self == .auto ? tr("自动择优") : tr("按优先级") }

    var summary: String {
        switch self {
        case .auto: tr("优先使用延迟较低的已验证路径。当前路径可用时，保留稳定连接。")
        case .ordered: tr("从上到下使用第一条可用路径。失联时自动尝试下一条。")
        }
    }
}

struct PathPlan: Codable, Equatable, Sendable {
    var mode: PathStrategy = .auto
    var paths: [DevicePath]
    var preferred: String? = nil
}

struct PathCheck: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
        case available, unreachable, mismatch, unauthorized, invalid

        var label: String {
            switch self {
            case .available: tr("可用")
            case .unreachable: tr("不可达")
            case .mismatch: tr("设备身份不符")
            case .unauthorized: tr("读取授权被拒绝")
            case .invalid: tr("地址无效")
            }
        }
    }

    let id: String
    let kind: DevicePathKind
    let address: String
    let name: String?
    let status: Status
    let milliseconds: Int?

    var path: DevicePath { DevicePath(id: id, kind: kind, address: address, name: name) }
    var latency: String? { milliseconds.map { "\($0) ms" } }
}

struct PathReadBatch<Value: Decodable & Sendable>: Decodable, Sendable {
    let reports: [Value]?
    let checks: [PathCheck]?
    let active: String?
    let error: String?
}
