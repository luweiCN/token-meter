import Foundation

/// 三张汇总表都是 `usage_events` 的纯函数投影，随时可以整体重建。
/// 时区变更后重建即可，不必重扫源文件。
public final class RollupBuilder {
    private let database: SQLiteDatabase
    private static let missingDollarPrice = "e.cost_source = 'unknown' AND (e.tokens_reported != 0 OR e.credits_picos IS NULL)"
    private static let usageDate = TokenMeterDatabaseSchema.localUsageDate("e.observed_epoch_ms")

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func rebuildAll() throws {
        try withTransaction {
            try rebuildAllRows()
            try clearPendingChanges()
        }
    }

    public func rebuildIncremental(sessionIds: Set<Int64>, usageDates: Set<String>) throws {
        guard !sessionIds.isEmpty || !usageDates.isEmpty else { return }
        try withTransaction {
            try rebuildRows(sessionIds: sessionIds, usageDates: usageDates)
        }
    }

    struct Changes {
        let sessionIds: Set<Int64>
        let usageDates: Set<String>
        let requiresFullRollup: Bool

        var changed: Bool { requiresFullRollup || !sessionIds.isEmpty || !usageDates.isEmpty }
    }

    func rebuildPending(forceFull: Bool, flatten: () throws -> Void) throws -> Changes {
        func pendingChanges() throws -> Changes {
            let state = try database.query("SELECT requires_full, time_zone FROM rollup_state WHERE id = 1").first
            let zoneChanged = state?.string("time_zone").map { $0 != timeZone } ?? false
            return Changes(
                sessionIds: Set(try database.query("SELECT session_id FROM rollup_dirty_sessions").compactMap { $0.int("session_id") }),
                usageDates: Set(try database.query("SELECT usage_date FROM rollup_dirty_dates").compactMap { $0.string("usage_date") }),
                requiresFullRollup: forceFull || state?.int("requires_full") == 1 || zoneChanged
            )
        }
        let pending = try pendingChanges()
        guard pending.changed else { return pending }
        return try withTransaction {
            try flatten()
            let changes = try pendingChanges()
            if changes.requiresFullRollup {
                try rebuildAllRows()
            } else {
                try rebuildRows(sessionIds: changes.sessionIds, usageDates: changes.usageDates)
            }
            try clearPendingChanges()
            return changes
        }
    }

    private var timeZone: String {
        ProcessInfo.processInfo.environment["TZ"] ?? TimeZone.autoupdatingCurrent.identifier
    }

    private func clearPendingChanges() throws {
        try database.execute("DELETE FROM rollup_dirty_sessions; DELETE FROM rollup_dirty_dates;")
        try database.execute("UPDATE rollup_state SET requires_full = 0, time_zone = ? WHERE id = 1", [.text(timeZone)])
    }

    private func rebuildAllRows() throws {
        try rebuildDailyRollup()
        try rebuildSessionRollup()
        try rebuildDailyActiveSessions()
    }

    private func rebuildRows(sessionIds: Set<Int64>, usageDates: Set<String>) throws {
        let encoder = JSONEncoder()
        if !sessionIds.isEmpty {
            let ids = String(decoding: try encoder.encode(sessionIds.sorted()), as: UTF8.self)
            try rebuildSessionRollup(ids: ids)
        }
        if !usageDates.isEmpty {
            let dates = String(decoding: try encoder.encode(usageDates.sorted()), as: UTF8.self)
            try rebuildDailyRollup(dates: dates)
            try rebuildDailyActiveSessions(dates: dates)
        }
    }

    private func withTransaction<T>(_ update: () throws -> T) throws -> T {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let result = try update()
            try database.execute("COMMIT")
            return result
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    // 用 UTC 日期前后各留一天做索引区间，再按现有本地日期表达式精确过滤。
    // 避免 UTC 偏移和夏令时切换日的午夜计算误差。
    private static let datedEvents = """
    json_each(?) AS affected CROSS JOIN usage_events e
      ON e.observed_epoch_ms >= 1000 * CAST(strftime('%s', affected.value, '-1 day') AS INTEGER)
     AND e.observed_epoch_ms < 1000 * CAST(strftime('%s', affected.value, '+2 days') AS INTEGER)
     AND \(usageDate) = affected.value
    """

    // MARK: - daily_rollup

    private func rebuildDailyRollup(dates: String? = nil) throws {
        let params = dates.map { [SQLiteValue.text($0)] } ?? []
        let filter = dates == nil ? "" : " WHERE usage_date IN (SELECT value FROM json_each(?))"
        try database.execute("DELETE FROM daily_rollup\(filter)", params)
        try database.execute(
            """
            INSERT INTO daily_rollup(
                usage_date, provider_id, source_kind, project_id, model_canonical,
                sessions_count, events_count,
                tokens_input, tokens_output, tokens_reasoning,
                tokens_cache_read, tokens_cache_write_5m, tokens_cache_write_1h,
                cost_usd_micros, cost_unknown_events,
                token_unreported_events, credits_picos, credit_events
            )
            SELECT
                -- observed_epoch_ms 是 UTC 毫秒，'localtime' 修饰符让 SQLite 把它转换成
                -- 运行机器的本地时区再取日期。不带 'localtime' 就是 UTC 日期，
                -- 会把 UTC+8 用户 00:00-08:00 的活动错记到前一天。
                \(Self.usageDate) AS usage_date,
                s.provider_id,
                s.source_kind,
                s.project_id,
                e.model_canonical,
                -- 分组维度里含 model_canonical，所以这里的会话数是"该模型在该天"的去重数，
                -- 同一个会话当天用了两个模型就会出现在两行里。因此 sessions_count 不能跨组相加，
                -- 总会话数只能来自 session_rollup 或对 usage_events 做 count(distinct session_id)。
                count(DISTINCT e.session_id) AS sessions_count,
                count(*) AS events_count,
                coalesce(sum(e.tokens_input), 0),
                coalesce(sum(e.tokens_output), 0),
                coalesce(sum(e.tokens_reasoning), 0),
                coalesce(sum(e.tokens_cache_read), 0),
                coalesce(sum(e.tokens_cache_write_5m), 0),
                coalesce(sum(e.tokens_cache_write_1h), 0),
                -- sum() 会静默跳过 cost_usd_micros 为 NULL 的行，所以单看这个数字会
                -- 显得"精确"但其实偏低。cost_unknown_events 记下有多少行未定价，
                -- 让调用方能察觉这个总额不完整。
                coalesce(sum(e.cost_usd_micros), 0),
                sum(CASE WHEN \(Self.missingDollarPrice) THEN 1 ELSE 0 END),
                sum(CASE WHEN e.tokens_reported = 0 THEN 1 ELSE 0 END),
                coalesce(sum(e.credits_picos), 0),
                count(e.credits_picos)
            FROM \(dates == nil ? "usage_events e" : Self.datedEvents)
            JOIN agent_sessions s ON s.id = e.session_id
            WHERE s.status != 'deleted'
            GROUP BY usage_date, s.provider_id, s.source_kind, s.project_id, e.model_canonical
            """, params
        )
    }

    // MARK: - daily_active_sessions

    /// 「日 × provider × 主会话」活跃明细（表注释见 TokenMeterDatabaseSchema）。
    /// 子会话通过 coalesce(root_session_key, source_session_key) 折回主会话，
    /// sessions_count 记该主会话当天名下的原始会话数——Electron 的 agentTrend
    /// 数 distinct 主会话、heatmap 对 sessions_count 求和，各取所需且口径不变。
    private func rebuildDailyActiveSessions(dates: String? = nil) throws {
        let params = dates.map { [SQLiteValue.text($0)] } ?? []
        let filter = dates == nil ? "" : " WHERE usage_date IN (SELECT value FROM json_each(?))"
        try database.execute("DELETE FROM daily_active_sessions\(filter)", params)
        try database.execute(
            """
            INSERT INTO daily_active_sessions(usage_date, provider_id, root_session_key, sessions_count)
            SELECT
                \(Self.usageDate) AS usage_date,
                s.provider_id,
                s.source_kind || ':' || coalesce(s.root_session_key, s.source_session_key) AS root_session_key,
                count(DISTINCT e.session_id)
            FROM \(dates == nil ? "usage_events e" : Self.datedEvents)
            JOIN agent_sessions s ON s.id = e.session_id
            WHERE s.status != 'deleted'
            -- 按位置序号分组：裸写 root_session_key 会被解析成 s.root_session_key
            -- 源列（主会话 NULL、子会话非空 → 分组裂开，同拼接键两行撞 UNIQUE），
            -- 而不是 SELECT 里的 coalesce 拼接别名。
            GROUP BY 1, 2, 3
            """, params
        )
    }

    // MARK: - session_rollup

    private func rebuildSessionRollup(ids: String? = nil) throws {
        let params = ids.map { [SQLiteValue.text($0)] } ?? []
        let filter = ids == nil ? "" : "session_id IN (SELECT value FROM json_each(?))"
        try database.execute("DELETE FROM session_rollup\(ids == nil ? "" : " WHERE " + filter)", params)
        try database.execute(
            """
            INSERT INTO session_rollup(
                session_id, first_event_epoch_ms, last_event_epoch_ms, events_count,
                tokens_total, cost_usd_micros, cost_unknown_events,
                token_unreported_events, credits_picos, credit_events, primary_model
            )
            SELECT
                e.session_id,
                min(e.observed_epoch_ms),
                max(e.observed_epoch_ms),
                count(*),
                coalesce(sum(e.tokens_total), 0),
                coalesce(sum(e.cost_usd_micros), 0),
                sum(CASE WHEN \(Self.missingDollarPrice) THEN 1 ELSE 0 END),
                sum(CASE WHEN e.tokens_reported = 0 THEN 1 ELSE 0 END),
                coalesce(sum(e.credits_picos), 0),
                count(e.credits_picos),
                (
                    -- 该会话内 token 总数最大的模型；按 token 数降序、模型名升序打破平局，
                    -- 保证结果确定，不依赖行的物理顺序。
                    SELECT e2.model_canonical
                    FROM usage_events e2
                    WHERE e2.session_id = e.session_id
                    GROUP BY e2.model_canonical
                    ORDER BY sum(e2.tokens_total) DESC, e2.model_canonical ASC
                    LIMIT 1
                )
            FROM usage_events e
            JOIN agent_sessions s ON s.id = e.session_id
            WHERE s.status != 'deleted'
            \(ids == nil ? "" : "AND e." + filter)
            GROUP BY e.session_id
            """, params
        )
    }
}
