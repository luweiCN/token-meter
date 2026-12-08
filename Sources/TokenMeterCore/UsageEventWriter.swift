import Foundation

/// 把 `ParsedSession` 落库到 `usage_events` / `agent_sessions` / `projects`。
///
/// 唯一的用量写入方：Task 14 让 scanner 只调本类，Task 18 删掉了 v1 的
/// `LocalAgentUsageRepository` 与三张 v1 用量表。
public final class UsageEventWriter {
    private let database: SQLiteDatabase
    private var costCalculator: CostCalculator
    private let dateFormatter = ISO8601DateFormatter()

    public init(database: SQLiteDatabase, costCalculator: CostCalculator) {
        self.database = database
        self.costCalculator = costCalculator
        dateFormatter.formatOptions = [.withInternetDateTime]
    }

    /// 用户自定义定价变化后由 scanner 调用；只影响此后写入事件的计价，
    /// 存量行的重算走 scanner 的重投影。
    public func updateCostCalculator(_ calculator: CostCalculator) {
        costCalculator = calculator
    }

    public func write(
        _ session: ParsedSession,
        scanRootId: Int64,
        sourceFileId: Int64,
        runId: Int64?,
        rootSessionKeyOverride: String? = nil,
        subagentLabelOverride: String? = nil,
        replacingFileEvents: Bool = false
    ) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            if replacingFileEvents {
                try database.execute("DELETE FROM usage_events WHERE source_file_id = ?", [.int(sourceFileId)])
            }
            let projectId = try upsertProject(session.projectPath)
            try upsertAgentSession(
                session, scanRootId: scanRootId, projectId: projectId, runId: runId,
                rootSessionKey: rootSessionKeyOverride ?? session.rootSessionKey,
                subagentLabel: subagentLabelOverride ?? session.subagentLabel
            )
            let sessionId = try lookupSessionId(sourceKind: session.sourceKind, sessionKey: session.sessionKey)
            let defaultDedupeScopeKey = "\(session.sourceKind.rawValue):\(session.sessionKey)"

            for event in UsageEventDeduplicator.deduplicate(session.events) {
                try writeEvent(
                    event,
                    sessionId: sessionId,
                    sourceFileId: sourceFileId,
                    defaultDedupeScopeKey: defaultDedupeScopeKey
                )
            }

            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    /// 断点续读的位置按**文件**取。一个 session 横跨父 jsonl 与多个 subagent jsonl，
    /// 各文件的偏移互不相干，绝不能按 session_id 取（会把不同文件的偏移混在一起）。
    public func lastSourceOffset(sourceFileId: Int64) throws -> Int64? {
        try database.query(
            "SELECT max(source_offset) AS max_offset FROM usage_events WHERE source_file_id = ?",
            [.int(sourceFileId)]
        ).first?.int("max_offset")
    }

    /// 把直接父引用拍平到最终根会话。Codex v2 与 OpenCode 都允许多层子代理；单个源文件
    /// 通常只知道直接父级，所以在已知 session 图上补一次递归闭包。
    func flattenRootSessionKeys() throws {
        try database.execute(
            """
            WITH RECURSIVE lineage(child_id, source_kind, root_key, depth, visited) AS (
              SELECT id, source_kind, root_session_key, 0, '|' || source_session_key || '|'
              FROM agent_sessions
              WHERE root_session_key IS NOT NULL
              UNION ALL
              SELECT l.child_id, l.source_kind, parent.root_session_key, l.depth + 1,
                     l.visited || parent.source_session_key || '|'
              FROM lineage l
              JOIN agent_sessions parent
                ON parent.source_kind = l.source_kind
               AND parent.source_session_key = l.root_key
              WHERE parent.root_session_key IS NOT NULL
                AND l.depth < 64
                AND instr(l.visited, '|' || parent.source_session_key || '|') = 0
            ), ultimate AS (
              SELECT child_id, root_key
              FROM lineage candidate
              WHERE depth = (
                SELECT max(depth) FROM lineage all_depths
                WHERE all_depths.child_id = candidate.child_id
              )
            )
            UPDATE agent_sessions
            SET root_session_key = (
              SELECT root_key FROM ultimate WHERE child_id = agent_sessions.id
            )
            WHERE id IN (SELECT child_id FROM ultimate)
              AND root_session_key IS NOT (SELECT root_key FROM ultimate WHERE child_id = agent_sessions.id)
            """
        )
    }

    // MARK: - Project

    private func upsertProject(_ path: String?) throws -> Int64? {
        guard let path, !path.isEmpty else { return nil }
        let lastComponent = URL(fileURLWithPath: path).lastPathComponent
        let displayName = lastComponent.isEmpty ? path : lastComponent
        try database.execute(
            """
            INSERT INTO projects(project_key, canonical_path, display_name, first_seen_at, last_seen_at)
            VALUES (?, ?, ?, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
            ON CONFLICT(project_key) DO UPDATE SET
                canonical_path = excluded.canonical_path,
                display_name = excluded.display_name,
                last_seen_at = CURRENT_TIMESTAMP
            """,
            [.text(path), .text(path), .text(displayName)]
        )
        return try database.query("SELECT id FROM projects WHERE project_key = ?", [.text(path)]).first?.int("id")
    }

    // MARK: - Session

    private func upsertAgentSession(
        _ session: ParsedSession, scanRootId: Int64, projectId: Int64?, runId: Int64?,
        rootSessionKey: String?, subagentLabel: String?
    ) throws {
        // model_name / source_file_id 是 v1 遗留列，v2 写入路径不填它们，Task 18 会删掉这两列。
        try database.execute(
            """
            INSERT INTO agent_sessions(
                source_kind,
                source_session_key,
                scan_root_id,
                project_id,
                provider_id,
                cli_version,
                session_started_at,
                session_updated_at,
                source_revision,
                first_seen_run_id,
                last_seen_run_id,
                last_indexed_run_id,
                raw_meta_json,
                root_session_key,
                subagent_label
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(source_kind, source_session_key) DO UPDATE SET
                scan_root_id = excluded.scan_root_id,
                project_id = excluded.project_id,
                provider_id = excluded.provider_id,
                cli_version = excluded.cli_version,
                session_started_at = coalesce(agent_sessions.session_started_at, excluded.session_started_at),
                session_updated_at = excluded.session_updated_at,
                source_revision = excluded.source_revision,
                last_seen_run_id = excluded.last_seen_run_id,
                last_indexed_run_id = excluded.last_indexed_run_id,
                raw_meta_json = excluded.raw_meta_json,
                root_session_key = excluded.root_session_key,
                subagent_label = excluded.subagent_label,
                status = 'active',
                deleted_at = NULL
            """,
            [
                .text(session.sourceKind.rawValue),
                .text(session.sessionKey),
                .int(scanRootId),
                sqliteInt(projectId),
                .text(session.providerId ?? session.sourceKind.defaultProviderId),
                sqliteText(session.cliVersion),
                sqliteText(session.startedAt.map(dateFormatter.string(from:))),
                sqliteText(session.updatedAt.map(dateFormatter.string(from:))),
                .text("\(session.sourceKind.rawValue):\(session.events.count)"),
                sqliteInt(runId),
                sqliteInt(runId),
                sqliteInt(runId),
                sqliteText(rawMetaJSON(session.rawMeta)),
                sqliteText(rootSessionKey),
                sqliteText(subagentLabel)
            ]
        )
    }

    private func lookupSessionId(sourceKind: SourceKind, sessionKey: String) throws -> Int64 {
        try database.query(
            "SELECT id FROM agent_sessions WHERE source_kind = ? AND source_session_key = ?",
            [.text(sourceKind.rawValue), .text(sessionKey)]
        )[0].int("id") ?? 0
    }

    private func rawMetaJSON(_ meta: [String: String]) -> String? {
        guard !meta.isEmpty else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: meta) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Events

    private func writeEvent(
        _ event: UsageEvent,
        sessionId: Int64,
        sourceFileId: Int64,
        defaultDedupeScopeKey: String
    ) throws {
        let dedupeScopeKey = event.dedupeKey == nil
            ? nil
            : (event.dedupeScopeKey ?? defaultDedupeScopeKey)
        var effectiveCredit = event.creditUsage
        if let dedupeKey = event.dedupeKey {
            // `idx_usage_dedupe` 是 UNIQUE(dedupe_scope_key, dedupe_key)，`INSERT OR IGNORE`
            // 只能挡住第二次写入，但保留的是**先写入的那条**——扫描顺序（先扫到哪个文件）
            // 与事件的完整度无关。这里显式查出已有行，用 `UsageEventPrecedence`（与
            // `UsageEventDeduplicator` 同一裁决）比较：候选胜出就删旧插新，落败就丢弃候选。
            //
            // 续读路径专属：同一 messageId 的流式帧分属两次扫描，output 逐帧增长。内存去重看不到
            // 彼此，只有这里能挡住——若仍「保留最早」，先落库的中间帧（output=4）会永久顶掉续读到
            // 的最终帧（output=559）。Task 14g 只修了内存那一遍，漏了这里。
            let existingRows = try database.query(
                """
                SELECT id, tokens_total, tokens_reported, observed_epoch_ms, event_seq, cost_source,
                       credits_picos, original_credits_picos, billable
                FROM usage_events
                WHERE dedupe_scope_key = ? AND dedupe_key = ?
                """,
                [.text(dedupeScopeKey ?? defaultDedupeScopeKey), .text(dedupeKey)]
            )
            if let existing = existingRows.first, let existingId = existing.int("id") {
                // 决胜列均为 NOT NULL（tokens_total 是生成列），兜底值只在理论上不可达的读失败时生效。
                let existingFields = UsageEventPrecedence.Fields(
                    tokensTotal: existing.int("tokens_total") ?? 0,
                    tokensReported: (existing.int("tokens_reported") ?? 1) == 1,
                    observedEpochMs: existing.int("observed_epoch_ms") ?? Int64.max,
                    eventSeq: existing.int("event_seq") ?? Int64.max
                )
                let existingCredit = existing.int("credits_picos").map {
                    ProviderCreditUsage(
                        actualPicos: $0,
                        originalPicos: existing.int("original_credits_picos"),
                        billable: existing.int("billable").map { $0 == 1 }
                    )
                }
                guard UsageEventPrecedence.candidateWins(event.precedenceFields, over: existingFields) else {
                    // Token 胜者没有 Credits 时，败者仍可补齐这一正交事实；不能因
                    // UNIQUE 去重把 WorkBuddy 数据库兜底或 Qoder Credits 静默吞掉。
                    if existingCredit == nil, let effectiveCredit {
                        try database.execute(
                            "UPDATE usage_events SET credits_picos = ?, original_credits_picos = ?, billable = ? WHERE id = ?",
                            [
                                .int(effectiveCredit.actualPicos),
                                effectiveCredit.originalPicos.map(SQLiteValue.int) ?? .null,
                                effectiveCredit.billable.map { .int($0 ? 1 : 0) } ?? .null,
                                .int(existingId)
                            ]
                        )
                        if existingFields.tokensTotal == 0,
                           effectiveCredit.actualPicos > 0 || (effectiveCredit.originalPicos ?? 0) > 0,
                           existing.string("cost_source") != CostSource.reported.rawValue {
                            try database.execute(
                                "UPDATE usage_events SET cost_usd_micros = NULL, cost_source = 'unknown' WHERE id = ?",
                                [.int(existingId)]
                            )
                        }
                    }
                    return
                }
                if effectiveCredit == nil { effectiveCredit = existingCredit }
                try database.execute("DELETE FROM usage_events WHERE id = ?", [.int(existingId)])
            }
        }

        let eventForCost = event.replacingCreditUsage(effectiveCredit)
        let (costMicros, costSource) = costCalculator.cost(for: eventForCost)

        // 上报价没被采信（computed/unknown）但事件确实带着它时，把原值留在
        // reported_cost_usd_micros：供模型级本地定价审计，也供 custom-pricing 移除后还原。
        let reportedBackup = costSource == .reported ? nil : event.reportedCostUSDMicros

        // ON CONFLICT(source_file_id, event_seq) DO UPDATE 提供的是**幂等重放**，不是防重复计数：
        // 崩溃恢复（见 LocalAgentScanner 的 I2）会从头全量重读同一文件，重新写出相同的
        // (source_file_id, event_seq)+相同取值，DO UPDATE 让这次重写成为无副作用的覆盖
        // （DO NOTHING 也可；抛错则会把正常恢复变成硬失败）。防重复计数靠的是 resumeOffset
        // 的正确与 parser_state 同步推进——被错误续读重读的行会拿到新 seq，绕过本约束。
        try database.execute(
            """
            INSERT INTO usage_events(
                session_id, source_file_id, event_seq, observed_epoch_ms,
                model_name, model_canonical,
                tokens_input, tokens_output, tokens_reasoning,
                tokens_cache_read, tokens_cache_write_5m, tokens_cache_write_1h,
                cost_usd_micros, cost_source, reported_cost_usd_micros,
                tokens_reported, credits_picos, original_credits_picos, billable,
                dedupe_key, dedupe_scope_key, source_offset, is_sidechain
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(source_file_id, event_seq) DO UPDATE SET
                session_id = excluded.session_id,
                observed_epoch_ms = excluded.observed_epoch_ms,
                model_name = excluded.model_name,
                model_canonical = excluded.model_canonical,
                tokens_input = excluded.tokens_input,
                tokens_output = excluded.tokens_output,
                tokens_reasoning = excluded.tokens_reasoning,
                tokens_cache_read = excluded.tokens_cache_read,
                tokens_cache_write_5m = excluded.tokens_cache_write_5m,
                tokens_cache_write_1h = excluded.tokens_cache_write_1h,
                cost_usd_micros = excluded.cost_usd_micros,
                cost_source = excluded.cost_source,
                reported_cost_usd_micros = excluded.reported_cost_usd_micros,
                tokens_reported = excluded.tokens_reported,
                credits_picos = excluded.credits_picos,
                original_credits_picos = excluded.original_credits_picos,
                billable = excluded.billable,
                dedupe_key = excluded.dedupe_key,
                dedupe_scope_key = excluded.dedupe_scope_key,
                source_offset = excluded.source_offset,
                is_sidechain = excluded.is_sidechain
            """,
            [
                .int(sessionId),
                .int(sourceFileId),
                .int(Int64(event.eventSeq)),
                .int(event.observedEpochMilliseconds),
                sqliteText(event.modelName),
                .text(ModelNameNormalizer.canonical(event.modelName)),
                .int(event.inputTokens),
                .int(event.outputTokens),
                .int(event.reasoningTokens),
                .int(event.cacheReadTokens),
                .int(event.cacheWrite5mTokens),
                .int(event.cacheWrite1hTokens),
                costMicros.map(SQLiteValue.int) ?? .null,
                .text(costSource.rawValue),
                reportedBackup.map(SQLiteValue.int) ?? .null,
                .int(event.tokensReported ? 1 : 0),
                effectiveCredit.map { .int($0.actualPicos) } ?? .null,
                effectiveCredit?.originalPicos.map(SQLiteValue.int) ?? .null,
                effectiveCredit?.billable.map { .int($0 ? 1 : 0) } ?? .null,
                sqliteText(event.dedupeKey),
                sqliteText(dedupeScopeKey),
                .int(event.sourceOffset),
                .int(event.isSidechain ? 1 : 0)
            ]
        )
    }

    // MARK: - Helpers

    private func sqliteInt(_ value: Int64?) -> SQLiteValue {
        value.map(SQLiteValue.int) ?? .null
    }

    private func sqliteText(_ value: String?) -> SQLiteValue {
        value.map(SQLiteValue.text) ?? .null
    }
}
