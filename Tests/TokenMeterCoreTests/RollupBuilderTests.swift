import XCTest
@testable import TokenMeterCore

final class RollupBuilderTests: XCTestCase {
    func testIncrementalEqualsFullAfterSubagentReparentingAndEventChanges() throws {
        let database = try makeDatabase()
        let builder = RollupBuilder(database: database)
        try database.execute("""
            INSERT INTO agent_sessions (id, source_kind, source_session_key, root_session_key, scan_root_id, project_id, provider_id, source_revision)
            VALUES (2, 'claude_jsonl', 'child', 's1', 1, 1, 'claude-code', 'r'),
                   (3, 'claude_jsonl', 'grandchild', 'child', 1, 1, 'claude-code', 'r');
            """)
        try insertEvent(database, seq: 1, iso: "2026-07-08T15:30:00Z", model: "known", input: 10, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T16:30:00Z", model: "unknown", input: 20, cost: nil)
        try insertEvent(database, seq: 3, iso: "2026-07-09T16:30:00Z", model: "unknown", input: 30, cost: nil)
        try insertEvent(database, seq: 4, iso: "2026-07-06T10:00:00Z", model: "known", input: 40, cost: 400)
        try database.execute("""
            UPDATE usage_events SET session_id = 2 WHERE event_seq = 2;
            UPDATE usage_events SET session_id = 3 WHERE event_seq = 3;
            """)
        let writer = UsageEventWriter(database: database, costCalculator: CostCalculator(canonicalModels: [:]))
        try writer.flattenRootSessionKeys()
        try builder.rebuildAll()

        try database.execute("""
            UPDATE agent_sessions SET root_session_key = NULL WHERE id = 2;
            UPDATE agent_sessions SET root_session_key = 'child' WHERE id = 3;
            UPDATE usage_events SET observed_epoch_ms = observed_epoch_ms + 86400000, tokens_input = 50 WHERE event_seq = 2;
            DELETE FROM usage_events WHERE event_seq = 1;
            CREATE TEMP TRIGGER keep_unrelated_date BEFORE DELETE ON daily_rollup
            WHEN old.usage_date = '2026-07-06' BEGIN SELECT RAISE(ABORT, 'unrelated date'); END;
            """)
        let changes = try builder.rebuildPending(forceFull: false, flatten: writer.flattenRootSessionKeys)
        XCTAssertEqual(changes.sessionIds, [1, 2, 3])
        XCTAssertEqual(changes.usageDates, ["2026-07-08", "2026-07-09", "2026-07-10"])
        XCTAssertFalse(changes.requiresFullRollup)
        try builder.rebuildIncremental(sessionIds: changes.sessionIds, usageDates: changes.usageDates)

        let sessionSQL = "SELECT * FROM session_rollup ORDER BY session_id"
        let dailySQL = "SELECT * FROM daily_rollup ORDER BY usage_date, provider_id, source_kind, project_id, model_canonical"
        let activitySQL = "SELECT * FROM daily_active_sessions ORDER BY usage_date, provider_id, root_session_key"
        let queries = [sessionSQL, dailySQL, activitySQL]
        let incremental = try queries.map { try database.query($0) }
        XCTAssertEqual(incremental[2].last?.string("root_session_key"), "claude_jsonl:child")
        XCTAssertEqual(incremental[2].last?.int("sessions_count"), 2)
        XCTAssertEqual(incremental[1].last?.int("cost_unknown_events"), 2)
        try database.execute("DROP TRIGGER keep_unrelated_date")
        try builder.rebuildAll()
        XCTAssertEqual(try queries.map { try database.query($0) }, incremental)
    }

    override func setUp() {
        super.setUp()
        // 不设 TZ 的话，UTC 环境下 UTC 日期与本地日期相同，
        // testUsesLocalDateNotUTCDate 会绿着，而 bug 还在。
        setenv("TZ", "Asia/Shanghai", 1)
        tzset()
    }

    override func tearDown() {
        unsetenv("TZ")
        tzset()
        super.tearDown()
    }

    private func makeDatabase() throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: ":memory:")
        try TokenMeterDatabaseMigrator.migrate(database)
        try database.execute("INSERT INTO scan_roots(id, kind, root_path, display_name, stable_source_key) VALUES (1,'claude_jsonl','/tmp/c','C','c')")
        try database.execute("INSERT INTO source_files(id, scan_root_id, relative_path, canonical_path, file_type, size_bytes, mtime_ns) VALUES (1,1,'a.jsonl','/tmp/c/a.jsonl','jsonl_session',1,1)")
        try database.execute("INSERT INTO projects(id, project_key, canonical_path, display_name, first_seen_at, last_seen_at) VALUES (1,'/repo','/repo','repo','x','x')")
        try database.execute("INSERT INTO agent_sessions(id, source_kind, source_session_key, scan_root_id, project_id, provider_id, source_revision) VALUES (1,'claude_jsonl','s1',1,1,'claude-code','r')")
        return database
    }

    private func insertEvent(_ database: SQLiteDatabase, seq: Int, iso: String, model: String, input: Int64, cost: Int64?) throws {
        let ms = Int64(ISO8601DateFormatter().date(from: iso)!.timeIntervalSince1970 * 1000)
        try database.execute(
            """
            INSERT INTO usage_events(session_id, source_file_id, event_seq, observed_epoch_ms, model_canonical,
                                     tokens_input, cost_usd_micros, cost_source, source_offset)
            VALUES (1, 1, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.int(Int64(seq)), .int(ms), .text(model), .int(input),
             cost.map { SQLiteValue.int($0) } ?? .null, .text(cost == nil ? "unknown" : "computed"), .int(Int64(seq))]
        )
    }

    func testSqliteHonoursTheTZEnvironmentVariable() throws {
        // 先证明工具本身能测出这个 bug，否则下面的测试是自欺
        let database = try SQLiteDatabase(path: ":memory:")
        let row = try database.query("SELECT date(1783528200, 'unixepoch', 'localtime') AS d")[0]
        XCTAssertEqual(row.string("d"), "2026-07-09", "setUp 里的 TZ=Asia/Shanghai 没有生效")
    }

    func testUsesLocalDateNotUTCDate() throws {
        let database = try makeDatabase()
        // UTC 2026-07-08T16:30:00Z 在东八区是 2026-07-09 00:30
        try insertEvent(database, seq: 1, iso: "2026-07-08T16:30:00Z", model: "m", input: 10, cost: 100)

        try RollupBuilder(database: database).rebuildAll()

        let rows = try database.query("SELECT usage_date FROM daily_rollup")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].string("usage_date"), "2026-07-09",
                       "旧实现的 substr(observed_at,1,10) 会给出 2026-07-08")
    }

    func testSplitsCrossDaySessionAcrossDays() throws {
        let database = try makeDatabase()
        try insertEvent(database, seq: 1, iso: "2026-07-07T05:00:00Z", model: "m", input: 10, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T05:00:00Z", model: "m", input: 20, cost: 200)

        try RollupBuilder(database: database).rebuildAll()

        let rows = try database.query("SELECT usage_date, tokens_input FROM daily_rollup ORDER BY usage_date")
        XCTAssertEqual(rows.count, 2, "跨天会话不能全部记在最后一天")
        XCTAssertEqual(rows[0].int("tokens_input"), 10)
        XCTAssertEqual(rows[1].int("tokens_input"), 20)
    }

    func testSplitsByModelWithinOneDay() throws {
        let database = try makeDatabase()
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "claude-fable-5", input: 10, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "claude-opus-4-8", input: 20, cost: 200)

        try RollupBuilder(database: database).rebuildAll()

        let rows = try database.query("SELECT model_canonical, tokens_input FROM daily_rollup ORDER BY model_canonical")
        XCTAssertEqual(rows.count, 2, "会话内换模型必须各归各的")
        XCTAssertEqual(rows[0].string("model_canonical"), "claude-fable-5")
        XCTAssertEqual(rows[1].string("model_canonical"), "claude-opus-4-8")
    }

    func testDailyRollupCountsUnknownCostEvents() throws {
        let database = try makeDatabase()
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "m", input: 10, cost: nil)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "m", input: 20, cost: 200)

        try RollupBuilder(database: database).rebuildAll()

        let row = try database.query("SELECT cost_usd_micros, cost_unknown_events FROM daily_rollup")[0]
        XCTAssertEqual(row.int("cost_usd_micros"), 200, "未知成本按 NULL 处理，不静默累加为 0")
        XCTAssertEqual(row.int("cost_unknown_events"), 1)
    }

    func testRollupsPreserveMissingTokenAndProviderCreditsFacts() throws {
        let database = try makeDatabase()
        let ms = Int64(ISO8601DateFormatter().date(from: "2026-07-08T05:00:00Z")!.timeIntervalSince1970 * 1000)
        try database.execute(
            """
            INSERT INTO usage_events(
                session_id, source_file_id, event_seq, observed_epoch_ms, model_canonical,
                tokens_reported, credits_picos, cost_source, source_offset
            ) VALUES (1, 1, 1, ?, 'qwen3-coder', 0, 250000000000, 'unknown', 1)
            """,
            [.int(ms)]
        )

        try RollupBuilder(database: database).rebuildAll()

        let daily = try XCTUnwrap(database.query(
            "SELECT token_unreported_events, credits_picos, credit_events, cost_unknown_events FROM daily_rollup"
        ).first)
        XCTAssertEqual(daily.int("token_unreported_events"), 1)
        XCTAssertEqual(daily.int("credits_picos"), 250_000_000_000)
        XCTAssertEqual(daily.int("credit_events"), 1)
        XCTAssertEqual(daily.int("cost_unknown_events"), 0)

        let session = try XCTUnwrap(database.query(
            "SELECT token_unreported_events, credits_picos, credit_events, cost_unknown_events FROM session_rollup"
        ).first)
        XCTAssertEqual(session.int("token_unreported_events"), 1)
        XCTAssertEqual(session.int("credits_picos"), 250_000_000_000)
        XCTAssertEqual(session.int("credit_events"), 1)
        XCTAssertEqual(session.int("cost_unknown_events"), 0)
    }

    func testBuildsSessionRollupWithPrimaryModel() throws {
        let database = try makeDatabase()
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "claude-fable-5", input: 1000, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "claude-opus-4-8", input: 10, cost: 200)

        try RollupBuilder(database: database).rebuildAll()

        let row = try database.query("SELECT events_count, tokens_total, cost_usd_micros, primary_model, first_event_epoch_ms, last_event_epoch_ms FROM session_rollup")[0]
        XCTAssertEqual(row.int("events_count"), 2)
        XCTAssertEqual(row.int("tokens_total"), 1010)
        XCTAssertEqual(row.int("cost_usd_micros"), 300)
        XCTAssertEqual(row.string("primary_model"), "claude-fable-5", "token 最多的模型")
        XCTAssertLessThan(row.int("first_event_epoch_ms")!, row.int("last_event_epoch_ms")!)
    }

    func testSessionRollupCountsUnknownCostEvents() throws {
        let database = try makeDatabase()
        // 会话中途换到未定价的模型。sum() 静默跳过 NULL 行，
        // 金额会偏低却看起来精确——这比缺失更有害，UI 必须能察觉。
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "claude-fable-5", input: 1000, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "unlisted-model", input: 500, cost: nil)

        try RollupBuilder(database: database).rebuildAll()

        let row = try database.query("SELECT cost_usd_micros, cost_unknown_events FROM session_rollup")[0]
        XCTAssertEqual(row.int("cost_usd_micros"), 100, "只累加已知成本")
        XCTAssertEqual(row.int("cost_unknown_events"), 1, "但必须记下有 1 条未计入")
    }

    func testRebuildIsIdempotent() throws {
        let database = try makeDatabase()
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "m", input: 10, cost: 100)

        let builder = RollupBuilder(database: database)
        try builder.rebuildAll()
        try builder.rebuildAll()

        XCTAssertEqual(try database.query("SELECT count(*) AS n FROM daily_rollup")[0].int("n"), 1)
        XCTAssertEqual(try database.query("SELECT count(*) AS n FROM session_rollup")[0].int("n"), 1)
    }

    func testExcludesDeletedSessions() throws {
        let database = try makeDatabase()
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "m", input: 10, cost: 100)
        try database.execute("UPDATE agent_sessions SET status = 'deleted' WHERE id = 1")

        try RollupBuilder(database: database).rebuildAll()

        XCTAssertEqual(try database.query("SELECT count(*) AS n FROM daily_rollup")[0].int("n"), 0)
    }

    func testSessionsCountIsDistinctNotEventCount() throws {
        let database = try makeDatabase()
        // 同一个 session，同一天，同一模型，三条事件 → sessions_count 必须是 1
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "m", input: 10, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "m", input: 20, cost: 200)
        try insertEvent(database, seq: 3, iso: "2026-07-08T07:00:00Z", model: "m", input: 30, cost: 300)

        try RollupBuilder(database: database).rebuildAll()

        let row = try database.query("SELECT sessions_count, events_count FROM daily_rollup")[0]
        XCTAssertEqual(row.int("sessions_count"), 1, "count(DISTINCT session_id)，不是 count(*)")
        XCTAssertEqual(row.int("events_count"), 3)
    }

    func testSessionsCountIsNotSummableAcrossModelGroups() throws {
        let database = try makeDatabase()
        // 一个 session，一天内用了两个模型 → 两行，每行 sessions_count = 1。
        // 对这一列求和会得到 2，而实际只有 1 个会话。总会话数必须走 session_rollup。
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "claude-fable-5", input: 10, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "claude-opus-4-8", input: 20, cost: 200)

        try RollupBuilder(database: database).rebuildAll()

        let rows = try database.query("SELECT sessions_count FROM daily_rollup")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.compactMap { $0.int("sessions_count") }.reduce(0, +), 2,
                       "跨模型分组求和会得到 2，但实际只有 1 个会话——这正是不可加的原因")

        XCTAssertEqual(try database.query("SELECT count(*) AS n FROM session_rollup")[0].int("n"), 1,
                       "总会话数必须从 session_rollup 取")
    }

    func testDailyActiveSessionsFoldsSubSessionsIntoRootKey() throws {
        let database = try makeDatabase()
        // 子会话(id=2) root_session_key 指向主会话 s1：两个 session_id 折进同一主会话键。
        try database.execute(
            """
            INSERT INTO agent_sessions(id, source_kind, source_session_key, scan_root_id, project_id, provider_id, source_revision, root_session_key)
            VALUES (2, 'claude_jsonl', 's2', 1, 1, 'claude-code', 'r', 's1')
            """
        )
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "m", input: 10, cost: 100)
        try database.execute(
            """
            INSERT INTO usage_events(session_id, source_file_id, event_seq, observed_epoch_ms, model_canonical,
                                     tokens_input, cost_usd_micros, cost_source, source_offset)
            VALUES (2, 1, 2, ?, 'm', 5, 50, 'computed', 2)
            """,
            [.int(Int64(ISO8601DateFormatter().date(from: "2026-07-08T06:00:00Z")!.timeIntervalSince1970 * 1000))]
        )

        try RollupBuilder(database: database).rebuildAll()

        let rows = try database.query(
            "SELECT usage_date, provider_id, root_session_key, sessions_count FROM daily_active_sessions"
        )
        XCTAssertEqual(rows.count, 1, "主会话与其子会话必须折成一行")
        XCTAssertEqual(rows[0].string("root_session_key"), "claude_jsonl:s1")
        XCTAssertEqual(rows[0].int("sessions_count"), 2, "名下原始会话数含子会话（heatmap 求和口径）")
        XCTAssertEqual(rows[0].string("usage_date"), "2026-07-08", "东八区本地日期")
    }

    func testDailyActiveSessionsSplitsAcrossDaysAndProviders() throws {
        let database = try makeDatabase()
        // 同一主会话跨两天 → 两行（distinct 会话数不可跨天求和正是这张表存在的原因）。
        try insertEvent(database, seq: 1, iso: "2026-07-07T05:00:00Z", model: "m", input: 10, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T05:00:00Z", model: "m", input: 20, cost: 200)

        try RollupBuilder(database: database).rebuildAll()

        let rows = try database.query("SELECT usage_date FROM daily_active_sessions ORDER BY usage_date")
        XCTAssertEqual(rows.compactMap { $0.string("usage_date") }, ["2026-07-07", "2026-07-08"])
    }

    func testPrimaryModelBreaksTiesByNameForDeterminism() throws {
        let database = try makeDatabase()
        // 两个模型 token 完全相同。没有名字决胜，胜者取决于 SQLite 的行序，
        // 那不是契约的一部分。
        try insertEvent(database, seq: 1, iso: "2026-07-08T05:00:00Z", model: "zzz-model", input: 100, cost: 100)
        try insertEvent(database, seq: 2, iso: "2026-07-08T06:00:00Z", model: "aaa-model", input: 100, cost: 100)

        try RollupBuilder(database: database).rebuildAll()

        let row = try database.query("SELECT primary_model FROM session_rollup")[0]
        XCTAssertEqual(row.string("primary_model"), "aaa-model", "并列时取名字字典序最小者")
    }
}
