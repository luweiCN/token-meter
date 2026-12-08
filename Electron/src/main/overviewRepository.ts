import { liveSources, type LiveSessionState } from '../shared/liveSession.js';
import fs from 'node:fs';
import type Database from 'better-sqlite3';
import { isAllowed, type Granularity } from './granularity.js';
import { localBucketKeys, pad2 } from '../shared/calendar.js';

/// 概览页的三种数据状态。空的两种必须分开表达（spec「升级后的第一次打开」）：
/// 显示 0 tokens 会让刚升级的用户以为软件坏了，而真相是「还没扫过」。
export type OverviewDataState = 'ready' | 'never-used' | 'needs-reindex';

const defaultCorpusExists = (rootPath: string): boolean => {
  try {
    return fs.existsSync(rootPath);
  } catch {
    return false;
  }
};

const WORKING_WINDOW_MS = 90_000;
const IDLE_WINDOW_MS = 600_000;
const sourceKinds = Object.entries(liveSources).map(([agent, [kind]]) => `WHEN '${agent}' THEN '${kind}'`).join(' ');
const liveSourceKindSQL = `CASE ls.agent_kind ${sourceKinds} END`;

export interface ActivityRow {
  sessionId: number;
  /// 会话的源标识（source_kind + agent 侧原始会话 key）：hooks 事件只带原始 key，
  /// renderer 的局部状态更新（session:stateChanged）靠这两个字段匹配到卡片。
  sourceKind: string;
  sourceSessionKey: string;
  providerId: string;
  projectName: string;
  primaryModel: string | null;
  /// 主会话自己用过的所有模型（去重，排除子代理），供卡片以 tag 展示。
  models: string[];
  tokensTotal: number;
  tokenUnreportedEvents: number;
  firstEventEpochMs: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  /// SQLite Int64 以十进制文本返回，避免 JS Number 在 9,007 Credits 后丢精度。
  creditsPicos: string;
  creditEvents: number;
  msSinceLastEvent: number;
  state: LiveSessionState;
  subagentCount: number;
}

/// 主会话下钻浮窗里每个子代理一行。两种数据形态（Claude 的 sidechain 事件 / 其他三家的
/// 独立子会话）都投影成这个统一结构，差异封装在 subagentBreakdown 内。
export interface SubagentRow {
  costUnknownEvents?: number;
  label: string;
  tokens: number;
  tokenUnreportedEvents: number;
  costUsdMicros: number;
  creditsPicos: string;
  creditEvents: number;
  durationMs: number;
  model: string | null;
  lastEventMs: number;
}

type ActivityQueryRow = Omit<ActivityRow, 'msSinceLastEvent' | 'state' | 'models'>
  & { lastEventEpochMs: number; models: string | null; liveState?: string | null; liveBlocked?: number | null };

const ACTIVITY_SELECT =
  `SELECT sr.session_id AS sessionId,
          s.source_kind AS sourceKind,
          s.source_session_key AS sourceSessionKey,
          coalesce(s.provider_id, s.source_kind) AS providerId,
          coalesce(p.display_name, '未知项目') AS projectName,
          coalesce((
            SELECT mc.display_name
              FROM model_catalog mc
             WHERE mc.provider_id = coalesce(s.provider_id, s.source_kind)
               AND mc.model_canonical = sr.primary_model
          ), sr.primary_model) AS primaryModel,
          sr.tokens_total AS tokensTotal,
          sr.token_unreported_events AS tokenUnreportedEvents,
          sr.first_event_epoch_ms AS firstEventEpochMs,
          sr.cost_usd_micros AS costUsdMicros,
          sr.cost_unknown_events AS costUnknownEvents,
          CAST(sr.credits_picos AS TEXT) AS creditsPicos,
          sr.credit_events AS creditEvents,
          sr.last_event_epoch_ms AS lastEventEpochMs
     FROM session_rollup sr
     JOIN agent_sessions s ON s.id = sr.session_id
LEFT JOIN projects p ON p.id = s.project_id
    WHERE s.status != 'deleted'`;

export interface OverviewKpis {
  todayTokens: number;
  todayTokenUnreportedEvents: number;
  yesterdayTokens: number;
  todaySessions: number;
  todayCostUsdMicros: number;
  todayCostUnknownEvents: number;
  monthTokens: number;
  monthTokenUnreportedEvents: number;
  monthCostUsdMicros: number;
  monthCostUnknownEvents: number;
  /// 本周（周一起，与趋势图的周分桶同一日历）。
  weekTokens: number;
  weekTokenUnreportedEvents: number;
  weekCostUsdMicros: number;
  weekCostUnknownEvents: number;
  /// 累计指标（OpenDesign 稿的四指标卡与页头副标题）。
  totalTokens: number;
  totalTokenUnreportedEvents: number;
  totalCostUsdMicros: number;
  totalCostUnknownEvents: number;
  totalEvents: number;
  totalSessions: number;
  /// 最早的 usage_date（「自 X 起」）；库里还没有任何 rollup 时为 null。
  firstDate: string | null;
}

export interface TrendBucket {
  bucket: string;
  input: number;
  cacheWrite: number;
  cacheRead: number;
  output: number;
}

/// 按 agent（provider）分组的趋势行（OpenDesign 稿：趋势图按 Claude Code /
/// Codex / OMP / OpenCode 堆叠，Token/花费/会话三指标由前端本地切换）。
export interface AgentTrendRow {
  bucket: string;
  providerId: string;
  tokens: number;
  tokenUnreportedEvents: number;
  costUsdMicros: number;
  sessions: number;
}

export interface AgentTrendSeries {
  granularity: Granularity;
  from: string;
  to: string;
  /// 完整桶轴（含无数据的空桶），rows 是稀疏的，前端按 buckets 铺 x 轴。
  buckets: string[];
  rows: AgentTrendRow[];
}

export interface HeatmapDay {
  cacheHit?: number | null;
  date: string;
  tokens: number;
  costUsdMicros: number;
  sessions: number;
  events: number;
  tokenUnreportedEvents: number;
  costUnknownEvents?: number;
}

export interface DayModelRow {
  costUnknownEvents?: number;
  cacheHit?: number | null;
  model: string;
  tokens: number;
  costUsdMicros: number;
  sessions: number;
  events: number;
  tokenUnreportedEvents: number;
}

export interface DayProjectRow {
  costUnknownEvents?: number;
  project: string;
  tokens: number;
  costUsdMicros: number;
  sessions: number;
  events: number;
  tokenUnreportedEvents: number;
}

export interface ModelRank {
  model: string;
  tokens: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokenUnreportedEvents: number;
  /// 该模型唯一的服务商 id；跨多个服务商用过时为 null（前端显示「混合」）。
  providerId: string | null;
}

/// Credits 不同供应商间没有可比汇率，所以只返回逐供应商行，不提供 grand total。
export interface ProviderCreditSummary {
  providerId: string;
  todayPicos: string;
  weekPicos: string;
  monthPicos: string;
  totalPicos: string;
  creditEvents: number;
}

/// 概览页默认展示的时间范围。趋势与排行走最近 30 天（30 根 ≤ 120 可读上限，day 粒度合法）；
/// 热力图走一年（371 天，与 YearHeatmap 的默认格数一致）。
const TREND_DAYS = 30;
const HEATMAP_DAYS = 371;

/// agent 趋势的三档粒度各配固定范围（桶数分别为 30/12/12，全在可读上限内），
/// 三档一次性随 payload 返回，前端切粒度零 IPC。
const AGENT_TREND_DAYS: Record<'day' | 'week' | 'month', number> = { day: 30, week: 84, month: 365 };
// 实时会话区只做「最新动态」，不做「全部会话」——那是「会话」页要做的事。
// 固定取 10 条（OpenDesign 稿：最新 10 个）：sessionRail 已经按 isLive 置顶、
// 组内按最近事件倒序排好，不需要滚动、也不需要按屏幕高度猜数量。
const SESSION_RAIL_LIMIT = 10;

export interface OverviewReady {
  dataState: 'ready';
  today: string;
  todayCacheHit?: number;
  yesterdaySameTimeTokens?: number;
  kpis: OverviewKpis;
  trend: TrendBucket[];
  trendRange: { from: string; to: string; granularity: Granularity };
  agentTrend: { day: AgentTrendSeries; week: AgentTrendSeries; month: AgentTrendSeries };
  heatmap: HeatmapDay[];
  heatmapLastDay: string;
  heatmapDays: number;
  modelRanking: ModelRank[];
  providerCredits: ProviderCreditSummary[];
  sessionRail: ActivityRow[];
}

export interface OverviewEmpty {
  dataState: 'never-used' | 'needs-reindex';
  sessionRail?: ActivityRow[];
}

export type OverviewPayload = OverviewReady | OverviewEmpty;

/// `now` 可注入，否则测试会在午夜前后随机变红。
export class OverviewRepository {
  constructor(private readonly db: Database.Database, private readonly now: () => number = Date.now) {}

  /// 区分两种「空」：
  ///   never-used   —— 无启用扫描源，或启用的扫描源语料目录都不在磁盘上。
  ///   needs-reindex —— 有启用扫描源、语料在，但 usage_events 为空（升级后尚未重扫）。
  /// 只要 usage_events 有一行就是 ready，语料判据不再咨询。
  ///
  /// 必须容忍 v1 库：迁移由 Swift 触发，Electron 直接打开尚未迁移的 v1 库时
  /// usage_events / rollup 表尚不存在，这里按「空」处理，绝不能抛 no such table。
  /// 本机生产库（user_version=1）正是这个状态，落点为 needs-reindex。
  dataState(corpusExists: (rootPath: string) => boolean = defaultCorpusExists): OverviewDataState {
    if (this.hasUsageRows()) return 'ready';
    return this.enabledScanRootPaths().some(corpusExists) ? 'needs-reindex' : 'never-used';
  }

  /// 组装整页负载。空状态下【短路】——绝不触碰 kpis/trend/heatmap，因为升级前的
  /// v1 库里那些表尚不存在，跑了就 no such table。renderer 只接这一个 KB 级结果。
  buildOverview(corpusExists: (rootPath: string) => boolean = defaultCorpusExists): OverviewPayload {
    const state = this.dataState(corpusExists);
    if (state !== 'ready') {
      const pending = this.tableExists('live_sessions') ? this.placeholderSessions(this.now()) : [];
      return pending.length > 0 ? { dataState: state, sessionRail: pending.slice(0, SESSION_RAIL_LIMIT) } : { dataState: state };
    }

    const to = this.localDate(0);
    const trendFrom = this.localDate(-(TREND_DAYS - 1));
    const heatmapFrom = this.localDate(-(HEATMAP_DAYS - 1));
    const kpis = this.kpis();

    return {
      dataState: 'ready',
      today: to,
      todayCacheHit: this.todayCacheHit(to),
      yesterdaySameTimeTokens: this.yesterdaySameTimeTokens(),
      kpis,
      trend: this.trend(trendFrom, to, 'day'),
      trendRange: { from: trendFrom, to, granularity: 'day' },
      agentTrend: {
        day: this.agentTrend(this.localDate(-(AGENT_TREND_DAYS.day - 1)), to, 'day'),
        week: this.agentTrend(this.localDate(-(AGENT_TREND_DAYS.week - 1)), to, 'week'),
        month: this.agentTrend(this.localDate(-(AGENT_TREND_DAYS.month - 1)), to, 'month')
      },
      heatmap: this.heatmap(heatmapFrom, to),
      heatmapLastDay: to,
      heatmapDays: HEATMAP_DAYS,
      // 模型排行按累计 token 降序（OpenDesign 稿口径），范围从首个 rollup 日起。
      modelRanking: this.modelRanking(kpis.firstDate ?? to, to, 'tokens'),
      providerCredits: this.providerCredits(),
      sessionRail: this.sessionRail(SESSION_RAIL_LIMIT)
    };
  }

  private yesterdaySameTimeTokens(): number {
    const end = new Date(this.now());
    end.setDate(end.getDate() - 1);
    const start = new Date(end);
    start.setHours(0, 0, 0, 0);
    return (this.db.prepare(`
      SELECT coalesce(sum(tokens_input + tokens_output + tokens_cache_read +
                    tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens
      FROM usage_events WHERE observed_epoch_ms BETWEEN ? AND ?
    `).get(start.getTime(), end.getTime()) as { tokens: number }).tokens;
  }

  private todayCacheHit(today: string): number | undefined {
    const row = this.db.prepare(`
      SELECT sum(tokens_cache_read) AS hit, sum(tokens_input + tokens_cache_read +
                    tokens_cache_write_5m + tokens_cache_write_1h) AS total
      FROM daily_rollup WHERE usage_date = ?
    `).get(today) as { hit: number | null; total: number | null };
    return row.total ? (row.hit ?? 0) / row.total : undefined;
  }

  windowModelCache(provider: string, from: number, to: number) {
    if (!this.tableExists('usage_events')) return [];
    const providerId = provider === 'antigravity' ? 'antigravity-cli' : provider;
    return this.db.prepare(`
      SELECT e.model_canonical AS model,
             sum(e.tokens_input + e.tokens_output + e.tokens_cache_read +
                 e.tokens_cache_write_5m + e.tokens_cache_write_1h) AS tokens,
             sum(e.tokens_cache_read) AS cacheRead,
             sum(e.tokens_input + e.tokens_cache_read + e.tokens_cache_write_5m + e.tokens_cache_write_1h) AS input,
             sum(e.cost_source = 'unknown') AS unknownCost
        FROM usage_events e
        JOIN agent_sessions s ON s.id = e.session_id
       WHERE s.provider_id = ? AND s.status != 'deleted' AND e.model_canonical IS NOT NULL
         AND e.observed_epoch_ms BETWEEN ? AND ?
       GROUP BY e.model_canonical
    `).all(providerId, from, to) as {
      model: string; tokens: number; cacheRead: number; input: number; unknownCost: number;
    }[];
  }

  private tableExists(name: string): boolean {
    return this.db
      .prepare(`SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?`)
      .get(name) !== undefined;
  }

  private hasUsageRows(): boolean {
    if (!this.tableExists('usage_events')) return false;
    return (this.db.prepare(`SELECT EXISTS(SELECT 1 FROM usage_events) AS n`).get() as { n: number }).n === 1;
  }

  private enabledScanRootPaths(): string[] {
    if (!this.tableExists('scan_roots')) return [];
    return (this.db
      .prepare(`SELECT root_path AS rootPath FROM scan_roots WHERE enabled = 1 AND scan_mode != 'disabled'`)
      .all() as Array<{ rootPath: string }>).map(r => r.rootPath);
  }

  private localDate(offsetDays = 0): string {
    const d = new Date(this.now() + offsetDays * 86_400_000);
    const pad = (n: number) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  }

  recentActivity(limit: number): ActivityRow[] {
    const now = this.now();
    const rows = this.db.prepare(
      `${ACTIVITY_SELECT} ORDER BY sr.last_event_epoch_ms DESC LIMIT ?`
    ).all(limit) as ActivityQueryRow[];
    return rows.map(r => this.toActivityRow(r, now));
  }

  /// 会话带只列主会话，其 Token 与费用包含归并的子会话。Hook 上报的活跃会话排在磁盘推断之前。
  /// 子会话按 (source_kind, root_session_key) 聚合，匹配父的 (source_kind, source_session_key)。
  /// Claude 子代理不是独立会话（root_session_key 全 NULL）→ 子会话集为空、退化成自己（其 rollup
  /// 已含 sidechain 事件）；Claude 的 subagentCount 由 subagentBreakdown 走 source_file 分组另算。
  sessionRail(limit: number): ActivityRow[] {
    const now = this.now();
    if (!this.tableExists('live_sessions')) return this.recentActivity(limit);
    const rows = this.db.prepare(
      `SELECT sr.session_id AS sessionId,
              s.source_kind AS sourceKind,
              s.source_session_key AS sourceSessionKey,
              coalesce(s.provider_id, s.source_kind) AS providerId,
              coalesce(p.display_name, '未知项目') AS projectName,
              coalesce((
                SELECT mc.display_name
                  FROM model_catalog mc
                 WHERE mc.provider_id = coalesce(s.provider_id, s.source_kind)
                   AND mc.model_canonical = sr.primary_model
              ), sr.primary_model) AS primaryModel,
              (SELECT group_concat(DISTINCT coalesce(mc2.display_name, e2.model_canonical))
                 FROM usage_events e2
            LEFT JOIN model_catalog mc2
                   ON mc2.provider_id = coalesce(s.provider_id, s.source_kind)
                  AND mc2.model_canonical = e2.model_canonical
                WHERE e2.session_id = sr.session_id AND e2.is_sidechain = 0) AS models,
              sr.tokens_total + coalesce(sub.tokens, 0) AS tokensTotal,
              sr.token_unreported_events + coalesce(sub.token_unreported, 0) AS tokenUnreportedEvents,
              sr.first_event_epoch_ms AS firstEventEpochMs,
              coalesce(sr.cost_usd_micros, 0) + coalesce(sub.cost, 0) AS costUsdMicros,
              sr.cost_unknown_events + coalesce(sub.cost_unknown, 0) AS costUnknownEvents,
              CAST(sr.credits_picos + coalesce(sub.credits, 0) AS TEXT) AS creditsPicos,
              sr.credit_events + coalesce(sub.credit_events, 0) AS creditEvents,
              max(sr.last_event_epoch_ms, coalesce(sub.last_event, 0)) AS lastEventEpochMs,
              coalesce(sub.cnt, 0) + coalesce(sc.cnt, 0) AS subagentCount,
              live.lstate AS liveState,
              live.lblocked AS liveBlocked
         FROM session_rollup sr
         JOIN agent_sessions s ON s.id = sr.session_id
    LEFT JOIN projects p ON p.id = s.project_id
    LEFT JOIN (
           SELECT cs.source_kind AS sk, cs.root_session_key AS rk,
                  sum(csr.tokens_total) AS tokens,
                  sum(csr.token_unreported_events) AS token_unreported,
                  sum(csr.cost_usd_micros) AS cost,
                  sum(csr.cost_unknown_events) AS cost_unknown,
                  sum(csr.credits_picos) AS credits,
                  sum(csr.credit_events) AS credit_events,
                  max(csr.last_event_epoch_ms) AS last_event,
                  count(*) AS cnt
             FROM agent_sessions cs
             JOIN session_rollup csr ON csr.session_id = cs.id
            WHERE cs.root_session_key IS NOT NULL AND cs.status != 'deleted'
         GROUP BY cs.source_kind, cs.root_session_key
         ) sub ON sub.sk = s.source_kind AND sub.rk = s.source_session_key
    LEFT JOIN (
           -- Claude 的子代理是父会话里的 sidechain 事件，按 source_file 分组数个数。
           -- 只贡献 subagentCount，不加 token/cost：那些已在自己 session_rollup 里、含 sidechain。
           SELECT e.session_id AS sid, count(DISTINCT e.source_file_id) AS cnt
             FROM usage_events e
            WHERE e.is_sidechain = 1
         GROUP BY e.session_id
         ) sc ON sc.sid = sr.session_id
    LEFT JOIN (
           SELECT ls.session_id AS lsid, ls.state AS lstate, ls.blocked AS lblocked,
                  ${liveSourceKindSQL} AS lkind,
                  CAST(strftime('%s', ls.last_seen_at) AS INTEGER) * 1000 AS lastSeenMs
             FROM live_sessions ls
         ) live ON live.lsid = s.source_session_key AND live.lkind = s.source_kind
        WHERE s.status != 'deleted' AND s.root_session_key IS NULL
     ORDER BY CASE WHEN live.lstate IN ('running', 'idle') THEN 0
                   WHEN live.lstate IS NULL AND max(sr.last_event_epoch_ms, coalesce(sub.last_event, 0)) >= ? THEN 1
                   ELSE 2 END,
              CASE WHEN live.lstate IN ('running', 'idle') THEN coalesce(live.lastSeenMs, 0)
                   ELSE max(sr.last_event_epoch_ms, coalesce(sub.last_event, 0)) END DESC
        LIMIT ?`
    ).all(now - IDLE_WINDOW_MS, limit) as ActivityQueryRow[];
    const indexed = rows.map(r => this.toActivityRow(r, now));

    // 新会话占位卡：hooks 的 start 事件到达（live_sessions 已写）但扫描尚未把
    // JSONL 索引进来——刚开的会话在首轮响应落盘前根本没有 usage 数据可扫，
    // 立刻扫描也扫不出。用事件自带的 cwd 先立一张 0 token 的卡，索引落库后
    // NOT EXISTS 不再命中、被真实卡无缝替换；stop/同进程互斥置 ended 即消失。
    const placeholders = this.placeholderSessions(now);
    if (placeholders.length === 0) return indexed;
    return [...placeholders, ...indexed].slice(0, limit);
  }

  private placeholderSessions(now: number): ActivityRow[] {
    const rows = this.db.prepare(
      `SELECT ls.session_id AS sessionKey,
              ls.cwd AS cwd,
              ls.blocked AS blocked,
              CAST(strftime('%s', ls.started_at) AS INTEGER) * 1000 AS startedEpochMs,
              CAST(strftime('%s', ls.last_seen_at) AS INTEGER) * 1000 AS lastSeenEpochMs,
              ls.agent_kind AS agent, ls.state AS state
         FROM live_sessions ls
        WHERE ls.state IN ('running', 'idle')
          AND NOT EXISTS (
                SELECT 1 FROM agent_sessions s JOIN session_rollup sr ON sr.session_id = s.id
                 WHERE s.source_session_key = ls.session_id
                   AND s.status != 'deleted' AND s.root_session_key IS NULL
                   AND s.source_kind = ${liveSourceKindSQL})
     ORDER BY ls.last_seen_at DESC`
    ).all() as Array<{
      sessionKey: string; cwd: string | null; blocked: number;
      startedEpochMs: number; lastSeenEpochMs: number; agent: keyof typeof liveSources; state: string;
    }>;

    return rows.flatMap((r) => {
      const source = Object.hasOwn(liveSources, r.agent) ? liveSources[r.agent] : undefined;
      if (!source) return [];
      const dirName = r.cwd?.split('/').filter(Boolean).pop();
      return [{
        sessionId: 0,   // 尚无库 id；渲染层的 key 用 sourceKind:sourceSessionKey
        sourceKind: source[0],
        sourceSessionKey: r.sessionKey,
        providerId: source[1],
        projectName: dirName ?? '',
        primaryModel: null,
        models: [],
        tokensTotal: 0,
        tokenUnreportedEvents: 0,
        firstEventEpochMs: r.startedEpochMs,
        costUsdMicros: 0,
        costUnknownEvents: 0,
        creditsPicos: '0',
        creditEvents: 0,
        msSinceLastEvent: Math.max(0, now - r.lastSeenEpochMs),
        state: r.state === 'idle' ? 'idle' : r.blocked === 1 ? 'blocked' : 'working',
        subagentCount: 0
      }];
    });
  }

  private toActivityRow(r: ActivityQueryRow, now: number): ActivityRow {
    const msSinceLastEvent = now - r.lastEventEpochMs;
    const { lastEventEpochMs, models, liveState, liveBlocked, ...rest } = r;
    // recentActivity 走 ACTIVITY_SELECT 不带 subagentCount/models → 兜默认；sessionRail 归并查询带真实值。
    // models 从 group_concat 的逗号串拆成数组（主会话自己用过的所有模型，排除子代理）。
    return {
      ...rest,
      models: models ? models.split(',') : [],
      subagentCount: r.subagentCount ?? 0,
      msSinceLastEvent,
      state: liveState === 'running' ? (liveBlocked === 1 ? 'blocked' : 'working')
        : liveState === 'idle' ? 'idle'
        : liveState === 'ended' ? 'ended'
        : msSinceLastEvent <= WORKING_WINDOW_MS ? 'working'
        : msSinceLastEvent <= IDLE_WINDOW_MS ? 'idle' : 'ended'
    };
  }

  /// 主会话的子代理明细下钻（spec §6.3）。两种数据形态、对外统一结构：
  /// - sidechain 形态：子代理事件仍归父会话，按 source_file 分组，名字取 source_files.subagent_label。
  /// - 独立会话形态：root_session_key 指向本会话，名字取 agent_sessions.subagent_label。
  /// token 口径与别处一致：不含 reasoning。
  subagentBreakdown(sessionId: number): SubagentRow[] {
    const session = this.db.prepare(
      `SELECT source_kind AS sourceKind, source_session_key AS sourceSessionKey FROM agent_sessions WHERE id = ?`
    ).get(sessionId) as { sourceKind: string; sourceSessionKey: string } | undefined;
    if (!session) return [];

    const sidechains = this.db.prepare(
        `SELECT coalesce(f.subagent_label, '子代理') AS label,
                sum(e.tokens_input + e.tokens_output + e.tokens_cache_read
                    + e.tokens_cache_write_5m + e.tokens_cache_write_1h) AS tokens,
                sum(CASE WHEN e.tokens_reported = 0 THEN 1 ELSE 0 END) AS tokenUnreportedEvents,
                coalesce(sum(e.cost_usd_micros), 0) AS costUsdMicros,
                sum(e.cost_source = 'unknown' AND (e.tokens_reported != 0 OR e.credits_picos IS NULL)) AS costUnknownEvents,
                CAST(coalesce(sum(e.credits_picos), 0) AS TEXT) AS creditsPicos,
                count(e.credits_picos) AS creditEvents,
                max(e.observed_epoch_ms) - min(e.observed_epoch_ms) AS durationMs,
                max(e.model_canonical) AS model,
                max(e.observed_epoch_ms) AS lastEventMs
           FROM usage_events e
           JOIN source_files f ON f.id = e.source_file_id
          WHERE e.session_id = ? AND e.is_sidechain = 1
          GROUP BY e.source_file_id
          ORDER BY lastEventMs DESC`
      ).all(sessionId) as SubagentRow[];
    if (sidechains.length > 0) return sidechains;

    return this.db.prepare(
      `SELECT coalesce(cs.subagent_label, cs.source_session_key) AS label,
              csr.tokens_total AS tokens,
              csr.token_unreported_events AS tokenUnreportedEvents,
              coalesce(csr.cost_usd_micros, 0) AS costUsdMicros,
              coalesce(csr.cost_unknown_events, 0) AS costUnknownEvents,
              CAST(csr.credits_picos AS TEXT) AS creditsPicos,
              csr.credit_events AS creditEvents,
              csr.last_event_epoch_ms - csr.first_event_epoch_ms AS durationMs,
              csr.primary_model AS model,
              csr.last_event_epoch_ms AS lastEventMs
         FROM agent_sessions cs
         JOIN session_rollup csr ON csr.session_id = cs.id
        WHERE cs.source_kind = ? AND cs.root_session_key = ? AND cs.status != 'deleted'
        ORDER BY lastEventMs DESC`
    ).all(session.sourceKind, session.sourceSessionKey) as SubagentRow[];
  }

  kpis(): OverviewKpis {
    const today = this.localDate(0);
    const yesterday = this.localDate(-1);
    const monthPrefix = today.slice(0, 7);

    const tokensOf = (date: string): number =>
      (this.db.prepare(
        `SELECT coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                             + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS n
           FROM daily_rollup WHERE usage_date = ?`
      ).get(date) as { n: number }).n;

    const todayRow = this.db.prepare(
      `SELECT coalesce(sum(cost_usd_micros), 0) AS cost,
              coalesce(sum(cost_unknown_events), 0) AS unknown,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreported
         FROM daily_rollup WHERE usage_date = ?`
    ).get(today) as { cost: number; unknown: number; tokenUnreported: number };

    const monthRow = this.db.prepare(
      `SELECT coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                           + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(cost_usd_micros), 0) AS cost,
              coalesce(sum(cost_unknown_events), 0) AS unknown,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreported
         FROM daily_rollup WHERE usage_date LIKE ?`
    ).get(`${monthPrefix}-%`) as { tokens: number; cost: number; unknown: number; tokenUnreported: number };

    // 本周＝周一起（date 的 weekday 修饰符与 trendByDate 的周分桶同一日历）。
    const weekStart = (this.db.prepare(`SELECT date(?, 'weekday 0', '-6 days') AS d`).get(today) as { d: string }).d;
    const weekRow = this.db.prepare(
      `SELECT coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                           + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(cost_usd_micros), 0) AS cost,
              coalesce(sum(cost_unknown_events), 0) AS unknown,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreported
         FROM daily_rollup WHERE usage_date >= ?`
    ).get(weekStart) as { tokens: number; cost: number; unknown: number; tokenUnreported: number };

    // 累计口径全部从 daily_rollup 聚合（行数按 天×provider×模型 计，很小）；
    // 会话数只数主会话，与今日会话数同一口径。
    const totalRow = this.db.prepare(
      `SELECT min(usage_date) AS firstDate,
              coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                           + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(cost_usd_micros), 0) AS cost,
              coalesce(sum(cost_unknown_events), 0) AS unknown,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreported,
              coalesce(sum(events_count), 0) AS events
         FROM daily_rollup`
    ).get() as { firstDate: string | null; tokens: number; cost: number; unknown: number; tokenUnreported: number; events: number };

    const totalSessions = (this.db.prepare(
      `SELECT count(*) AS n FROM session_rollup sr
         JOIN agent_sessions s ON s.id = sr.session_id
        WHERE s.root_session_key IS NULL AND s.status != 'deleted'`
    ).get() as { n: number }).n;

    // 会话数必须 count(distinct)，绝不能 sum(daily_rollup.sessions_count)：
    // 同一会话当天用了两个模型会占两行（spec §4.2）。
    // 只数主会话：子代理会话（root_session_key 非空）归到主会话，不单独计入今日会话数，
    // 否则 OMP 一天几百个子代理会把这个数字灌爆。
    const dayStart = Date.parse(`${today}T00:00:00`);
    const todaySessions = (this.db.prepare(
      `SELECT count(*) AS n FROM session_rollup sr
         JOIN agent_sessions s ON s.id = sr.session_id
        WHERE sr.last_event_epoch_ms >= ? AND s.root_session_key IS NULL AND s.status != 'deleted'`
    ).get(dayStart) as { n: number }).n;

    return {
      todayTokens: tokensOf(today),
      todayTokenUnreportedEvents: todayRow.tokenUnreported,
      yesterdayTokens: tokensOf(yesterday),
      todaySessions,
      todayCostUsdMicros: todayRow.cost,
      todayCostUnknownEvents: todayRow.unknown,
      monthTokens: monthRow.tokens,
      monthTokenUnreportedEvents: monthRow.tokenUnreported,
      monthCostUsdMicros: monthRow.cost,
      monthCostUnknownEvents: monthRow.unknown,
      weekTokens: weekRow.tokens,
      weekTokenUnreportedEvents: weekRow.tokenUnreported,
      weekCostUsdMicros: weekRow.cost,
      weekCostUnknownEvents: weekRow.unknown,
      totalTokens: totalRow.tokens,
      totalTokenUnreportedEvents: totalRow.tokenUnreported,
      totalCostUsdMicros: totalRow.cost,
      totalCostUnknownEvents: totalRow.unknown,
      totalEvents: totalRow.events,
      totalSessions,
      firstDate: totalRow.firstDate
    };
  }

  providerCredits(): ProviderCreditSummary[] {
    const today = this.localDate(0);
    const monthPrefix = `${today.slice(0, 7)}-%`;
    const weekStart = (this.db.prepare(`SELECT date(?, 'weekday 0', '-6 days') AS d`).get(today) as { d: string }).d;
    return this.db.prepare(
      `SELECT provider_id AS providerId,
              CAST(coalesce(sum(CASE WHEN usage_date = ? THEN credits_picos ELSE 0 END), 0) AS TEXT) AS todayPicos,
              CAST(coalesce(sum(CASE WHEN usage_date >= ? THEN credits_picos ELSE 0 END), 0) AS TEXT) AS weekPicos,
              CAST(coalesce(sum(CASE WHEN usage_date LIKE ? THEN credits_picos ELSE 0 END), 0) AS TEXT) AS monthPicos,
              CAST(coalesce(sum(credits_picos), 0) AS TEXT) AS totalPicos,
              coalesce(sum(credit_events), 0) AS creditEvents
         FROM daily_rollup
     GROUP BY provider_id
       HAVING sum(credit_events) > 0
     ORDER BY provider_id`
    ).all(today, weekStart, monthPrefix) as ProviderCreditSummary[];
  }

  trend(from: string, to: string, g: Granularity): TrendBucket[] {
    if (!isAllowed(from, to, g)) {
      throw new Error(`granularity ${g} is not allowed for ${from}..${to}`);
    }

    const rows = g === 'hour' ? this.trendByHour(from, to) : this.trendByDate(from, to, g);
    return fillGaps(rows, from, to, g);
  }

  /// 按 agent 分组的趋势。tokens/花费从 daily_rollup 聚合；会话数从
  /// daily_active_sessions 数 distinct 主会话（daily_rollup 的 sessions_count
  /// 按模型分行，求和会重复——同 kpis 的教训）。distinct 键是「归并后的主会话」：
  /// 子代理会话已在 RollupBuilder 里折回主会话，口径与 sessionRail 一致。
  /// 曾直接对 usage_events 的 date(...,'localtime') 全表扫描：24 万行 × 三个粒度
  /// 实测 710ms，同步查询把 Electron 主进程冻住——绝不能回退到扫明细表。
  agentTrend(from: string, to: string, g: 'day' | 'week' | 'month'): AgentTrendSeries {
    if (!isAllowed(from, to, g)) {
      throw new Error(`granularity ${g} is not allowed for ${from}..${to}`);
    }

    // week 以周一为起点、month 取 YYYY-MM，跟 trendByDate 的桶键完全一致，
    // 由 SQLite 完成——不在 TypeScript 里重算日期。
    const rollupBucket =
      g === 'week' ? `date(usage_date, 'weekday 0', '-6 days')`
      : g === 'month' ? `strftime('%Y-%m', usage_date)`
      : `usage_date`;

    const usage = this.db.prepare(
      `SELECT ${rollupBucket} AS bucket,
              provider_id AS providerId,
              coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                           + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreportedEvents,
              coalesce(sum(cost_usd_micros), 0) AS costUsdMicros
         FROM daily_rollup
        WHERE usage_date BETWEEN ? AND ?
     GROUP BY bucket, providerId`
    ).all(from, to) as Array<Omit<AgentTrendRow, 'sessions'>>;

    const sessions = this.db.prepare(
      `SELECT ${rollupBucket} AS bucket,
              provider_id AS providerId,
              count(DISTINCT root_session_key) AS sessions
         FROM daily_active_sessions
        WHERE usage_date BETWEEN ? AND ?
     GROUP BY bucket, providerId`
    ).all(from, to) as Array<{ bucket: string; providerId: string; sessions: number }>;

    const byKey = new Map<string, AgentTrendRow>();
    for (const u of usage) {
      byKey.set(`${u.bucket}|${u.providerId}`, { ...u, sessions: 0 });
    }
    for (const s of sessions) {
      const key = `${s.bucket}|${s.providerId}`;
      const row = byKey.get(key);
      if (row) {
        row.sessions = s.sessions;
      } else {
        byKey.set(key, {
          bucket: s.bucket,
          providerId: s.providerId,
          tokens: 0,
          tokenUnreportedEvents: 0,
          costUsdMicros: 0,
          sessions: s.sessions
        });
      }
    }

    return {
      granularity: g,
      from,
      to,
      buckets: agentTrendBuckets(from, to, g),
      rows: [...byKey.values()].sort((a, b) =>
        a.bucket === b.bucket ? a.providerId.localeCompare(b.providerId) : a.bucket.localeCompare(b.bucket))
    };
  }

  /// 小时粒度只在 ≤ 2 天的范围里开放，最多 48 根柱子、几百条明细。
  /// daily_rollup 没有小时维度，硬做物化表得不偿失（spec §4.2）。
  private trendByHour(from: string, to: string): TrendBucket[] {
    return this.db.prepare(
      `SELECT strftime('%Y-%m-%d %H', e.observed_epoch_ms / 1000, 'unixepoch', 'localtime') AS bucket,
              coalesce(sum(e.tokens_input), 0) AS input,
              coalesce(sum(e.tokens_cache_write_5m + e.tokens_cache_write_1h), 0) AS cacheWrite,
              coalesce(sum(e.tokens_cache_read), 0) AS cacheRead,
              coalesce(sum(e.tokens_output), 0) AS output
         FROM usage_events e
        WHERE date(e.observed_epoch_ms / 1000, 'unixepoch', 'localtime') BETWEEN ? AND ?
     GROUP BY bucket ORDER BY bucket`
    ).all(from, to) as TrendBucket[];
  }

  private trendByDate(from: string, to: string, g: Granularity): TrendBucket[] {
    // week 以周一为起点；month 取 YYYY-MM。两者都由 SQLite 的 strftime 完成，
    // 不在 TypeScript 里重算日期——两套日历实现必然漂移。
    const bucketExpr =
      g === 'week' ? `date(usage_date, 'weekday 0', '-6 days')`
      : g === 'month' ? `strftime('%Y-%m', usage_date)`
      : `usage_date`;

    return this.db.prepare(
      `SELECT ${bucketExpr} AS bucket,
              coalesce(sum(tokens_input), 0) AS input,
              coalesce(sum(tokens_cache_write_5m + tokens_cache_write_1h), 0) AS cacheWrite,
              coalesce(sum(tokens_cache_read), 0) AS cacheRead,
              coalesce(sum(tokens_output), 0) AS output
         FROM daily_rollup
        WHERE usage_date BETWEEN ? AND ?
     GROUP BY bucket ORDER BY bucket`
    ).all(from, to) as TrendBucket[];
  }

  /// 一格一天。`sessions` 对 daily_active_sessions.sessions_count 按天求和——每个原始
  /// session_id 只属于一个主会话键、天内只被数一次，求和恰好等于当天 distinct
  /// session_id。【不能】对 daily_rollup.sessions_count 求和——同一会话当天用两个模型
  /// 会占两行（RollupBuilder.swift）。热力图不补空洞：没数据的那天就是 level 0，
  /// 由组件按日历网格摆放，无需 repository 造零行。
  ///
  /// sessions 曾对 usage_events 现算 distinct：371 天范围最初逐天相关子查询 6113ms，
  /// 改成单遍 GROUP BY 后仍 156ms（date(...,'localtime') 无法建索引，全表扫描），
  /// 同步查询冻结 Electron 主进程——现在读物化表，绝不能回退到扫明细表。
  heatmap(from: string, to: string): HeatmapDay[] {
    return this.db.prepare(
      `SELECT d.usage_date AS date,
              coalesce(sum(d.tokens_input + d.tokens_output + d.tokens_cache_read
                           + d.tokens_cache_write_5m + d.tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(d.cost_usd_micros), 0) AS costUsdMicros,
              sum(d.cost_unknown_events) AS costUnknownEvents,
              1.0 * sum(d.tokens_cache_read) / nullif(sum(d.tokens_input + d.tokens_cache_read
                         + d.tokens_cache_write_5m + d.tokens_cache_write_1h), 0) AS cacheHit,
              coalesce(max(s.sessions), 0) AS sessions,
              coalesce(sum(d.events_count), 0) AS events,
              coalesce(sum(d.token_unreported_events), 0) AS tokenUnreportedEvents
         FROM daily_rollup d
         LEFT JOIN (
              SELECT usage_date, sum(sessions_count) AS sessions
                FROM daily_active_sessions
               WHERE usage_date BETWEEN ? AND ?
            GROUP BY usage_date
         ) s ON s.usage_date = d.usage_date
        WHERE d.usage_date BETWEEN ? AND ?
     GROUP BY d.usage_date ORDER BY d.usage_date`
    ).all(from, to, from, to) as HeatmapDay[];
  }

  /// 热力图日详情浮层（OpenDesign 稿 day-pop）：当日按模型的 token/花费分行。
  dayModelBreakdown(date: string): DayModelRow[] {
    // sessions 取 sessions_count 直加：单日单模型的行间（provider/project 维度）
    // 不共享会话，口径与 heatmap 顶部汇总一致。
    return this.db.prepare(
      `SELECT model_canonical AS model,
              coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                           + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(cost_usd_micros), 0) AS costUsdMicros,
              coalesce(sum(sessions_count), 0) AS sessions,
              coalesce(sum(cost_unknown_events), 0) AS costUnknownEvents,
              1.0 * sum(tokens_cache_read) / nullif(sum(tokens_input + tokens_cache_read
                         + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS cacheHit,
              coalesce(sum(events_count), 0) AS events,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreportedEvents
         FROM daily_rollup
        WHERE usage_date = ?
     GROUP BY model_canonical
     ORDER BY tokens DESC`
    ).all(date) as DayModelRow[];
  }

  /// 热力图日详情切到「会话/事件」时的明细维度：按项目。会话天然属于一个项目，
  /// 而「按模型数会话」没有意义（一个会话可以用多个模型，加总会重复计）。
  dayProjectBreakdown(date: string): DayProjectRow[] {
    return this.db.prepare(
      `SELECT coalesce(p.display_name, '未归属项目') AS project,
              coalesce(sum(d.tokens_input + d.tokens_output + d.tokens_cache_read
                           + d.tokens_cache_write_5m + d.tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(d.cost_usd_micros), 0) AS costUsdMicros,
              coalesce(sum(d.sessions_count), 0) AS sessions,
              coalesce(sum(d.cost_unknown_events), 0) AS costUnknownEvents,
              coalesce(sum(d.events_count), 0) AS events,
              coalesce(sum(d.token_unreported_events), 0) AS tokenUnreportedEvents
         FROM daily_rollup d
    LEFT JOIN projects p ON p.id = d.project_id
        WHERE d.usage_date = ?
     GROUP BY d.project_id
     ORDER BY events DESC`
    ).all(date) as DayProjectRow[];
  }

  /// `sortBy` 是联合类型，orderBy 由它派生——不拼接用户输入的排序列。
  /// 每个模型都带上 costUnknownEvents：成本 0 到底是免费还是未定价，UI 必须能区分。
  modelRanking(from: string, to: string, sortBy: 'cost' | 'tokens'): ModelRank[] {
    const orderBy = sortBy === 'cost' ? 'costUsdMicros DESC, tokens DESC' : 'tokens DESC, costUsdMicros DESC';
    const rows = this.db.prepare(
      `SELECT model_canonical AS model,
              coalesce(sum(tokens_input + tokens_output + tokens_cache_read
                           + tokens_cache_write_5m + tokens_cache_write_1h), 0) AS tokens,
              coalesce(sum(cost_usd_micros), 0) AS costUsdMicros,
              coalesce(sum(cost_unknown_events), 0) AS costUnknownEvents,
              coalesce(sum(token_unreported_events), 0) AS tokenUnreportedEvents,
              count(DISTINCT provider_id) AS providerCount,
              min(provider_id) AS soleProvider
         FROM daily_rollup
        WHERE usage_date BETWEEN ? AND ?
     GROUP BY model_canonical
     ORDER BY ${orderBy}`
    ).all(from, to) as Array<ModelRank & { providerCount: number; soleProvider: string | null }>;
    // 同名模型经多个服务商用过（gpt-5.5 在 codex 与 omp 都出现）时不冒认单一来源。
    return rows.map(({ providerCount, soleProvider, ...rank }) => ({
      ...rank,
      providerId: providerCount === 1 ? soleProvider : null
    }));
  }
}

const ZERO = { input: 0, cacheWrite: 0, cacheRead: 0, output: 0 };

/// 空桶必须补齐：缺一天不是「那天不存在」，是「那天用量为零」，X 轴不能有洞。
/// 逐桶推进走共享的 localBucketKeys（本地日历，DST 安全），不在这里重算日期。
/// agentTrend 的完整桶轴。day 复用共享的 localBucketKeys（DST 安全）；
/// week 从 from 所在周一起每 7 天一桶（本地日历步进，与 SQL 的
/// 'weekday 0','-6 days' 同锚）；month 是纯 YYYY-MM 字符串数学，无时区参与。
function agentTrendBuckets(from: string, to: string, g: 'day' | 'week' | 'month'): string[] {
  if (g === 'day') return [...localBucketKeys(from, to, 'day')];

  if (g === 'week') {
    const [fy, fm, fd] = from.split('-').map(Number);
    const cursor = new Date(fy, fm - 1, fd);
    // getDay(): 0=周日 → 回退 6 天；1=周一 → 回退 0 天。
    cursor.setDate(cursor.getDate() - ((cursor.getDay() + 6) % 7));
    const out: string[] = [];
    for (;;) {
      const key = `${cursor.getFullYear()}-${pad2(cursor.getMonth() + 1)}-${pad2(cursor.getDate())}`;
      if (key > to) break;
      out.push(key);
      cursor.setDate(cursor.getDate() + 7);
    }
    return out;
  }

  const out: string[] = [];
  let [y, m] = from.slice(0, 7).split('-').map(Number);
  const end = to.slice(0, 7);
  for (;;) {
    const key = `${y}-${pad2(m)}`;
    out.push(key);
    if (key >= end) break;
    m += 1;
    if (m > 12) {
      m = 1;
      y += 1;
    }
  }
  return out;
}

function fillGaps(rows: TrendBucket[], from: string, to: string, g: Granularity): TrendBucket[] {
  if (g === 'week' || g === 'month') return rows;   // 周/月的桶键不是连续日期，交给 SQL 的结果原样返回
  const byBucket = new Map(rows.map(r => [r.bucket, r]));
  const out: TrendBucket[] = [];
  for (const key of localBucketKeys(from, to, g)) {
    out.push(byBucket.get(key) ?? { bucket: key, ...ZERO });
  }
  return out;
}
