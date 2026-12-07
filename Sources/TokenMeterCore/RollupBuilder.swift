import Foundation

/// 三张汇总表都是 `usage_events` 的纯函数投影，随时可以整体重建。
/// 时区变更后重建即可，不必重扫源文件。
public final class RollupBuilder {
    private let database: SQLiteDatabase
    private static let missingDollarPrice = "e.cost_source = 'unknown' AND (e.tokens_reported != 0 OR e.credits_picos IS NULL)"

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func rebuildAll() throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            try rebuildDailyRollup()
            try rebuildSessionRollup()
            try rebuildDailyActiveSessions()
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    // MARK: - daily_rollup

    private func rebuildDailyRollup() throws {
        try database.execute("DELETE FROM daily_rollup")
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
                date(e.observed_epoch_ms / 1000, 'unixepoch', 'localtime') AS usage_date,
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
            FROM usage_events e
            JOIN agent_sessions s ON s.id = e.session_id
            WHERE s.status != 'deleted'
            GROUP BY usage_date, s.provider_id, s.source_kind, s.project_id, e.model_canonical
            """
        )
    }

    // MARK: - daily_active_sessions

    /// 「日 × provider × 主会话」活跃明细（表注释见 TokenMeterDatabaseSchema）。
    /// 子会话通过 coalesce(root_session_key, source_session_key) 折回主会话，
    /// sessions_count 记该主会话当天名下的原始会话数——Electron 的 agentTrend
    /// 数 distinct 主会话、heatmap 对 sessions_count 求和，各取所需且口径不变。
    private func rebuildDailyActiveSessions() throws {
        try database.execute("DELETE FROM daily_active_sessions")
        try database.execute(
            """
            INSERT INTO daily_active_sessions(usage_date, provider_id, root_session_key, sessions_count)
            SELECT
                date(e.observed_epoch_ms / 1000, 'unixepoch', 'localtime') AS usage_date,
                s.provider_id,
                s.source_kind || ':' || coalesce(s.root_session_key, s.source_session_key) AS root_session_key,
                count(DISTINCT e.session_id)
            FROM usage_events e
            JOIN agent_sessions s ON s.id = e.session_id
            WHERE s.status != 'deleted'
            -- 按位置序号分组：裸写 root_session_key 会被解析成 s.root_session_key
            -- 源列（主会话 NULL、子会话非空 → 分组裂开，同拼接键两行撞 UNIQUE），
            -- 而不是 SELECT 里的 coalesce 拼接别名。
            GROUP BY 1, 2, 3
            """
        )
    }

    // MARK: - session_rollup

    private func rebuildSessionRollup() throws {
        try database.execute("DELETE FROM session_rollup")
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
            GROUP BY e.session_id
            """
        )
    }
}
