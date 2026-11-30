import { Fragment, useCallback, useEffect, useMemo, useState } from 'react';

import type { ModelsFilter, ModelTrendResult, ModelUsageItem, WindowDeviceModel } from '../api.js';
import { StackedTrendChart, type TrendSeriesDef } from '../charts/StackedTrendChart.js';
import { DateTimeRangePicker, type DateTimeRangeValue } from '../components/ui.js';
import {
  formatCount, formatCredits, formatReportedTokens, formatTokens, formatUnknownCostNote,
  formatUsdMicros
} from '../format.js';
import { providerLabel } from '../providers.js';

type SortKey = NonNullable<ModelsFilter['sortBy']>;

/// "7/14 09:32"(本地时区)。
function formatShortDateTime(epochMs: number): string {
  const d = new Date(epochMs);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${d.getMonth() + 1}/${d.getDate()} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/// 趋势系列色:系列色 s1-s4 打头(与全应用图表一致),补两色,「其他」灰。
const SHARE_COLORS = ['var(--s1)', 'var(--s2)', 'var(--s3)', 'var(--s4)', '#ff8fa3', '#ffb26b'];
const OTHER_MODEL = '__other';

/// Top6 模型（按筛选范围 token 总量降序）+「其他」的系列定义。
function modelSeriesDefs(items: ModelUsageItem[]): TrendSeriesDef[] {
  const top = [...items].sort((a, b) => b.tokensTotal - a.tokensTotal).slice(0, 6);
  const defs = top.map((item, index) => ({ id: item.model, label: item.displayName, color: SHARE_COLORS[index] }));
  if (items.length > top.length) defs.push({ id: OTHER_MODEL, label: '其他', color: 'var(--muted)' });
  return defs;
}

export interface ModelDeviceLine {
  deviceId: string;
  deviceName: string;
  tokens: number;
  costMicros: number;
  sessions: number | null;
  daily: boolean;
}

export interface MergedModel {
  model: string;
  displayName: string;
  tokensTotal: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokenUnreportedEvents: number;
  eventsCount: number | null;
  sessionsCount: number | null;
  agents: string[];
  credits: ModelUsageItem['credits'];
  lastUsedEpochMs: number | null;
  devices: ModelDeviceLine[];
}

/// 本机结果已经按显示名筛过。其他设备没有显示名，再按模型 ID 子串补上；本机命中的模型保留全部设备行。
export function remoteRowsForSearch(local: ModelUsageItem[], remote: WindowDeviceModel[], search: string): WindowDeviceModel[] {
  const needle = search.trim().toLowerCase();
  if (needle === '') return remote;
  const matched = new Set(local.map((item) => item.model));
  return remote.filter((row) => matched.has(row.model) || row.model.toLowerCase().includes(needle));
}

/// 本机行来自 models.query，带真实会话数。其他设备只加 token 和金额，会话数留空，不写成 0。
export function mergeModelDevices(local: ModelUsageItem[], remote: WindowDeviceModel[]): MergedModel[] {
  const byModel = new Map<string, MergedModel>();
  for (const item of local) {
    byModel.set(item.model, {
      model: item.model,
      displayName: item.displayName,
      tokensTotal: item.tokensTotal,
      costUsdMicros: item.costUsdMicros,
      costUnknownEvents: item.costUnknownEvents,
      tokenUnreportedEvents: item.tokenUnreportedEvents,
      eventsCount: item.eventsCount,
      sessionsCount: item.sessionsCount,
      agents: item.agents,
      credits: item.credits,
      lastUsedEpochMs: item.lastUsedEpochMs,
      devices: [{
        deviceId: 'local',
        deviceName: '本机',
        tokens: item.tokensTotal,
        costMicros: item.costUsdMicros,
        sessions: item.sessionsCount,
        daily: false
      }]
    });
  }
  for (const row of remote) {
    let parent = byModel.get(row.model);
    if (!parent) {
      parent = {
        model: row.model,
        displayName: row.model,
        tokensTotal: 0,
        costUsdMicros: 0,
        costUnknownEvents: 0,
        tokenUnreportedEvents: 0,
        eventsCount: null,
        sessionsCount: null,
        agents: [],
        credits: [],
        lastUsedEpochMs: null,
        devices: []
      };
      byModel.set(row.model, parent);
    }
    parent.tokensTotal += row.tokens;
    parent.costUsdMicros += row.costMicros;
    const existing = parent.devices.find((device) => device.deviceId === row.deviceId);
    if (existing) {
      existing.tokens += row.tokens;
      existing.costMicros += row.costMicros;
      existing.daily = existing.daily || row.daily === true;
    } else {
      parent.devices.push({
        deviceId: row.deviceId,
        deviceName: row.deviceName || row.deviceId,
        tokens: row.tokens,
        costMicros: row.costMicros,
        sessions: null,
        daily: row.daily === true
      });
    }
  }
  return [...byModel.values()];
}

/// 模型页统计卡（跟随筛选时间段）：Token / 花费 / 模型数 / 用量第一的模型。
function ModelStatCards({
  items,
  totals
}: {
  items: MergedModel[];
  totals: { tokens: number; tokenUnreported: number; cost: number; costUnknown: number; events: number };
}) {
  const top = items.reduce<MergedModel | null>(
    (best, item) => (best === null || item.tokensTotal > best.tokensTotal ? item : best),
    null
  );
  const topShare = top !== null && totals.tokens > 0 ? (top.tokensTotal / totals.tokens) * 100 : 0;

  return (
    <div className="stats">
      <div className="stat">
        <div className="lb">Token</div>
        <div className="v num">
          {formatReportedTokens(totals.tokens, totals.tokenUnreported)}
        </div>
        <div className="sb">{formatCount(totals.events)} 条用量事件</div>
      </div>
      <div className="stat">
        <div className="lb">花费</div>
        <div className="v num" title={formatUnknownCostNote(totals.costUnknown) ?? undefined}>
          {totals.cost === 0 && totals.costUnknown > 0
            ? '未知'
            : `${formatUsdMicros(totals.cost)}${totals.costUnknown > 0 ? '†' : ''}`}
        </div>
        <div className="sb">{totals.costUnknown > 0 ? `${formatCount(totals.costUnknown)} 条事件价格未知` : '已知事件成本合计'}</div>
      </div>
      <div className="stat">
        <div className="lb">模型</div>
        <div className="v num">{formatCount(items.length)}</div>
        <div className="sb">范围内用过的模型数</div>
      </div>
      <div className="stat">
        <div className="lb">用量第一</div>
        <div className="v"><span className="mname">{top?.displayName ?? '—'}</span></div>
        <div className="sb">{top !== null ? `占总量 ${topShare.toFixed(1)}%` : '暂无用量'}</div>
      </div>
    </div>
  );
}

/// 模型 token 用量趋势直方图（Top6 + 其他）。份额堆叠小条已删
///（用户裁定 2026-07-17：与趋势图信息重复），份额看图例与统计卡。
function ModelTrendCard({ trend, series }: { trend: ModelTrendResult | null; series: TrendSeriesDef[] }) {
  const byBucket = useMemo(() => {
    if (trend === null) return new Map<string, Map<string, number>>();
    const topIds = new Set(series.map((s) => s.id));
    const m = new Map<string, Map<string, number>>();
    for (const row of trend.rows) {
      const key = topIds.has(row.model) ? row.model : OTHER_MODEL;
      let inner = m.get(row.bucket);
      if (!inner) {
        inner = new Map();
        m.set(row.bucket, inner);
      }
      inner.set(key, (inner.get(key) ?? 0) + row.tokens);
    }
    return m;
  }, [trend, series]);

  if (trend === null || trend.rows.length === 0) return null;
  return (
    <div className="card">
      <div className="chead">
        <div>
          <h2>Token 用量趋势</h2>
          <div className="desc">按日 · Top 6 模型 + 其他 · 跟随筛选</div>
        </div>
      </div>
      <StackedTrendChart
        buckets={trend.buckets}
        series={series}
        valueOf={(bucket, seriesId) => byBucket.get(bucket)?.get(seriesId) ?? 0}
        formatValue={(value) => formatTokens(value, true)}
        ariaLabel="模型 token 用量趋势直方图"
      />
    </div>
  );
}

/// 模型维度统计(项目/会话之外的第三面板):按 model_canonical 聚合,
/// 时间筛选是分钟精度——「额度刷新时刻 → 周期结束」的用量统计场景,
/// 顶部合计可用于反推套餐容量(用量 ÷ 额度消耗百分比)。
export function Models() {
  const [range, setRange] = useState<DateTimeRangeValue>({});
  const [search, setSearch] = useState('');
  const [debouncedSearch, setDebouncedSearch] = useState('');
  const [sortBy, setSortBy] = useState<SortKey>('tokens');
  const [sortDir, setSortDir] = useState<'asc' | 'desc'>('desc');
  const [items, setItems] = useState<ModelUsageItem[]>([]);
  const [remote, setRemote] = useState<WindowDeviceModel[]>([]);
  const [trend, setTrend] = useState<ModelTrendResult | null>(null);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [deviceNote, setDeviceNote] = useState<string | null>(null);
  const [deviceError, setDeviceError] = useState<string | null>(null);
  const [openModels, setOpenModels] = useState<ReadonlySet<string>>(new Set());

  useEffect(() => {
    const timer = window.setTimeout(() => setDebouncedSearch(search), 300);
    return () => window.clearTimeout(timer);
  }, [search]);

  const load = useCallback(async () => {
    try {
      const filter: ModelsFilter = {
        sortBy,
        sortDir,
        ...(range.from === undefined ? {} : { fromEpochMs: range.from.getTime() }),
        ...(range.to === undefined ? {} : { toEpochMs: range.to.getTime() }),
        ...(debouncedSearch.trim() === '' ? {} : { search: debouncedSearch.trim() })
      };
      const [result, trendResult] = await Promise.all([
        window.tokenMeter.models.query(filter),
        window.tokenMeter.models.trend(filter)
      ]);
      setItems(result.items);
      setTrend(trendResult);
      setLoadError(null);
    } catch (unknownError: unknown) {
      setLoadError(unknownError instanceof Error ? unknownError.message : '模型统计加载失败');
    }
    const deviceFilter = {
      ...(range.from === undefined ? {} : { fromEpochMs: range.from.getTime() }),
      ...(range.to === undefined ? {} : { toEpochMs: range.to.getTime() })
    };
    try {
      const devices = await window.tokenMeter.models.devices(deviceFilter);
      if (devices.error) {
        setRemote([]);
        setDeviceNote(null);
        setDeviceError(devices.error);
      } else {
        setRemote(devices.models);
        setDeviceNote(devices.note ?? null);
        setDeviceError(null);
      }
    } catch (unknownError: unknown) {
      setRemote([]);
      setDeviceNote(null);
      setDeviceError(unknownError instanceof Error ? unknownError.message : '其他设备的用量没有读到');
    }
  }, [range, debouncedSearch, sortBy, sortDir]);

  useEffect(() => {
    void load();
  }, [load]);

  // 事件驱动刷新:扫描完成(data.changed → dashboard:invalidate)后重取。
  useEffect(() => window.tokenMeter.overview.onInvalidate(() => void load()), [load]);

  const merged = useMemo(() => {
    const rows = mergeModelDevices(items, remoteRowsForSearch(items, remote, debouncedSearch));
    const direction = sortDir === 'asc' ? 1 : -1;
    const value = (row: MergedModel) => {
      if (sortBy === 'cost') return row.costUsdMicros;
      if (sortBy === 'events') return row.eventsCount ?? -1;
      if (sortBy === 'lastUsed') return row.lastUsedEpochMs ?? -1;
      return row.tokensTotal;
    };
    return rows.sort((a, b) => value(a) === value(b) ? a.model.localeCompare(b.model) : (value(a) - value(b)) * direction);
  }, [items, remote, debouncedSearch, sortBy, sortDir]);

  const totals = useMemo(
    () =>
      merged.reduce(
        (acc, item) => ({
          tokens: acc.tokens + item.tokensTotal,
          tokenUnreported: acc.tokenUnreported + item.tokenUnreportedEvents,
          cost: acc.cost + item.costUsdMicros,
          costUnknown: acc.costUnknown + item.costUnknownEvents,
          events: acc.events + (item.eventsCount ?? 0)
        }),
        { tokens: 0, tokenUnreported: 0, cost: 0, costUnknown: 0, events: 0 }
      ),
    [merged]
  );

  const onSort = (key: SortKey) => {
    if (key === sortBy) {
      setSortDir((d) => (d === 'asc' ? 'desc' : 'asc'));
    } else {
      setSortBy(key);
      setSortDir('desc');
    }
  };

  const sortClass = (key: SortKey) => `r sort${sortBy === key ? ` ${sortDir}` : ''}`;
  const filtered = range.from !== undefined || range.to !== undefined;
  const maxTokens = useMemo(() => merged.reduce((max, it) => Math.max(max, it.tokensTotal), 0), [merged]);
  const trendSeries = useMemo(() => modelSeriesDefs(items), [items]);

  return (
    <section className="view">
      <div className="vhead">
        <h1>模型</h1>
        <span className="sub">
          <b className="num">{merged.length}</b> 个模型 ·{' '}
          <b className="num">
            {formatReportedTokens(totals.tokens, totals.tokenUnreported)}
          </b> tokens ·{' '}
          <b className="num" title={formatUnknownCostNote(totals.costUnknown) ?? undefined}>
            {totals.cost === 0 && totals.costUnknown > 0
              ? '成本未知'
              : `${formatUsdMicros(totals.cost)}${totals.costUnknown > 0 ? '†' : ''}`}
          </b>
          {filtered ? ' · 筛选范围内' : ''}
        </span>
        <div className="spacer" />
      </div>

      <div className="card sess-filter-card">
        <div className="sess-filter">
          <DateTimeRangePicker ariaLabel="按时间范围筛选(精确到分钟)" value={range} onChange={setRange} />
          <div className="grow" />
          <div className="field">
            <svg width="12" height="12" viewBox="0 0 12 12" fill="none" aria-hidden="true">
              <circle cx="5" cy="5" r="3.6" stroke="var(--muted)" strokeWidth="1.4" />
              <path d="m8 8 2.6 2.6" stroke="var(--muted)" strokeWidth="1.4" strokeLinecap="round" />
            </svg>
            <input
              type="search"
              placeholder="搜索模型名"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
            />
          </div>
        </div>
      </div>

      {loadError ? <p className="status-error" role="status">模型统计加载失败：{loadError}</p> : null}
      {deviceError ? <p className="status-error" role="status">其他设备的用量没有读到，下面只显示本机：{deviceError}</p> : null}
      {deviceNote ? <p className="muted" role="note">{deviceNote}</p> : null}

      <ModelStatCards items={merged} totals={totals} />
      <ModelTrendCard trend={trend} series={trendSeries} />

      <div className="card sess-table-card">
        <div className="hscroll">
          <table className="sess-table">
            <thead>
              <tr>
                <th>模型</th>
                <th>Agent</th>
                <th className={sortClass('tokens')} onClick={() => onSort('tokens')}>Token</th>
                <th className="r">Credits</th>
                <th className={sortClass('cost')} onClick={() => onSort('cost')}>成本</th>
                <th className="r">会话</th>
                <th className={`${sortClass('events')} hide-sm`} onClick={() => onSort('events')}>事件</th>
                <th className={sortClass('lastUsed')} onClick={() => onSort('lastUsed')}>最近使用</th>
              </tr>
            </thead>
            <tbody>
              {merged.map((item) => {
                const unknownNote = formatUnknownCostNote(item.costUnknownEvents);
                const open = openModels.has(item.model);
                return (
                  <Fragment key={item.model}>
                    <tr>
                      <td>
                        <button
                          type="button"
                          aria-expanded={open}
                          aria-label={`${item.displayName} 各设备`}
                          onClick={() => setOpenModels((current) => {
                            const next = new Set(current);
                            if (next.has(item.model)) next.delete(item.model);
                            else next.add(item.model);
                            return next;
                          })}
                        >
                          {open ? '▾' : '▸'}
                        </button>
                        <span className="mname" title={item.displayName === item.model ? undefined : `原始模型 ID：${item.model}`}>
                          {item.displayName}
                        </span>
                      </td>
                      <td>
                        <span className="t2">
                          {item.agents.length > 0 ? item.agents.map((agent) => providerLabel(agent)).join(' · ') : '—'}
                        </span>
                      </td>
                      <td
                        className="r num"
                        title={item.tokensTotal === 0 && item.tokenUnreportedEvents === 0 && item.credits.length > 0
                            ? '上游明确上报 Token 为 0；Credits 是独立用量单位'
                            : undefined}
                      >
                        <span className="rowbar">
                          <span>
                            {formatReportedTokens(item.tokensTotal, item.tokenUnreportedEvents)}
                          </span>
                          <i style={{ width: `${maxTokens > 0 ? (item.tokensTotal / maxTokens) * 100 : 0}%` }} />
                        </span>
                      </td>
                      <td className="r">
                        {item.credits.length > 0 ? (
                          <div className="model-credit-stack">
                            {item.credits.map((credit) => (
                              <div key={credit.providerId} title={`${formatCount(credit.creditEvents)} 条 Credits 事件`}>
                                <span className="t2">{providerLabel(credit.providerId)}</span>{' '}
                                <span className="num">{formatCredits(credit.creditsPicos)}</span>
                              </div>
                            ))}
                          </div>
                        ) : '—'}
                      </td>
                      <td className="r num" title={unknownNote ? `部分事件价格未知（${unknownNote}）` : undefined}>
                        {item.costUsdMicros === 0 && item.costUnknownEvents > 0
                          ? '未知'
                          : `${formatUsdMicros(item.costUsdMicros)}${unknownNote ? '†' : ''}`}
                      </td>
                      <td className="r num">{item.sessionsCount === null ? '—' : formatCount(item.sessionsCount)}</td>
                      <td className="r num hide-sm">{item.eventsCount === null ? '—' : formatCount(item.eventsCount)}</td>
                      <td className="r num">{item.lastUsedEpochMs === null ? '—' : formatShortDateTime(item.lastUsedEpochMs)}</td>
                    </tr>
                    {open ? item.devices.map((device) => (
                      <tr key={`${item.model}:${device.deviceId}`}>
                        <td className="t2">{device.deviceName}{device.daily ? ' · 按天' : ''}</td>
                        <td />
                        <td className="r num">{formatTokens(device.tokens, true)}</td>
                        <td />
                        <td className="r num">{formatUsdMicros(device.costMicros)}</td>
                        <td className="r num">{device.sessions === null ? '—' : formatCount(device.sessions)}</td>
                        <td className="r hide-sm" />
                        <td />
                      </tr>
                    )) : null}
                  </Fragment>
                );
              })}
              {merged.length === 0 && !loadError ? (
                <tr><td colSpan={8} className="muted sess-empty">该时间范围内没有模型用量。</td></tr>
              ) : null}
            </tbody>
          </table>
        </div>
      </div>
    </section>
  );
}
