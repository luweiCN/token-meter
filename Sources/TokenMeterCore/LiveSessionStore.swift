import Darwin
import Foundation

/// hooks 上报的会话生命周期事件（IPC 方法 agent.sessionEvent 的领域形状）。
public struct AgentSessionEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case start
        case heartbeat
        /// agent 正等待权限确认或提问的答复。
        case blocked
        case idle
        case stop
    }

    /// 与 settings 的 enabledAgentKinds 同一命名空间。
    public static let allowedAgentKinds: Set<String> = ["claudeCode", "codex", "omp", "opencode", "reasonix", "dsh", "grok"]

    public let agentKind: String
    public let sessionId: String
    public let kind: Kind
    public let cwd: String?
    /// 上报方的 agent 进程 pid（shell hook 取 $PPID、OMP 扩展取 process.pid）。
    /// start 事件据此把同进程的旧会话置 ended（/resume、/clear 切会话时旧会话
    /// 不再有任何事件）。解析不了就当没有——只损失互斥，不拒事件。
    public let ownerPid: Int?

    public init?(agentKind: String, sessionId: String, kind: String, cwd: String?, ownerPid: String? = nil) {
        guard Self.allowedAgentKinds.contains(agentKind),
              !sessionId.isEmpty,
              let parsedKind = Kind(rawValue: kind) else {
            return nil
        }
        self.agentKind = agentKind
        self.sessionId = sessionId
        self.kind = parsedKind
        self.cwd = cwd
        self.ownerPid = ownerPid.flatMap(Int32.init).flatMap { $0 > 0 ? Int($0) : nil }
    }
}

/// live_sessions 表的读写（表定义见 TokenMeterDatabaseSchema.runtimeTables）。
/// Electron 的 overviewRepository 直读同一张表判定 isLive / isBlocked——上报优先、
/// 未上报的 agent 回退「最近有事件写入」的推断。
public final class LiveSessionStore {
    private let database: SQLiteDatabase

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func clearAll() throws {
        try database.execute("DELETE FROM live_sessions")
    }

    @discardableResult
    public func apply(_ event: AgentSessionEvent) throws -> [(agentKind: String, sessionId: String)] {
        if event.kind == .start, let ownerPid = event.ownerPid {
            try database.execute("BEGIN IMMEDIATE")
            do {
                let ended = try database.query(
                    """
                    UPDATE live_sessions SET state = 'ended', blocked = 0, last_seen_at = datetime('now')
                    WHERE agent_kind = ? AND owner_pid = ? AND session_id != ? AND state IN ('running', 'idle')
                    RETURNING agent_kind, session_id
                    """,
                    [.text(event.agentKind), .int(Int64(ownerPid)), .text(event.sessionId)]
                )
                try persist(event)
                try database.execute("COMMIT")
                return ended.compactMap(Self.sessionIdentity)
            } catch {
                try? database.execute("ROLLBACK")
                throw error
            }
        }
        try persist(event)
        return []
    }

    private func persist(_ event: AgentSessionEvent) throws {
        let state: String
        switch event.kind {
        case .idle: state = "idle"
        case .stop: state = "ended"
        case .start, .heartbeat, .blocked: state = "running"
        }
        try database.execute(
            """
            INSERT INTO live_sessions (agent_kind, session_id, cwd, owner_pid, state, blocked, started_at, last_seen_at)
            VALUES (?, ?, ?, ?, ?, ?, datetime('now'), datetime('now'))
            ON CONFLICT(agent_kind, session_id) DO UPDATE SET
              state = excluded.state,
              blocked = excluded.blocked,
              last_seen_at = datetime('now'),
              cwd = COALESCE(excluded.cwd, live_sessions.cwd),
              owner_pid = COALESCE(excluded.owner_pid, live_sessions.owner_pid)
            """,
            [
                .text(event.agentKind),
                .text(event.sessionId),
                event.cwd.map(SQLiteValue.text) ?? .null,
                event.ownerPid.map { SQLiteValue.int(Int64($0)) } ?? .null,
                .text(state),
                .int(event.kind == .blocked ? 1 : 0)
            ]
        )
    }

    public static func defaultProcessAlive(_ pid: Int32) -> Bool {
        processAlive(pid, signal: Darwin.kill)
    }

    static func processAlive(_ pid: Int32, signal: (Int32, Int32) -> Int32) -> Bool {
        signal(pid, 0) == 0 || errno != ESRCH
    }

    public func reapDeadProcesses(
        isProcessAlive: (Int32) -> Bool = LiveSessionStore.defaultProcessAlive
    ) throws -> [(agentKind: String, sessionId: String)] {
        let candidates = try database.query(
            """
            SELECT agent_kind, session_id, owner_pid, state, last_seen_at,
                CASE WHEN state = 'idle' THEN last_seen_at <= datetime('now', '-30 minutes')
                     ELSE last_seen_at <= datetime('now', '-5 minutes') END AS expired
            FROM live_sessions WHERE state IN ('running', 'idle')
            ORDER BY agent_kind, session_id
            """
        )
        var aliveByPID: [Int32: Bool] = [:]
        var ended: [(agentKind: String, sessionId: String)] = []
        for row in candidates {
            guard let identity = Self.sessionIdentity(row), let state = row.string("state"),
                  let lastSeen = row.string("last_seen_at") else { continue }
            let storedPID = row.int("owner_pid")
            let pid = storedPID.flatMap(Int32.init(exactly:)).flatMap { $0 > 0 ? $0 : nil }
            let expired = row.int("expired") == 1
            var shouldEnd = expired && (state == "idle" || pid == nil)
            if !shouldEnd, let pid {
                let alive = aliveByPID[pid] ?? isProcessAlive(pid)
                aliveByPID[pid] = alive
                shouldEnd = !alive
            }
            if shouldEnd {
                let updated = try database.query(
                    """
                    UPDATE live_sessions SET state = 'ended', blocked = 0, last_seen_at = datetime('now')
                    WHERE agent_kind = ? AND session_id = ? AND state = ? AND last_seen_at = ? AND owner_pid IS ?
                    RETURNING agent_kind, session_id
                    """,
                    [.text(identity.agentKind), .text(identity.sessionId), .text(state), .text(lastSeen),
                     storedPID.map(SQLiteValue.int) ?? .null]
                )
                ended.append(contentsOf: updated.compactMap(Self.sessionIdentity))
            }
        }
        return ended
    }

    public func hasActiveSessions() throws -> Bool {
        try !database.query("SELECT 1 FROM live_sessions WHERE state IN ('running', 'idle') LIMIT 1").isEmpty
    }

    public func runningSessions() throws -> [(agentKind: String, sessionId: String)] {
        try database.query(
            "SELECT agent_kind, session_id FROM live_sessions WHERE state = 'running' ORDER BY agent_kind, session_id"
        ).compactMap(Self.sessionIdentity)
    }

    private static func sessionIdentity(_ row: SQLiteRow) -> (agentKind: String, sessionId: String)? {
        guard let agentKind = row.string("agent_kind"), let sessionId = row.string("session_id") else { return nil }
        return (agentKind, sessionId)
    }
}
