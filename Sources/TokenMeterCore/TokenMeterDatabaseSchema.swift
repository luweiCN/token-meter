public enum TokenMeterDatabaseSchema {
    /// `zaly_jsonl` 仅用于让已有配置行无损通过表重建；它没有对应的 SourceKind、
    /// 默认扫描根或 provider，不能被当作本次目标产品的数据源。
    static let acceptedScanRootKindsSQL = (SourceKind.allCases.map(\.rawValue) + ["zaly_jsonl"])
        .map { "'\($0)'" }.joined(separator: ", ")

    /// 派生数据的 schema 版本。改动它 == 下次启动删光派生表、重建、等一次全量重扫。
    /// 这是【零成本】的：数据的真相在会话文件里（~/.claude、~/.codex、~/.omp、opencode.db），不在这里。
    /// 因此不需要 V1/V2/V3 那套版本化迁移链，也不需要「加列必须是加法」那套开发期约束。
    ///
    /// 为什么是 4 而不是 1：历史迁移链用 user_version 1/2/3 编号，生产库现在停在 user_version = 1
    /// 的老 v1 形状（没有 usage_events）。若 derivedVersion 也取 1，migrate 会把老 v1 库误判成
    /// 「已是最新」而跳过重建，永远建不出 usage_events。取 4（大于历史最大值 3）保证任何遗留库
    /// （user_version ∈ 0/1/2/3）都与之不等，从而在下次启动时触发一次重建。
    /// 5：agent_sessions 加 root_session_key/subagent_label、source_files 加 subagent_label（子代理归并）
    /// 6：价格快照更新（新收 gpt-5.6 系列等），重建以重算既有 unknown 事件的成本
    /// 7：Codex dedupe_key 改锚 total 四元组（resume 重放会改写 timestamp，旧键去重失效、
    ///    历史被重复计数——实测单日虚增 18 亿 token），重建以清洗既有重复事件
    /// 9：模型归一化改为取 `/` 最后一段（codex/gpt-5.6-sol 与裸名归并，渠道前缀
    ///    不属于模型身份，用户裁定），重建以重算既有事件的 model_canonical
    /// 10：Codex/OpenCode fork 回放改为跨 session 作用域去重，补 OpenCode v2/WAL 快照，
    ///     并重算 Codex 的迟到模型归属。
    /// 11：新增 DSH（DeepSeek Harness）数据源 + 定价补齐（muse-spark-1.2 等官价、meta 前缀剥离），重建以覆盖 unknown 为 computed
    /// 12：usage_events 加 reported_cost_usd_micros（原始上报价留底）。本地模型级定价或
    ///     custom-pricing 的 ignoreReported 把 reported 行改写成 computed 时，保留原值以便审计。
    /// 13：Codex Fast 从 service_tier 合成 {base}-fast；OpenCode *-fast 按 API Fast 价重算
    /// 14：Codex 预筛保留 thread_settings_applied；重扫修正曾被误算成 Standard 的 Fast 事件
    /// 15：峰谷模型按模型级本地时刻表优先于任何供应商上报价，重扫修正既有 DeepSeek 成本
    /// 16：价格表保留长上下文档位，并持久化逐模型指纹以支持运行时价格快照增量重算
    /// 17：新增千问 Code、Qoder、WorkBuddy；保存 Token 可用状态与供应商内 Credits
    /// 18：新增供应商模型目录，用 Qoder 官方 initialize 响应展示服务端模型名称
    /// 19：Qoder 正数 Credits + 全零 Token 计数器改判为 Token 未提供，重扫历史事件
    public static let derivedVersion: Int64 = 20

    /// Hook 状态独立于用量索引，跨扫描进程与应用重启保留。
    public static let runtimeTables = """
    CREATE TABLE IF NOT EXISTS live_sessions (
      agent_kind TEXT NOT NULL,
      session_id TEXT NOT NULL,
      cwd TEXT,
      owner_pid INTEGER,
      state TEXT NOT NULL CHECK (state IN ('running', 'idle', 'ended')),
      blocked INTEGER NOT NULL DEFAULT 0 CHECK (blocked IN (0, 1)),
      started_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      last_seen_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      PRIMARY KEY (agent_kind, session_id)
    );
    """

    // 与事件或会话归属变更同时提交，游标领先或进程退出时，下轮仍能补齐投影。
    static let rollupTrackingTables = """
    CREATE TABLE IF NOT EXISTS rollup_dirty_sessions (session_id INTEGER PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS rollup_dirty_dates (usage_date TEXT PRIMARY KEY NOT NULL) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS rollup_state (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      requires_full INTEGER NOT NULL,
      time_zone TEXT
    );
    INSERT INTO rollup_state(id, requires_full)
    VALUES (1, EXISTS (SELECT 1 FROM usage_events LIMIT 1))
    ON CONFLICT(id) DO NOTHING;

    CREATE TRIGGER IF NOT EXISTS rollup_usage_insert AFTER INSERT ON usage_events BEGIN
      \(trackUsage("new"))
    END;
    CREATE TRIGGER IF NOT EXISTS rollup_usage_delete AFTER DELETE ON usage_events BEGIN
      \(trackUsage("old"))
    END;
    CREATE TRIGGER IF NOT EXISTS rollup_usage_update
    AFTER UPDATE OF session_id, observed_epoch_ms, model_canonical, tokens_input, tokens_output,
      tokens_reasoning, tokens_cache_read, tokens_cache_write_5m, tokens_cache_write_1h,
      cost_usd_micros, cost_source, tokens_reported, credits_picos ON usage_events
    WHEN old.session_id IS NOT new.session_id OR old.observed_epoch_ms IS NOT new.observed_epoch_ms
      OR old.model_canonical IS NOT new.model_canonical
      OR old.tokens_input IS NOT new.tokens_input OR old.tokens_output IS NOT new.tokens_output
      OR old.tokens_reasoning IS NOT new.tokens_reasoning OR old.tokens_cache_read IS NOT new.tokens_cache_read
      OR old.tokens_cache_write_5m IS NOT new.tokens_cache_write_5m
      OR old.tokens_cache_write_1h IS NOT new.tokens_cache_write_1h
      OR old.cost_usd_micros IS NOT new.cost_usd_micros OR old.cost_source IS NOT new.cost_source
      OR old.tokens_reported IS NOT new.tokens_reported OR old.credits_picos IS NOT new.credits_picos
    BEGIN
      \(trackUsage("old"))
      \(trackUsage("new"))
    END;
    CREATE TRIGGER IF NOT EXISTS rollup_session_update
    AFTER UPDATE OF status, provider_id, source_kind, project_id, root_session_key, source_session_key ON agent_sessions
    WHEN (old.status = 'deleted') != (new.status = 'deleted')
      OR old.provider_id IS NOT new.provider_id OR old.source_kind IS NOT new.source_kind
      OR old.project_id IS NOT new.project_id OR old.root_session_key IS NOT new.root_session_key
      OR old.source_session_key IS NOT new.source_session_key
    BEGIN
      INSERT INTO rollup_dirty_sessions
      SELECT new.id WHERE EXISTS (SELECT 1 FROM usage_events WHERE session_id = new.id)
      ON CONFLICT DO NOTHING;
      INSERT INTO rollup_dirty_dates
      SELECT DISTINCT \(localUsageDate("observed_epoch_ms")) FROM usage_events
      WHERE session_id = new.id AND \(localUsageDate("observed_epoch_ms")) IS NOT NULL
      ON CONFLICT DO NOTHING;
    END;
    CREATE TRIGGER IF NOT EXISTS rollup_scan_root_delete AFTER DELETE ON scan_roots BEGIN
      UPDATE rollup_state SET requires_full = 1 WHERE id = 1;
    END;
    """

    static func localUsageDate(_ epochMilliseconds: String) -> String {
        "date(\(epochMilliseconds) / 1000, 'unixepoch', 'localtime')"
    }

    private static func trackUsage(_ row: String) -> String {
        let date = localUsageDate("\(row).observed_epoch_ms")
        return """
        INSERT INTO rollup_dirty_sessions VALUES (\(row).session_id) ON CONFLICT DO NOTHING;
        INSERT INTO rollup_dirty_dates SELECT \(date) WHERE \(date) IS NOT NULL ON CONFLICT DO NOTHING;
        """
    }

    public static let configTables = """
    CREATE TABLE IF NOT EXISTS app_settings (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      app_language TEXT NOT NULL DEFAULT 'system' CHECK (app_language IN ('system', 'zh-CN', 'en'))
    );

    CREATE TABLE IF NOT EXISTS settings (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      value_type TEXT NOT NULL CHECK (value_type IN ('string', 'int', 'bool', 'json')),
      version INTEGER NOT NULL,
      updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      updated_by TEXT NOT NULL CHECK (updated_by IN ('swift', 'electron', 'migrator', 'importer'))
    );

    CREATE TABLE IF NOT EXISTS provider_config_overrides (
      provider_id TEXT PRIMARY KEY,
      enabled INTEGER CHECK (enabled IN (0,1)),
      display_name TEXT,
      menu_rank INTEGER,
      show_in_menu_bar INTEGER CHECK (show_in_menu_bar IN (0,1)),
      show_in_charts INTEGER CHECK (show_in_charts IN (0,1)),
      menubar_glyph_window TEXT CHECK (menubar_glyph_window IN ('short','long','both')),
      menubar_number_window TEXT CHECK (menubar_number_window IN ('short','long','both')),
      menubar_glyph_windows TEXT,
      menubar_number_windows TEXT,
      show_plan_in_popover INTEGER CHECK (show_plan_in_popover IN (0,1)),
      updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
    );

    CREATE TABLE IF NOT EXISTS scan_roots (
      id INTEGER PRIMARY KEY,
      kind TEXT NOT NULL CHECK (kind IN (\(acceptedScanRootKindsSQL))),
      root_path TEXT NOT NULL,
      display_name TEXT NOT NULL,
      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0,1)),
      scan_mode TEXT NOT NULL DEFAULT 'incremental' CHECK (scan_mode IN ('incremental', 'full', 'disabled')),
      file_glob TEXT,
      source_db_path TEXT,
      auxiliary_path TEXT,
      stable_source_key TEXT NOT NULL,
      created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      last_scan_started_at TEXT,
      last_scan_finished_at TEXT,
      last_successful_cursor TEXT,
      last_error TEXT,
      UNIQUE(kind, root_path),
      UNIQUE(stable_source_key)
    );

    CREATE TABLE IF NOT EXISTS codex_reset_redemptions (
      account_hash TEXT NOT NULL,
      credit_hash TEXT NOT NULL,
      idempotency_key TEXT NOT NULL CHECK (length(idempotency_key) > 0),
      state TEXT NOT NULL CHECK (state IN ('pending', 'succeeded', 'nothingToReset', 'noCredit')),
      quota_hash TEXT NOT NULL,
      owner TEXT NOT NULL,
      lease_until REAL NOT NULL,
      updated_at REAL NOT NULL,
      PRIMARY KEY (account_hash, credit_hash)
    );

    CREATE INDEX IF NOT EXISTS idx_settings_updated ON settings(updated_at DESC);
    """

    /// 派生数据。全部可由一次全量重扫从会话文件重建，故 schema 版本一变就整体 DROP + CREATE。
    /// 这里包含 source_files / projects / agent_sessions / scan_runs / usage_events /
    /// daily_rollup / session_rollup / model_pricing / model_catalog 及它们的索引。
    /// 注意：agent_sessions 用的是「事件级」之后的最终形状——已删掉下沉到 usage_events 的
    /// source_file_id / model_name / total_cost_usd_micros / worktree_path / session_closed_at 五列。
    public static let derivedTables = """
    CREATE TABLE IF NOT EXISTS source_files (
      id INTEGER PRIMARY KEY,
      scan_root_id INTEGER NOT NULL REFERENCES scan_roots(id) ON DELETE CASCADE,
      relative_path TEXT NOT NULL,
      canonical_path TEXT NOT NULL,
      file_type TEXT NOT NULL CHECK (file_type IN ('jsonl_session', 'sqlite_db')),
      size_bytes INTEGER NOT NULL,
      mtime_ns INTEGER NOT NULL,
      inode INTEGER,
      dev INTEGER,
      content_fingerprint TEXT,
      parser_state TEXT,
      subagent_label TEXT,
      first_seen_run_id INTEGER REFERENCES scan_runs(id) ON DELETE SET NULL,
      last_seen_run_id INTEGER REFERENCES scan_runs(id) ON DELETE SET NULL,
      last_parsed_run_id INTEGER REFERENCES scan_runs(id) ON DELETE SET NULL,
      disappeared_at TEXT,
      parse_status TEXT NOT NULL DEFAULT 'pending' CHECK (parse_status IN ('pending', 'ok', 'partial', 'failed')),
      parse_error TEXT,
      created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      UNIQUE(scan_root_id, relative_path),
      UNIQUE(scan_root_id, canonical_path)
    );

    CREATE TABLE IF NOT EXISTS projects (
      id INTEGER PRIMARY KEY,
      project_key TEXT NOT NULL UNIQUE,
      canonical_path TEXT NOT NULL,
      display_name TEXT NOT NULL,
      first_seen_at TEXT NOT NULL,
      last_seen_at TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS agent_sessions (
      id INTEGER PRIMARY KEY,
      source_kind TEXT NOT NULL,
      source_session_key TEXT NOT NULL,
      scan_root_id INTEGER NOT NULL REFERENCES scan_roots(id) ON DELETE CASCADE,
      project_id INTEGER REFERENCES projects(id) ON DELETE SET NULL,
      provider_id TEXT,
      agent_name TEXT,
      model_provider TEXT,
      cli_version TEXT,
      session_started_at TEXT,
      session_updated_at TEXT,
      cwd_path TEXT,
      title TEXT,
      status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'closed', 'deleted', 'orphaned')),
      message_count INTEGER,
      event_count INTEGER,
      source_revision TEXT NOT NULL,
      first_seen_run_id INTEGER REFERENCES scan_runs(id) ON DELETE SET NULL,
      last_seen_run_id INTEGER REFERENCES scan_runs(id) ON DELETE SET NULL,
      last_indexed_run_id INTEGER REFERENCES scan_runs(id) ON DELETE SET NULL,
      deleted_at TEXT,
      raw_meta_json TEXT,
      root_session_key TEXT,
      subagent_label TEXT,
      UNIQUE(source_kind, source_session_key)
    );

    CREATE TABLE IF NOT EXISTS scan_runs (
      id INTEGER PRIMARY KEY,
      scan_root_id INTEGER REFERENCES scan_roots(id) ON DELETE CASCADE,
      run_kind TEXT NOT NULL CHECK (run_kind IN ('discover', 'incremental', 'full', 'repair')),
      started_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      finished_at TEXT,
      status TEXT NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'ok', 'partial', 'failed')),
      files_seen INTEGER NOT NULL DEFAULT 0,
      files_changed INTEGER NOT NULL DEFAULT 0,
      files_deleted INTEGER NOT NULL DEFAULT 0,
      sessions_added INTEGER NOT NULL DEFAULT 0,
      sessions_updated INTEGER NOT NULL DEFAULT 0,
      sessions_deleted INTEGER NOT NULL DEFAULT 0,
      usage_rows_added INTEGER NOT NULL DEFAULT 0,
      bytes_read INTEGER NOT NULL DEFAULT 0,
      cursor_before TEXT,
      cursor_after TEXT,
      error_summary TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_source_files_active ON source_files(scan_root_id, disappeared_at, mtime_ns, size_bytes);
    CREATE INDEX IF NOT EXISTS idx_source_files_inode ON source_files(scan_root_id, dev, inode) WHERE inode IS NOT NULL;
    CREATE INDEX IF NOT EXISTS idx_sessions_project_updated ON agent_sessions(project_id, session_updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_sessions_provider_updated ON agent_sessions(provider_id, session_updated_at DESC);
    CREATE INDEX IF NOT EXISTS idx_sessions_status_updated ON agent_sessions(status, session_updated_at DESC);

    CREATE TABLE IF NOT EXISTS usage_events (
      id INTEGER PRIMARY KEY,
      session_id INTEGER NOT NULL REFERENCES agent_sessions(id) ON DELETE CASCADE,
      source_file_id INTEGER NOT NULL REFERENCES source_files(id) ON DELETE CASCADE,
      event_seq INTEGER NOT NULL,
      observed_epoch_ms INTEGER NOT NULL,
      model_name TEXT,
      model_canonical TEXT,
      tokens_input INTEGER NOT NULL DEFAULT 0,
      tokens_output INTEGER NOT NULL DEFAULT 0,
      tokens_reasoning INTEGER NOT NULL DEFAULT 0,
      tokens_cache_read INTEGER NOT NULL DEFAULT 0,
      tokens_cache_write_5m INTEGER NOT NULL DEFAULT 0,
      tokens_cache_write_1h INTEGER NOT NULL DEFAULT 0,
      tokens_total INTEGER GENERATED ALWAYS AS (
        tokens_input + tokens_output +
        tokens_cache_read + tokens_cache_write_5m + tokens_cache_write_1h
      ) VIRTUAL,
      cost_usd_micros INTEGER,
      cost_source TEXT NOT NULL CHECK (cost_source IN ('reported', 'computed', 'unknown')),
      -- 原始上报价留底。cost_source != 'reported' 但本列非空 = 这行的上报价没有被
      -- 采信，例如模型级峰谷定价或 custom-pricing 的 ignoreReported 使用了本地价。
      reported_cost_usd_micros INTEGER,
      tokens_reported INTEGER NOT NULL DEFAULT 1 CHECK (tokens_reported IN (0,1)),
      credits_picos INTEGER CHECK (credits_picos IS NULL OR credits_picos >= 0),
      original_credits_picos INTEGER CHECK (original_credits_picos IS NULL OR original_credits_picos >= 0),
      billable INTEGER CHECK (billable IS NULL OR billable IN (0,1)),
      dedupe_key TEXT,
      dedupe_scope_key TEXT,
      source_offset INTEGER NOT NULL,
      is_sidechain INTEGER NOT NULL DEFAULT 0 CHECK (is_sidechain IN (0,1)),
      UNIQUE(source_file_id, event_seq)
    );

    CREATE UNIQUE INDEX IF NOT EXISTS idx_usage_dedupe
      ON usage_events(dedupe_scope_key, dedupe_key)
      WHERE dedupe_scope_key IS NOT NULL AND dedupe_key IS NOT NULL;
    CREATE INDEX IF NOT EXISTS idx_usage_time ON usage_events(observed_epoch_ms);
    CREATE INDEX IF NOT EXISTS idx_usage_session ON usage_events(session_id, observed_epoch_ms);
    CREATE INDEX IF NOT EXISTS idx_usage_model_time ON usage_events(model_canonical, observed_epoch_ms);
    CREATE INDEX IF NOT EXISTS idx_usage_source_file ON usage_events(source_file_id, source_offset DESC);

    CREATE TABLE IF NOT EXISTS daily_rollup (
      usage_date TEXT NOT NULL,
      provider_id TEXT NOT NULL,
      source_kind TEXT NOT NULL,
      project_id INTEGER REFERENCES projects(id) ON DELETE SET NULL,
      model_canonical TEXT NOT NULL,
      sessions_count INTEGER NOT NULL DEFAULT 0,
      events_count INTEGER NOT NULL DEFAULT 0,
      tokens_input INTEGER NOT NULL DEFAULT 0,
      tokens_output INTEGER NOT NULL DEFAULT 0,
      tokens_reasoning INTEGER NOT NULL DEFAULT 0,
      tokens_cache_read INTEGER NOT NULL DEFAULT 0,
      tokens_cache_write_5m INTEGER NOT NULL DEFAULT 0,
      tokens_cache_write_1h INTEGER NOT NULL DEFAULT 0,
      cost_usd_micros INTEGER NOT NULL DEFAULT 0,
      cost_unknown_events INTEGER NOT NULL DEFAULT 0,
      token_unreported_events INTEGER NOT NULL DEFAULT 0,
      credits_picos INTEGER NOT NULL DEFAULT 0,
      credit_events INTEGER NOT NULL DEFAULT 0
    );

    CREATE UNIQUE INDEX IF NOT EXISTS idx_daily_rollup_unique
      ON daily_rollup(usage_date, provider_id, source_kind, coalesce(project_id, -1), model_canonical);
    CREATE INDEX IF NOT EXISTS idx_daily_rollup_date ON daily_rollup(usage_date DESC);
    CREATE INDEX IF NOT EXISTS idx_daily_rollup_model ON daily_rollup(model_canonical, usage_date DESC);

    CREATE TABLE IF NOT EXISTS session_rollup (
      session_id INTEGER PRIMARY KEY REFERENCES agent_sessions(id) ON DELETE CASCADE,
      first_event_epoch_ms INTEGER NOT NULL,
      last_event_epoch_ms INTEGER NOT NULL,
      events_count INTEGER NOT NULL,
      tokens_total INTEGER NOT NULL,
      cost_usd_micros INTEGER NOT NULL,
      -- 与 daily_rollup 对齐：sum() 会静默跳过 cost 为 NULL 的行，
      -- 会话中途换到未定价的模型时，金额会偏低却看起来精确。
      cost_unknown_events INTEGER NOT NULL DEFAULT 0,
      token_unreported_events INTEGER NOT NULL DEFAULT 0,
      credits_picos INTEGER NOT NULL DEFAULT 0,
      credit_events INTEGER NOT NULL DEFAULT 0,
      primary_model TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_session_rollup_last ON session_rollup(last_event_epoch_ms DESC);

    -- 「日 × provider × 主会话」的活跃明细，专给 Electron 的会话数聚合用：
    -- agentTrend 按任意粒度 count(DISTINCT root_session_key)，heatmap 按天
    -- sum(sessions_count)（数学上等于当天 distinct session_id——每个原始会话只属于
    -- 一个主会话键，且在天内只被数一次）。没有这张表时那两个查询只能对 usage_events
    -- 的 date(...,'localtime') 表达式做全表扫描（24 万行实测 700ms+，localtime
    -- 非确定性、无法建索引），同步查询会冻结 Electron 主进程。
    CREATE TABLE IF NOT EXISTS daily_active_sessions (
      usage_date TEXT NOT NULL,
      provider_id TEXT NOT NULL,
      -- source_kind:coalesce(root_session_key, source_session_key)，口径与 sessionRail 一致
      root_session_key TEXT NOT NULL,
      -- 该主会话当天名下的原始会话数（distinct session_id，含子会话）
      sessions_count INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (usage_date, provider_id, root_session_key)
    );

    CREATE TABLE IF NOT EXISTS model_pricing (
      model_key TEXT PRIMARY KEY,
      input_per_mtok_micros INTEGER NOT NULL,
      output_per_mtok_micros INTEGER NOT NULL,
      cache_read_per_mtok_micros INTEGER,
      cache_write_5m_per_mtok_micros INTEGER,
      cache_write_1h_per_mtok_micros INTEGER,
      source TEXT NOT NULL CHECK (source IN ('litellm', 'builtin', 'user')),
      snapshot_version TEXT,
      pricing_fingerprint TEXT NOT NULL
    );

    -- 供应商官方模型目录只负责展示名，不改写 usage_events.model_name / model_canonical：
    -- 原始身份仍可审计，目录更新也不会改变历史聚合键。
    CREATE TABLE IF NOT EXISTS model_catalog (
      provider_id TEXT NOT NULL,
      model_canonical TEXT NOT NULL,
      source_model_id TEXT NOT NULL,
      display_name TEXT NOT NULL,
      catalog_source TEXT NOT NULL,
      is_enabled INTEGER CHECK (is_enabled IS NULL OR is_enabled IN (0,1)),
      fetched_epoch_ms INTEGER NOT NULL,
      PRIMARY KEY (provider_id, model_canonical)
    );

    CREATE INDEX IF NOT EXISTS idx_model_catalog_display_name
      ON model_catalog(display_name COLLATE NOCASE);
    """

    /// 重建派生表后，把 scan_roots 上的扫描状态清回「从未扫描过」。
    /// last_successful_cursor 是关键：OpenCode 的 changedSessions(after:) 用它做
    /// `time_updated > cursor` 的增量过滤——若 usage_events 被清空而游标还在，适配器会因
    /// 「游标之后无变化」返回空集，被清掉的 OpenCode 事件永不重建（Phase 1 Task 15 的教训）。
    /// 另外三列（started/finished/last_error）是扫描进度与错误的展示状态，一并清掉，
    /// 让 scan_roots 诚实地反映「派生数据已清空、尚未重扫」。
    /// TokenMeterDatabaseMigrator 的重建与 LocalAgentScanner.fullRescan 都执行这一段常量，
    /// 清同样的列——共用一份 SQL，故两处不会漂移。
    public static let resetScanState = """
    UPDATE scan_roots SET
      last_successful_cursor = NULL,
      last_scan_started_at = NULL,
      last_scan_finished_at = NULL,
      last_error = NULL
    """
}
