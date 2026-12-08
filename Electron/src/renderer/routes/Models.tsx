import { ChevronDown } from 'lucide-react';
import { Fragment, useCallback, useEffect, useState } from 'react';
import type { ModelUsageItem, WindowDeviceModel } from '../api.js';
import { UsageStack } from '../charts/UsageStack.js';
import { ProviderBrandMark } from '../components/ProviderBrandMark.js';
import { Button } from '../components/ui/button.js';
import { Pagination } from '../components/ui/pagination.js';
import { usageEpochs } from '../components/ui/date-time-range.js';
import { useI18n } from '../i18n/index.js';
import { providerLabel } from '../providers.js';
import { useAnalyticsData, type AnalyticsScope } from './analyticsScope.js';
import { trendBucket } from './AnalyticsOverview.js';

export interface ModelDeviceLine {
  deviceId: string;
  deviceName: string;
  tokens: number;
  costMicros: number;
  sessions: number | null;
  daily: boolean;
  unknownCost?: number;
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
        deviceName: 'local',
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
    parent.costUnknownEvents += row.costUnknownEvents ?? 0;
    if (row.provider && !parent.agents.includes(row.provider)) parent.agents = [...parent.agents, row.provider];
    const existing = parent.devices.find((device) => device.deviceId === row.deviceId);
    if (existing) {
      existing.tokens += row.tokens;
      existing.costMicros += row.costMicros;
      if (row.costUnknownEvents !== undefined) existing.unknownCost = (existing.unknownCost ?? 0) + row.costUnknownEvents;
      existing.daily = existing.daily || row.daily === true;
    } else {
      parent.devices.push({
        deviceId: row.deviceId,
        deviceName: row.deviceName || row.deviceId,
        tokens: row.tokens,
        costMicros: row.costMicros,
        sessions: null,
        daily: row.daily === true,
        unknownCost: row.costUnknownEvents
      });
    }
  }
  return [...byModel.values()];
}

const other = '__other';
const PAGE_SIZE = 20;

export function Models({ context }: { context: AnalyticsScope }) {
  const { t, n, tokens, money, percent, time } = useI18n();
  const { filter, range, multi, local, scope, revision } = context;
  const [expanded, setExpanded] = useState<string>();
  const [page, setPage] = useState(0);
  const [sort, setSort] = useState<{ key: 'tokensTotal' | 'costUsdMicros' | 'sessionsCount' | 'lastUsedEpochMs'; descending: boolean }>({
    key: 'tokensTotal', descending: true,
  });
  useEffect(() => { setPage(0); setExpanded(undefined); }, [filter, scope]);
  const showLocal = local || scope === 'all';
  const showRemote = multi && !local;
  const load = useCallback(async () => {
    const { models } = window.tokenMeter;
    const epochs = usageEpochs(range);
    const localFilter = { ...epochs, allTime: filter.allTime, providerId: filter.providerId, search: filter.search };
    const [result, trend, remote] = await Promise.all([
      showLocal ? models.query(localFilter) : undefined,
      showLocal ? models.trend(localFilter) : undefined,
      showRemote ? models.devices(epochs).catch(() => undefined) : undefined,
    ]);
    const items = result?.items ?? [];
    const rows = remoteRowsForSearch(items, remote?.models ?? [], filter.search ?? '').filter((row) =>
      (scope === 'all' || scope === row.deviceId) && (!filter.providerId || row.provider === filter.providerId));
    return { items, trend, rows, remoteMissing: showRemote && (!remote || !!remote.error) };
  }, [filter, range, showLocal, showRemote, scope]);
  const { value, failed } = useAnalyticsData(load, revision);
  const rows = mergeModelDevices(value?.items ?? [], value?.rows ?? []).sort((a, b) => {
    const direction = sort.descending ? -1 : 1;
    return direction * ((a[sort.key] ?? -1) - (b[sort.key] ?? -1));
  });
  const localByModel = new Map(value?.items.map((item) => [item.model, item]));
  const top = [...(value?.items ?? [])].sort((a, b) => b.tokensTotal - a.tokensTotal).slice(0, 6);
  const topIds = new Set(top.map((item) => item.model));
  const series = top.map((item, index) => ({ id: item.model, label: item.displayName, color: 'var(--s' + (index + 1) + ')' }));
  if ((value?.items.length ?? 0) > top.length) series.push({ id: other, color: 'var(--fg-muted)', label: t('modelOther') });
  const days = value?.trend?.buckets.length ?? 0;
  const grain = days > 730 ? 'month' : days > 100 ? 'week' : 'day';
  const buckets = [...new Set(value?.trend?.buckets.map((date) => trendBucket(date, grain)))];
  const plotted = value?.trend?.rows.map((row) => ({
    bucket: trendBucket(row.bucket, grain), value: row.tokens, series: topIds.has(row.model) ? row.model : other,
  })) ?? [];
  const total = rows.reduce((sum, row) => sum + row.tokensTotal, 0);
  const currentPage = Math.min(page, Math.max(0, Math.ceil(rows.length / PAGE_SIZE) - 1));
  const oneDay = !!range.start && range.start === range.end;
  return <>
    {(failed || value?.remoteMissing) && <p role="status" className="tm-state tm-warn">{t('loadFailed')}</p>}
    <section className="tm-panel">
      <div className="tm-section-head"><h2>{t('modelTrend')}</h2>{showRemote && showLocal && <span className="tm-badge">{t('localOnly')}</span>}</div>
      {buckets.length ? <UsageStack buckets={buckets} rows={plotted} series={series} label={t('modelTrend')} format={(number) => tokens(number, grain === 'day')} />
        : <p className="tm-state">{!value && !failed ? t('loading') : t('noUsageRows')}</p>}
    </section>
    <section className="tm-panel">
      <div className="tm-section-head"><h2>{t('modelTable')}</h2>
        {showRemote && <span className="tm-badge">{t('coverageLocal')}</span>}
        {value?.rows.some((row) => row.daily) && <span className="tm-badge">{t('dailyPrecision')}</span>}
      </div>
      {!!rows.length ? <div className="tm-table-frame tm-analysis-table"><table>
        <thead><tr><th>{t('model')}</th><th>Agent</th>
          <th><SortButton column="tokensTotal" label={t('tokens')} /></th><th>{t('cacheHit')}</th>
          <th><SortButton column="costUsdMicros" label={t('spend')} /></th>
          <th><SortButton column="sessionsCount" label={t('sessions')} /></th>
          <th><SortButton column="lastUsedEpochMs" label={t('lastUsed')} /></th>
        </tr></thead>
        <tbody>{rows.slice(currentPage * PAGE_SIZE, (currentPage + 1) * PAGE_SIZE).map((row) => {
          const info = localByModel.get(row.model);
          const share = total > 0 ? Math.min(1, row.tokensTotal / total) : 0;
          const open = expanded === row.model;
          return <Fragment key={row.model}><tr>
            <td>{showRemote
              ? <button type="button" className="tm-table-title" title={row.displayName} aria-expanded={open}
                onClick={() => setExpanded(open ? undefined : row.model)}>{row.displayName}<ChevronDown size={12} /></button>
              : <strong className="tm-table-title" title={row.displayName}>{row.displayName}</strong>}</td>
            <td><span className="tm-inline">{row.agents[0] && <ProviderBrandMark providerId={row.agents[0]} />}<span className="truncate" title={row.agents.map((item) => providerLabel(item)).join(', ')}>
              {row.agents.length ? row.agents.map((item) => providerLabel(item)).join(', ') : t('dash')}
            </span></span></td>
            <td title={row.tokenUnreportedEvents ? t('unknownTokens', { count: row.tokenUnreportedEvents }) : undefined}>
              {row.tokensTotal || !row.tokenUnreportedEvents ? tokens(row.tokensTotal, oneDay) : t('dash')}{row.tokenUnreportedEvents ? ' †' : ''}
              <span className="tm-share" aria-label={percent(share)}><span style={{ transform: 'scaleX(' + share + ')' }} /></span></td>
            <td>{info?.cacheHit != null ? percent(info.cacheHit) : t('dash')}
              {info?.cacheRead != null && <small className="tm-table-caption">{t('cacheRead')} {tokens(info.cacheRead, oneDay)}</small>}</td>
            <td title={row.costUnknownEvents ? t('unknownPrice', { count: row.costUnknownEvents }) : undefined}>
              {row.costUsdMicros || !row.costUnknownEvents ? money(row.costUsdMicros) : t('dash')}{row.costUnknownEvents ? ' †' : ''}</td>
            <td>{row.sessionsCount == null ? t('dash') : n(row.sessionsCount)}</td>
            <td>{row.lastUsedEpochMs == null ? t('dash') : time(row.lastUsedEpochMs)}</td>
          </tr>{open && <tr><td colSpan={7}>
            <div className="tm-model-devices tm-view-in">
              {row.devices.map((device) => <div key={device.deviceId} className="tm-inline">
                <span title={device.deviceName} className="truncate">{device.deviceId === 'local' ? t('localOnly') : device.deviceName}</span>
                <span>{tokens(device.tokens, oneDay)}</span>
                <span>{device.costMicros || !device.unknownCost ? money(device.costMicros) : t('dash')}{device.unknownCost ? ' †' : ''}</span>
                <span className="tm-muted">{device.daily ? t('analyticsDay') : ''}</span>
              </div>)}
            </div>
          </td></tr>}</Fragment>;
        })}</tbody>
      </table></div> : <p className="tm-state">{value ? t('noUsageRows') : t('loading')}</p>}
      <Pagination page={currentPage} pageSize={PAGE_SIZE} total={rows.length} onPageChange={(next) => {
        setPage(next);
        setExpanded(undefined);
      }} />
    </section>
  </>;

  function SortButton({ column, label }: { column: typeof sort.key; label: string }) {
    return <Button variant="ghost" size="sm" aria-pressed={sort.key === column}
      onClick={() => { setSort({ key: column, descending: sort.key !== column || !sort.descending }); setPage(0); }}>{label}</Button>;
  }
}
