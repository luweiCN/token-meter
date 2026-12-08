import { ChevronRight } from 'lucide-react';
import { useCallback, useState } from 'react';
import type { DeviceReport, ModelUsageItem, ProjectCard, SessionTrendResult } from '../api.js';
import { YearHeatmap, type HeatmapMetric } from '../charts/YearHeatmap.js';
import { UsageStack } from '../charts/UsageStack.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { usageEpochs } from '../components/ui/date-time-range.js';
import { useI18n } from '../i18n/index.js';
import type { MessageKey } from '../i18n/messages.js';
import { providerColor, providerLabel } from '../providers.js';
import { useAnalyticsData, type AnalyticsScope } from './analyticsScope.js';
import { localDay } from './overviewScopes.js';
import { projectGroups } from './projectGroups.js';

const metrics = [
  { value: 'tokens', key: 'tokens' }, { value: 'costUsdMicros', key: 'spend' },
  { value: 'sessions', key: 'sessions' }, { value: 'events', key: 'events' },
] as const;
type Grain = 'day' | 'week' | 'month';

export function trendBucket(date: string, grain: Grain) {
  if (grain === 'month') return date.slice(0, 7) + '-01';
  if (grain === 'day') return date;
  const start = new Date(date + 'T12:00:00');
  start.setDate(start.getDate() - (start.getDay() + 6) % 7);
  return localDay(start);
}

interface AnalysisPayload {
  trend?: SessionTrendResult;
  projects: ProjectCard[];
  models: ModelUsageItem[];
  report?: DeviceReport;
}

export function AnalyticsOverview({ context, onOpen }: {
  context: AnalyticsScope; onOpen: (view: 'projects' | 'models', search?: string) => void;
}) {
  const i18n = useI18n();
  const { t, n, tokens, money } = i18n;
  const { filter, range, scope, local, multi, revision } = context;
  const showRemote = multi && !local && (!filter.search || scope !== 'all');
  const showLocal = local || scope === 'all';
  const [metric, setMetric] = useState<Exclude<HeatmapMetric, 'events'>>('tokens');
  const [heat, setHeat] = useState<HeatmapMetric>('tokens');
  const [grain, setGrain] = useState<Grain>('day');
  const readAnnual = useCallback(() => window.tokenMeter.overview.query(), []);
  const { value: annual } = useAnalyticsData(readAnnual, revision);
  const load = useCallback(async (): Promise<AnalysisPayload> => {
    const { models, projects, sessions, devices } = window.tokenMeter;
    const [localModels, localProjects, trend, report] = await Promise.all([
      showLocal ? models.query({ ...usageEpochs(range), search: filter.search, providerId: filter.providerId }) : undefined,
      showLocal ? projects.list(filter) : [],
      showLocal ? sessions.trend(filter) : undefined,
      showRemote ? devices.query(scope === 'all' ? '' : scope, range.start ?? '', range.end).catch(() => undefined) : undefined,
    ]);
    return { models: localModels?.items ?? [], projects: localProjects, trend, report };
  }, [scope, filter, range, showRemote, showLocal]);
  const { value, failed } = useAnalyticsData(load, revision);
  const localRows = value?.trend?.rows ?? [];
  const oneDay = !!range.start && range.start === range.end;
  const selectedAgents = value?.report?.agents.filter((row) =>
    (!filter.providerId || row.agent === filter.providerId) &&
    (!filter.search || row.model.toLowerCase().includes(filter.search.toLowerCase())));
  const restricted = filter.providerId || filter.search;
  const tokensTotal = showRemote ? selectedAgents && (restricted ?
    selectedAgents.reduce((sum, row) => sum + row.input + row.output + row.cacheRead + row.cacheWrite, 0) : value?.report?.tokens)
    : value && localRows.reduce((sum, row) => sum + row.tokens, 0);
  const cost = showRemote ? selectedAgents && (restricted ?
    selectedAgents.reduce((sum, row) => sum + row.costMicros, 0) : value?.report?.costMicros)
    : value && localRows.reduce((sum, row) => sum + row.costUsdMicros, 0);
  const unknownPrice = showRemote ? selectedAgents && (restricted ?
    selectedAgents.reduce((sum, row) => sum + row.unknownCost, 0) : value?.report?.unknownCost)
    : localRows.reduce((sum, row) => sum + (row.costUnknownEvents ?? 0), 0);
  const unknownTokens = showRemote ? selectedAgents && (restricted ?
    selectedAgents.reduce((sum, row) => sum + row.unknownTokens, 0) : value?.report?.unknownTokens)
    : localRows.reduce((sum, row) => sum + row.tokenUnreportedEvents, 0);
  const active = value?.trend ? new Set(localRows.map((row) => row.bucket)).size : undefined;
  const span = range.start && range.end
    ? Math.round((Date.parse(range.end) - Date.parse(range.start)) / 86_400_000) + 1
    : value?.trend?.buckets.length;
  const grouping = grain;
  const buckets = [...new Set(value?.trend?.buckets.map((day) => trendBucket(day, grouping)))];
  const series = [...new Set(localRows.map((row) => row.providerId))].map((id) => ({
    id, label: id === '__other' ? t('otherAgent') : providerLabel(id), color: providerColor(id),
  }));
  const plotted = localRows.map((row) => ({ bucket: trendBucket(row.bucket, grouping), series: row.providerId, value: row[metric] }));
  const fmt = metric === 'tokens' ? (number: number) => tokens(number, grouping === 'day') : metric === 'costUsdMicros' ? money : n;
  const topProjects = projectGroups(value?.projects ?? [], true).sort((a, b) => b.tokensTotal - a.tokensTotal).slice(0, 5);
  const topModels = (showRemote && selectedAgents
    ? Object.values(selectedAgents.reduce<Record<string, { name: string; tokens: number }>>((acc, row) => {
      const item = acc[row.model] ?? { name: row.model, tokens: 0 };
      item.tokens += row.input + row.output + row.cacheRead + row.cacheWrite;
      return { ...acc, [row.model]: item };
    }, {}))
    : value?.models.map((row) => ({ name: row.displayName, tokens: row.tokensTotal })) ?? [])
    .sort((a, b) => b.tokens - a.tokens).slice(0, 5);
  const kpis: { key: MessageKey; value?: number; format: (number: number) => string; note?: string }[] = [
    { key: 'periodTokens', value: tokensTotal || !unknownTokens ? tokensTotal : undefined,
      format: (number) => tokens(number, oneDay), note: unknownTokens ? t('unknownTokens', { count: unknownTokens }) : undefined },
    { key: 'periodSpend', value: cost || !unknownPrice ? cost : undefined, format: money,
      note: unknownPrice ? t('unknownPrice', { count: unknownPrice }) : undefined },
    { key: 'activeDays', value: active, format: n,
      note: showRemote && showLocal ? t('localOnly') : undefined },
    { key: 'dailyTokens', value: tokensTotal !== undefined && span ? tokensTotal / span : undefined,
      format: (number) => tokens(number, true) },
  ];

  return <>
    {failed && <p role="status" className="tm-state tm-warn">{t('loadFailed')}</p>}
    <div className="tm-analysis-kpis">
      {kpis.map(({ key, value, format, note }, index) => <section className="tm-panel" key={key}>
        <span className="tm-muted">{t(key)}</span>
        <AnimatedMetric value={value} format={format} className={'tm-analysis-metric' + (index === 0 ? ' tm-accent' : '')} />
        {note && <small className={index < 2 ? 'tm-warn' : 'tm-muted'}>{note}</small>}
      </section>)}
    </div>
    {showRemote && (filter.fromEpochMs !== undefined || filter.toEpochMs !== undefined) && <p className="tm-muted">{t('dailyPrecision')}</p>}
    <section className="tm-panel" aria-label={t('analyticsTrend')}>
      <div className="tm-section-head">
        <h2>{t('analyticsTrend')}</h2>
        {multi && showLocal && <span className="tm-badge">{t('localOnly')}</span>}
        <div className="tm-spacer" />
        <Tabs.Root value={metric} onValueChange={(value) => setMetric(value as typeof metric)}>
          <TabList label={t('analyticsTrend')} options={metrics.slice(0, 3).map(({ value, key }) => ({ value, label: t(key) }))} />
        </Tabs.Root>
        <Tabs.Root value={grouping} onValueChange={(value) => setGrain(value as Grain)}>
          <TabList label={t('dateRange')} options={[
            { value: 'day', label: t('analyticsDay') },
            { value: 'week', label: t('analyticsWeek') }, { value: 'month', label: t('analyticsMonth') },
          ]} />
        </Tabs.Root>
      </div>
      {buckets.length ? <UsageStack key={metric + grouping} buckets={buckets} rows={plotted} series={series} format={fmt} label={t('analyticsTrend')} />
        : <p className="tm-state">{!value && !failed ? t('loading') : t('noUsageRows')}</p>}
    </section>
    <section className="tm-panel" aria-label={t('yearActivity')}>
      <div className="tm-section-head">
        <h2>{t('yearActivity')}</h2>
        {multi && <span className="tm-badge">{t('localOnly')}</span>}
        <div className="tm-spacer" />
        <Tabs.Root value={heat} onValueChange={(value) => setHeat(value as HeatmapMetric)}>
          <TabList label={t('yearActivity')} options={metrics.map(({ value, key }) => ({ value, label: t(key) }))} />
        </Tabs.Root>
      </div>
      {annual?.dataState === 'ready' ? <YearHeatmap days={annual.heatmap} lastDay={annual.heatmapLastDay} metric={heat} multi={multi} />
        : <p className="tm-state">{annual ? t('noUsage') : t('loading')}</p>}
    </section>
    <div className="tm-analysis-ranks">
      <Rank title="topModels" items={topModels} total={tokensTotal} onOpen={(name) => onOpen('models', name)} />
      <Rank title="topProjects" items={topProjects.map((item) => ({ name: item.displayName, tokens: item.tokensTotal, worktrees: item.worktrees }))}
        local={multi} total={localRows.reduce((sum, row) => sum + row.tokens, 0)} onOpen={(name) => onOpen('projects', name)} />
    </div>
  </>;
}

function Rank({ title, items, total, local, onOpen }: {
  title: 'topModels' | 'topProjects'; items: { name: string; tokens: number; worktrees?: number }[];
  total?: number; local?: boolean; onOpen: (name?: string) => void;
}) {
  const { t, tokens, percent } = useI18n();
  return <section className="tm-panel">
    <div className="tm-section-head"><h2>{t(title)}</h2>{local && <span className="tm-badge">{t('localOnly')}</span>}
      <Button variant="ghost" size="sm" onClick={() => onOpen()}>{t('allSessions')}<ChevronRight /></Button>
    </div>
    {items.map((item) => {
      const share = total ? Math.min(1, item.tokens / total) : 0;
      return <button type="button" className="tm-rank-row" onClick={() => onOpen(item.name)} key={item.name}>
        <span className="truncate" title={item.name}>{item.name}</span>
        {!!item.worktrees && <span className="tm-badge truncate">{t('worktreesMerged', { count: item.worktrees })}</span>}
        <span className="tm-share" aria-label={percent(share)}><span style={{ transform: 'scaleX(' + share + ')' }} /></span>
        <strong>{tokens(item.tokens)}</strong>
      </button>;
    })}
    {!items.length && <p className="tm-state">{t('noUsageRows')}</p>}
  </section>;
}
