import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, describe, expect, it } from 'vitest';

import { groupWorktrees } from '../shared/worktree.js';
import { ProjectsRepository } from './projectsRepository.js';

// 固定"当前时间"取正午，避免日期边界歧义（与 overviewRepository.test 同法）。
const NOW = Date.parse('2026-07-10T12:00:00+08:00');

function createDb() {
  const db = new Database(':memory:');
  db.exec(`
    CREATE TABLE projects (
      id INTEGER PRIMARY KEY, canonical_path TEXT NOT NULL, display_name TEXT NOT NULL
    );
    CREATE TABLE daily_rollup (
      usage_date TEXT NOT NULL, provider_id TEXT NOT NULL, source_kind TEXT NOT NULL,
      project_id INTEGER, model_canonical TEXT NOT NULL,
      sessions_count INTEGER NOT NULL DEFAULT 0, events_count INTEGER NOT NULL DEFAULT 0,
      tokens_input INTEGER NOT NULL DEFAULT 0, tokens_output INTEGER NOT NULL DEFAULT 0,
      tokens_reasoning INTEGER NOT NULL DEFAULT 0, tokens_cache_read INTEGER NOT NULL DEFAULT 0,
      tokens_cache_write_5m INTEGER NOT NULL DEFAULT 0, tokens_cache_write_1h INTEGER NOT NULL DEFAULT 0,
      cost_usd_micros INTEGER NOT NULL DEFAULT 0, cost_unknown_events INTEGER NOT NULL DEFAULT 0,
      token_unreported_events INTEGER NOT NULL DEFAULT 0,
      credits_picos INTEGER NOT NULL DEFAULT 0,
      credit_events INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE agent_sessions (
      id INTEGER PRIMARY KEY, source_kind TEXT NOT NULL, source_session_key TEXT NOT NULL,
      project_id INTEGER, provider_id TEXT, root_session_key TEXT,
      status TEXT NOT NULL DEFAULT 'active'
    );
    CREATE TABLE usage_events (
      session_id INTEGER NOT NULL, observed_epoch_ms INTEGER NOT NULL, model_canonical TEXT NOT NULL,
      tokens_input INTEGER DEFAULT 0, tokens_output INTEGER DEFAULT 0,
      tokens_cache_read INTEGER DEFAULT 0, tokens_cache_write_5m INTEGER DEFAULT 0, tokens_cache_write_1h INTEGER DEFAULT 0,
      cost_source TEXT DEFAULT 'reported', tokens_reported INTEGER DEFAULT 1, credits_picos INTEGER,
      cost_usd_micros INTEGER DEFAULT 0
    );
    CREATE TABLE session_rollup (
      session_id INTEGER PRIMARY KEY,
      first_event_epoch_ms INTEGER NOT NULL DEFAULT 0, last_event_epoch_ms INTEGER NOT NULL DEFAULT 0,
      events_count INTEGER NOT NULL DEFAULT 0, tokens_total INTEGER NOT NULL DEFAULT 0,
      cost_usd_micros INTEGER NOT NULL DEFAULT 0, cost_unknown_events INTEGER NOT NULL DEFAULT 0,
      token_unreported_events INTEGER NOT NULL DEFAULT 0,
      credits_picos INTEGER NOT NULL DEFAULT 0,
      credit_events INTEGER NOT NULL DEFAULT 0,
      primary_model TEXT
    );

    INSERT INTO projects(id, canonical_path, display_name) VALUES
      (1, '/Users/x/dev/big-project', 'big-project'),
      (2, '/Users/x/dev/small-project', 'small-project'),
      (3, '/Users/x/dev/empty-project', 'empty-project');

    INSERT INTO daily_rollup(usage_date, provider_id, source_kind, project_id, model_canonical,
      tokens_input, cost_usd_micros, cost_unknown_events) VALUES
      ('2026-07-09', 'claude-code', 'claude_jsonl', 1, 'claude-fable-5', 1000, 900000, 2),
      ('2026-07-10', 'codex', 'codex_jsonl', 1, 'gpt-5', 500, 300000, 0),
      ('2026-06-01', 'claude-code', 'claude_jsonl', 1, 'claude-fable-5', 200, 100000, 0),
      ('2026-07-10', 'claude-code', 'claude_jsonl', 2, 'claude-fable-5', 50, 40000, 0);

    INSERT INTO agent_sessions(id, source_kind, source_session_key, project_id, provider_id, root_session_key) VALUES
      (1, 'claude_jsonl', 's1', 1, 'claude-code', NULL),
      (2, 'codex_jsonl', 's2', 1, 'codex', NULL),
      (3, 'codex_jsonl', 's3', 1, 'codex', 's2'),     -- 子会话：不计入主会话数、计入子代理数
      (4, 'claude_jsonl', 's4', 2, 'claude-code', NULL);
    INSERT INTO session_rollup(session_id) VALUES (1), (2), (3), (4);
  `);
  return db;
}

describe('ProjectsRepository', () => {
  const openedDbs: Database.Database[] = [];

  afterEach(() => {
    for (const db of openedDbs.splice(0)) db.close();
  });

  function openRepo() {
    const db = createDb();
    openedDbs.push(db);
    return new ProjectsRepository(db, () => NOW);
  }

  it('lists projects ordered by total cost with redacted paths, main-session counts, and a 14-day spark', () => {
    const cards = openRepo().list();

    expect(cards.map((c) => c.displayName)).toEqual(['big-project', 'small-project']); // 空项目不出现
    const big = cards[0];
    expect(big.pathLabel).toBe('~/dev/big-project');
    expect(big.costUsdMicros).toBe(1_300_000);       // 三日合计
    expect(big.costUnknownEvents).toBe(2);
    expect(big.tokensTotal).toBe(1700);
    expect(big.sessionsCount).toBe(2);               // 子会话 s3 不计
    expect(big.spark).toHaveLength(14);
    expect(big.spark[13]).toBe(300000);              // 今天（07-10）
    expect(big.spark[12]).toBe(900000);              // 昨天（07-09）
    expect(big.spark[0]).toBe(0);                    // 14 天窗口外的 06-01 不进 spark
    expect(big.lastActiveDate).toBe('2026-07-10');
  });

  it('detail aggregates totals, active days, daily cost with zero-fill, and model/agent splits', () => {
    const detail = openRepo().detail(1)!;

    expect(detail.displayName).toBe('big-project');
    expect(detail.pathLabel).toBe('~/dev/big-project');
    expect(detail.sessionsCount).toBe(2);
    expect(detail.activeDays).toBe(3);                 // 06-01 / 07-09 / 07-10
    expect(detail.lastActiveDate).toBe('2026-07-10');
    expect(detail.costUsdMicros).toBe(1_300_000);
    expect(detail.dailyCost).toHaveLength(14);
    expect(detail.dailyCost[13]).toEqual({ date: '2026-07-10', costUsdMicros: 300000 });
    expect(detail.dailyCost[0].costUsdMicros).toBe(0);
    expect(detail.models.map((m) => m.model)).toEqual(['claude-fable-5', 'gpt-5']);   // token 降序
    expect(detail.agents.map((a) => a.providerId)).toEqual(['claude-code', 'codex']);
  });

  it('applies date and Agent filters consistently to totals and merged detail', () => {
    const repo = openRepo();
    const filter = { dateFrom: '2026-07-10', dateTo: '2026-07-10', providerId: 'codex' };
    const rows = repo.list(filter);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ id: 1, tokensTotal: 500, costUsdMicros: 300000, lastActiveDate: '2026-07-10' });
    expect(repo.detail(1, filter, [2])?.dailyCost.at(-1)).toEqual({ date: '2026-07-10', costUsdMicros: 300000 });
    expect(repo.detail(1, { dateFrom: '2026-07-10', dateTo: '2026-07-10' }, [2])?.tokensTotal).toBe(550);
  });

  it('retains minute precision and unreported readings in the underlying events', () => {
    const db = createDb();
    openedDbs.push(db);
    const start = Date.parse('2026-07-10T12:20:00');
    db.prepare("INSERT INTO usage_events(session_id, observed_epoch_ms, model_canonical, tokens_input, cost_source, tokens_reported) VALUES (2, ?, 'gpt-5', ?, 'unknown', ?)").run(start - 1, 200, 1);
    db.prepare("INSERT INTO usage_events(session_id, observed_epoch_ms, model_canonical, tokens_input, cost_source, tokens_reported) VALUES (2, ?, 'gpt-5', ?, 'unknown', ?)").run(start, 30, 1);
    db.prepare("INSERT INTO usage_events(session_id, observed_epoch_ms, model_canonical, tokens_input, cost_source, tokens_reported) VALUES (2, ?, 'gpt-5', ?, 'unknown', ?)").run(start + 100, 0, 0);
    const repo = new ProjectsRepository(db, () => start);
    expect(repo.list({ fromEpochMs: start, toEpochMs: start + 100 })[0]).toMatchObject({
      tokensTotal: 30, tokenUnreportedEvents: 1, costUnknownEvents: 2,
    });
  });

  it('detects .git files and directories, grouping Git subfolders without changing unrelated folders', () => {
    const root = mkdtempSync(join(tmpdir(), 'tokenmeter-git-roots-'));
    try {
      const repository = join(root, 'token-meter');
      const child = join(repository, 'Electron');
      const worktree = join(repository, '.claude', 'worktrees', 'redesign');
      const ordinary = join(root, 'notes');
      mkdirSync(join(repository, '.git'), { recursive: true });
      mkdirSync(child);
      mkdirSync(worktree, { recursive: true });
      mkdirSync(ordinary);
      writeFileSync(join(worktree, '.git'), 'gitdir: ignored');
      const db = createDb();
      openedDbs.push(db);
      const pathFor = db.prepare('UPDATE projects SET canonical_path = ? WHERE id = ?');
      pathFor.run(child, 1);
      pathFor.run(worktree, 2);
      pathFor.run(ordinary, 3);
      db.prepare(`INSERT INTO daily_rollup(usage_date, provider_id, source_kind, project_id, model_canonical, tokens_input)
        VALUES ('2026-07-10', 'codex', 'codex_jsonl', 3, 'gpt-5', 75)`).run();
      const rows = new ProjectsRepository(db, () => NOW).list();
      expect(rows.find(({ id }) => id === 1)).toMatchObject({ isGitRepo: true, gitRootPath: repository });
      expect(rows.find(({ id }) => id === 2)).toMatchObject({ isGitRepo: true, gitRootPath: repository });
      expect(rows.find(({ id }) => id === 3)).toMatchObject({ isGitRepo: false, tokensTotal: 75 });
      expect(groupWorktrees(rows).get(repository)?.map(({ id }) => id)).toEqual([1, 2]);
      expect(groupWorktrees(rows).get(ordinary)?.map(({ id }) => id)).toEqual([3]);
      pathFor.run(join(worktree, 'child'), 1);
      pathFor.run(join(ordinary, 'nested'), 2);
      writeFileSync(join(ordinary, '.git'), 'gitdir: ignored');
      expect(new ProjectsRepository(db, () => NOW).list().find(({ id }) => id === 2))
        .toMatchObject({ isGitRepo: true, gitRootPath: ordinary });
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  it('detail returns null for an unknown project', () => {
    expect(openRepo().detail(999)).toBeNull();
  });
});
