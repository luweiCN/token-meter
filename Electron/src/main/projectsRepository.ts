import type Database from 'better-sqlite3';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, isAbsolute, join, normalize } from 'node:path';
import { nextLocalDay, type UsageFilter } from '../shared/usageFilter.js';
import { mainWorktreePath } from '../shared/worktree.js';

/// 项目卡片一枚（OpenDesign 稿 view-projects）。成本/token 从 daily_rollup
/// 按 project_id 聚合；会话数是主会话口径（与会话页一致）。
export interface ProjectCard {
  id: number;
  displayName: string;
  /// 已脱敏：~ 开头的相对家目录路径。
  pathLabel: string;
  isGitRepo: boolean;
  /// 使用与 pathLabel 相同的脱敏规则。
  gitRootPath?: string;
  sessionsCount: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokensTotal: number;
  tokenUnreportedEvents: number;
  /// 近 14 天每日花费（USD micros），从今天-13 到今天按日对齐，缺日补 0。
  spark: number[];
  lastActiveDate: string | null;
}

export interface ProjectDetail {
  id: number;
  displayName: string;
  pathLabel: string;
  sessionsCount: number;
  /// 有用量的天数（distinct usage_date）与最近活跃日。
  activeDays: number;
  lastActiveDate: string | null;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokensTotal: number;
  tokenUnreportedEvents: number;
  /// 近 14 天 [date, costUsdMicros]，含补零。
  dailyCost: Array<{ date: string; costUsdMicros: number }>;
  models: Array<{ model: string; tokens: number; tokenUnreportedEvents: number; costUsdMicros: number }>;
  agents: Array<{
    providerId: string;
    tokens: number;
    tokenUnreportedEvents: number;
    costUsdMicros: number;
    creditsPicos: string;
    creditEvents: number;
  }>;
}

const SPARK_DAYS = 14;

function gitRoot(path: string, cache: Map<string, string | undefined>): string | undefined {
  const absolute = path.startsWith('~/') ? join(homedir(), path.slice(2)) : path;
  if (!isAbsolute(absolute)) return undefined;
  let candidate = normalize(absolute);
  const checked: string[] = [];
  while (!cache.has(candidate)) {
    checked.push(candidate);
    if (existsSync(join(candidate, '.git'))) {
      cache.set(candidate, candidate);
      break;
    }
    const parent = dirname(candidate);
    if (parent === candidate) break;
    candidate = parent;
  }
  const root = cache.get(candidate);
  for (const directory of checked) cache.set(directory, root);
  return root;
}

function scope(filter: UsageFilter) {
  const precise = filter.fromEpochMs !== undefined || filter.toEpochMs !== undefined;
  const from = filter.fromEpochMs ?? (filter.dateFrom ? Date.parse(filter.dateFrom + 'T00:00:00') : null);
  const end = filter.toEpochMs !== undefined ? filter.toEpochMs + 1 : filter.dateTo ? nextLocalDay(filter.dateTo) : null;
  if (precise) return {
    from, end,
    sql: `SELECT s.project_id, s.provider_id, e.model_canonical,
                 date(e.observed_epoch_ms / 1000, 'unixepoch', 'localtime') AS usage_date,
                 e.tokens_input, e.tokens_output, e.tokens_cache_read, e.tokens_cache_write_5m, e.tokens_cache_write_1h,
                 e.cost_usd_micros, (e.cost_source = 'unknown' AND (e.tokens_reported != 0 OR e.credits_picos IS NULL)) AS cost_unknown_events,
                 (e.tokens_reported = 0) AS token_unreported_events, e.credits_picos,
                 (e.credits_picos IS NOT NULL) AS credit_events
          FROM usage_events e JOIN agent_sessions s ON s.id = e.session_id
          WHERE s.status != 'deleted' AND (? IS NULL OR e.observed_epoch_ms >= ?)
            AND (? IS NULL OR e.observed_epoch_ms < ?) AND (? IS NULL OR s.provider_id = ?)`,
    params: [from, from, end, end, filter.providerId ?? null, filter.providerId ?? null],
  };
  const params = [filter.dateFrom ?? null, filter.dateTo ?? null, filter.providerId ?? null];
  return { from, end,
    sql: `SELECT * FROM daily_rollup WHERE (? IS NULL OR usage_date >= ?)
          AND (? IS NULL OR usage_date <= ?) AND (? IS NULL OR provider_id = ?)`,
    params: params.flatMap((value) => [value, value]),
  };
}

export class ProjectsRepository {
  constructor(
    private readonly db: Database.Database,
    private readonly now: () => number = Date.now
  ) {}

  list(filter: UsageFilter = {}): ProjectCard[] {
    const usage = scope(filter);
    const totals = this.db
      .prepare(
        `SELECT p.id AS id,
                p.display_name AS displayName,
                p.canonical_path AS canonicalPath,
                coalesce(sum(d.cost_usd_micros), 0) AS costUsdMicros,
                coalesce(sum(d.cost_unknown_events), 0) AS costUnknownEvents,
                coalesce(sum(d.tokens_input + d.tokens_output + d.tokens_cache_read
                             + d.tokens_cache_write_5m + d.tokens_cache_write_1h), 0) AS tokensTotal,
                coalesce(sum(d.token_unreported_events), 0) AS tokenUnreportedEvents,
                max(d.usage_date) AS lastActiveDate
         FROM projects p
         JOIN (${usage.sql}) d ON d.project_id = p.id
         WHERE (? IS NULL OR instr(lower(p.display_name || p.canonical_path), lower(?)) > 0)
         GROUP BY p.id
         ORDER BY costUsdMicros DESC, tokensTotal DESC`
      )
      .all(...usage.params, filter.search || null, filter.search || null) as Array<Omit<ProjectCard, 'pathLabel' | 'sessionsCount' | 'spark' | 'isGitRepo' | 'gitRootPath'> & { canonicalPath: string }>;

    const sessionCounts = new Map(
      (this.db
        .prepare(
          `SELECT s.project_id AS pid, count(*) AS n
           FROM agent_sessions s
           JOIN session_rollup sr ON sr.session_id = s.id
           WHERE s.status != 'deleted' AND s.root_session_key IS NULL AND s.project_id IS NOT NULL
             AND (? IS NULL OR s.provider_id = ?) AND (? IS NULL OR sr.last_event_epoch_ms >= ?)
             AND (? IS NULL OR sr.first_event_epoch_ms < ?)
           GROUP BY s.project_id`
        )
        .all(filter.providerId ?? null, filter.providerId ?? null, usage.from, usage.from, usage.end, usage.end) as Array<{ pid: number; n: number }>).map((r) => [r.pid, r.n])
    );

    const dates = this.lastDates(SPARK_DAYS, filter.dateTo);
    const from = dates[0];
    const sparkRows = this.db
      .prepare(
        `SELECT project_id AS pid, usage_date AS date, sum(cost_usd_micros) AS cost
         FROM (${usage.sql})
         WHERE usage_date >= ? AND project_id IS NOT NULL
         GROUP BY project_id, usage_date`
      )
      .all(...usage.params, from) as Array<{ pid: number; date: string; cost: number }>;
    const sparkByProject = new Map<number, Map<string, number>>();
    for (const row of sparkRows) {
      let inner = sparkByProject.get(row.pid);
      if (!inner) {
        inner = new Map();
        sparkByProject.set(row.pid, inner);
      }
      inner.set(row.date, row.cost);
    }

    const roots = new Map<string, string | undefined>();
    return totals.map(({ canonicalPath, ...rest }) => {
      const worktreeRoot = mainWorktreePath(canonicalPath);
      const root = (worktreeRoot && gitRoot(worktreeRoot, roots)) || gitRoot(canonicalPath, roots);
      return {
        ...rest,
        pathLabel: redactPath(canonicalPath),
        isGitRepo: root !== undefined,
        gitRootPath: root ? redactPath(root) : undefined,
        sessionsCount: sessionCounts.get(rest.id) ?? 0,
        spark: dates.map((date) => sparkByProject.get(rest.id)?.get(date) ?? 0)
      };
    });
  }

  detail(projectId: number, filter: UsageFilter = {}, memberIds: number[] = []): ProjectDetail | null {
    const usage = scope(filter);
    const ids = [...new Set([projectId, ...memberIds])].filter(Number.isSafeInteger);
    const projects = ids.map(() => '?').join(',');
    const base = this.db
      .prepare(`SELECT id, display_name AS displayName, canonical_path AS canonicalPath FROM projects WHERE id = ?`)
      .get(projectId) as { id: number; displayName: string; canonicalPath: string } | undefined;
    if (!base) return null;

    const totals = this.db
      .prepare(
        `SELECT coalesce(sum(cost_usd_micros), 0) AS costUsdMicros,
                coalesce(sum(cost_unknown_events), 0) AS costUnknownEvents,
                coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                             + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokensTotal,
                coalesce(sum(token_unreported_events), 0) AS tokenUnreportedEvents,
                count(DISTINCT usage_date) AS activeDays,
                max(usage_date) AS lastActiveDate
         FROM (${usage.sql}) WHERE project_id IN (${projects})`
      )
      .get(...usage.params, ...ids) as {
        costUsdMicros: number; costUnknownEvents: number; tokensTotal: number; tokenUnreportedEvents: number;
        activeDays: number; lastActiveDate: string | null;
      };

    const counts = this.db
      .prepare(
        `SELECT sum(CASE WHEN s.root_session_key IS NULL THEN 1 ELSE 0 END) AS mains
         FROM agent_sessions s
         JOIN session_rollup sr ON sr.session_id = s.id
         WHERE s.status != 'deleted' AND s.project_id IN (${projects})
           AND (? IS NULL OR s.provider_id = ?) AND (? IS NULL OR sr.last_event_epoch_ms >= ?)
           AND (? IS NULL OR sr.first_event_epoch_ms < ?)`
      )
      .get(...ids, filter.providerId ?? null, filter.providerId ?? null, usage.from, usage.from, usage.end, usage.end) as { mains: number | null };

    const dates = this.lastDates(SPARK_DAYS, filter.dateTo);
    const from = dates[0];
    const dailyRows = new Map(
      (this.db
        .prepare(
          `SELECT usage_date AS date, sum(cost_usd_micros) AS cost
           FROM (${usage.sql}) WHERE project_id IN (${projects}) AND usage_date >= ?
           GROUP BY usage_date`
        )
        .all(...usage.params, ...ids, from) as Array<{ date: string; cost: number }>).map((r) => [r.date, r.cost])
    );

    const models = this.db
      .prepare(
        `SELECT model_canonical AS model,
                coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                             + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
                coalesce(sum(token_unreported_events), 0) AS tokenUnreportedEvents,
                coalesce(sum(cost_usd_micros), 0) AS costUsdMicros
         FROM (${usage.sql}) WHERE project_id IN (${projects})
         GROUP BY model_canonical ORDER BY tokens DESC LIMIT 8`
      )
      .all(...usage.params, ...ids) as ProjectDetail['models'];

    const agents = this.db
      .prepare(
        `SELECT provider_id AS providerId,
                coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                             + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
                coalesce(sum(token_unreported_events), 0) AS tokenUnreportedEvents,
                coalesce(sum(cost_usd_micros), 0) AS costUsdMicros,
                CAST(coalesce(sum(credits_picos), 0) AS TEXT) AS creditsPicos,
                coalesce(sum(credit_events), 0) AS creditEvents
         FROM (${usage.sql}) WHERE project_id IN (${projects})
         GROUP BY provider_id ORDER BY tokens DESC`
      )
      .all(...usage.params, ...ids) as ProjectDetail['agents'];

    return {
      id: base.id,
      displayName: base.displayName,
      pathLabel: redactPath(base.canonicalPath),
      sessionsCount: counts.mains ?? 0,
      ...totals,
      dailyCost: dates.map((date) => ({ date, costUsdMicros: dailyRows.get(date) ?? 0 })),
      models,
      agents
    };
  }

  private localDate(offsetDays: number, end?: string): string {
    const d = end ? new Date(end + 'T12:00:00') : new Date(this.now());
    d.setDate(d.getDate() + offsetDays);
    const pad = (n: number) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  }

  private lastDates(days: number, end?: string): string[] {
    return Array.from({ length: days }, (_, i) => this.localDate(i - (days - 1), end));
  }
}

/// 与 indexStatusRepository 同旨：绝对家目录路径不出主进程。
function redactPath(path: string): string {
  const match = path.match(/^\/(Users|home)\/[^/]+(?<rest>\/.*)?$/);
  if (match?.groups?.rest !== undefined) return `~${match.groups.rest}`;
  if (match) return '~';
  return path;
}
