import Foundation

public enum ProviderSnapshotDiskCache {
    public static func read(from url: URL) throws -> [ProviderUsageSnapshot] {
        try readLocal(from: url).snapshots
    }

    // 归属与读数来自同一次原子替换。公开快照和 IPC 不带本机私有字段。
    private struct Entry: Decodable {
        private struct AntigravityEvidence: Decodable {
            let observedAt: Date
            let loginHash: String
            let snapshotDigest: String
        }

        let snapshot: ProviderUsageSnapshot
        let account: String?
        let antigravityAccount: String?

        private enum CodingKeys: String, CodingKey {
            case account = "_codexAccount"
            case antigravityEvidence = "_antigravityQuota"
        }

        init(from decoder: Decoder) throws {
            snapshot = try ProviderUsageSnapshot(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            account = try fields.decodeIfPresent(String.self, forKey: .account)
            if snapshot.providerId == "antigravity",
               let evidence = try? fields.decode(AntigravityEvidence.self, forKey: .antigravityEvidence),
               floor(evidence.observedAt.timeIntervalSince1970) == floor(snapshot.fetchedAt.timeIntervalSince1970),
               !evidence.loginHash.isEmpty, !evidence.snapshotDigest.isEmpty {
                antigravityAccount = evidence.loginHash
            } else {
                antigravityAccount = nil
            }
        }
    }

    package static func readLocal(from url: URL) throws -> (
        snapshots: [ProviderUsageSnapshot], codexAccount: String?, antigravityAccount: String?
    ) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ([], nil, nil)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let field = try decoder.singleValueContainer()
            let text = try field.decode(String.self)
            for fractional in [false, true] {
                if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: fractional).parse(text) {
                    return date
                }
            }
            throw DecodingError.dataCorruptedError(in: field, debugDescription: "Expected an RFC 3339 timestamp")
        }
        let entries = try decoder.decode([Entry].self, from: Data(contentsOf: url))
        return (
            entries.map(\.snapshot),
            entries.first { $0.snapshot.providerId == "codex" }?.account,
            entries.first { $0.snapshot.providerId == "antigravity" }?.antigravityAccount
        )
    }
}
