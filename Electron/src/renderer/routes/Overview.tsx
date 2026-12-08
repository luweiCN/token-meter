import { ArrowRight, RefreshCw } from 'lucide-react';
import { useCallback, useEffect, useRef, useState } from 'react';
import { sessionEventState } from '../../shared/liveSession.js';
import type { ActivityRow, MenubarWindowOrder, OverviewPayload, SessionStateEvent, SubagentRow } from '../api.js';
import { UsageStack } from '../charts/UsageStack.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { Choice } from '../components/ui/choice.js';
import { Sheet } from '../components/ui/sheet.js';
import { useAutoRefresh } from '../hooks/useAutoRefresh.js';
import { useI18n } from '../i18n/index.js';
import { providerLabel } from '../providers.js';
import { ProviderQuotaCard } from './ProviderQuotaCard.js';
import { overviewQuotaWindow, quotaSelection, quotaTitle, type ProviderQuota } from './quotaData.js';
import { QuotaWindowSheet } from './QuotaWindowSheet.js';
import { localUsage, useDeviceOverview, type DeviceInventory, type UsageAmount, type UsageSummary } from './overviewScopes.js';

function patchSession(payload: OverviewPayload, event: SessionStateEvent): OverviewPayload {
  const rail = payload.sessionRail;
  if (!rail) return payload;
  const state = sessionEventState[event.event];
  const index = rail.findIndex((row) => row.sourceKind === event.sourceKind && row.sourceSessionKey === event.sessionKey);
  if (index === -1 || rail[index].state === state) return payload;
  return { ...payload, sessionRail: rail.map((row, at) => at === index ? { ...row, state } : row) };
}

export function Overview({ inventory, inventoryPending = false, quotas, windowOrder = 'longFirst', onOpenQuota, onOpenSessions, onOpenAnalytics, intervalMs = 60_000 }: {
  inventory?: DeviceInventory; inventoryPending?: boolean; quotas: ProviderQuota[]; windowOrder?: MenubarWindowOrder;
  onOpenQuota: () => void; onOpenSessions: () => void; onOpenAnalytics: () => void; intervalMs?: number;
}) {
  const i18n = useI18n();
  const [data, setData] = useState<OverviewPayload>();
  const [updatedAt, setUpdatedAt] = useState<number>();
  const [failed, setFailed] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [scope, setScope] = useState('all');
  const [selectedWindow, setSelectedWindow] = useState<string>();
  const queued = useRef<SessionStateEvent[] | null>(null);
  const devices = inventory?.report.devices ?? [];
  const multi = devices.length > 1;
  const scopeValue = scope === 'all' || scope === 'local' || devices.some(({ id }) => id === scope) ? scope : 'all';
  const showRemote = multi && scopeValue !== 'local';
  const remote = useDeviceOverview(inventory, showRemote, scopeValue === 'all' ? '' : scopeValue);
  const load = useCallback(async () => {
    const overview = window.tokenMeter.overview;
    queued.current = [];
    try {
      const report = await overview.query();
      setData((queued.current ?? []).reduce(patchSession, report));
      setUpdatedAt(Date.now());
      setFailed(false);
    } catch {
      setFailed(true);
    } finally {
      queued.current = null;
    }
  }, []);
  const reload = useAutoRefresh(load, { intervalMs });

  useEffect(() => window.tokenMeter.overview.onInvalidate(() => void reload()), [reload]);
  useEffect(() => window.tokenMeter.overview.onSessionEvent((event) => {
    queued.current?.push(event);
    setData((last) => last && patchSession(last, event));
  }), []);

  async function refresh(rescan = false) {
    setRefreshing(true);
    try {
      if (rescan) await window.tokenMeter.index.startFullReindex();
      else await window.tokenMeter.index.scanNow?.();
      await reload();
    } catch {
      setFailed(true);
    } finally {
      setRefreshing(false);
    }
  }

  const ready = data?.dataState === 'ready' ? data : undefined;
  const summary = showRemote ? remote.summary : ready && localUsage(ready);
  const shownDevices = showRemote ? devices.filter((device) => scopeValue === 'all' || device.id === scopeValue) : [];
  const now = Date.now();
  const quotaAccounts = quotas.flatMap((quota) => quota.primary.map((account) => ({ quota, account })));
  const selection = quotaAccounts.find(({ account }) => account.windows.some((window) => quotaSelection(account, window.id) === selectedWindow));
  const currentWindow = selection?.account.windows.find((window) => quotaSelection(selection.account, window.id) === selectedWindow);
  const quotaCards = quotaAccounts.flatMap(({ quota, account }) => {
    const item = overviewQuotaWindow(account, now);
    return item ? [{ quota, account, item }] : [];
  });

  return <section className="tm-view">
    <header className="tm-topbar">
      <h1>{i18n.t('overview')}</h1>
      {updatedAt !== undefined && <time className="tm-muted whitespace-nowrap">{i18n.time(updatedAt)}</time>}
      <div className="grow" />
      {multi && <Choice label={i18n.t('deviceScope')} value={scopeValue} onChange={setScope} options={[
        { value: 'all', label: i18n.t('allDevices', { count: devices.length }) },
        { value: 'local', label: i18n.t('localOnly') },
        ...devices.filter((device) => !device.local).map(({ id, name }) => ({ value: id, label: name })),
      ]} />}
      <Button size={multi ? 'icon-sm' : 'sm'} variant="outline" aria-label={i18n.t('refresh')}
        disabled={refreshing} onClick={() => void refresh()}><RefreshCw className={refreshing ? 'tm-spin' : ''} />
        {!multi && i18n.t('refresh')}
      </Button>
    </header>
    <div className="tm-content tm-overview-body">
      {(failed || remote.failed) && <p className="tm-warn" role="status">{i18n.t('loadFailed')}</p>}
      {shownDevices.some(({ partialSources, observed }) => partialSources || now - observed * 1_000 > 600_000) && <div className="tm-device-notes">
        {shownDevices.flatMap(({ id, name, observed, partialSources }) => [
          now - observed * 1_000 > 600_000 ? <span key={id} className="tm-badge" data-tone="warn">
            {i18n.t('deviceDelayed', { name, time: observed > 0 ? i18n.time(observed * 1_000) : i18n.t('dash') })}
          </span> : null,
          partialSources ? <span key={id + '-partial'} className="tm-badge" data-tone="warn">{i18n.t('devicePartial', { name })}</span> : null,
        ])}
      </div>}
      {summary ? <div className="tm-kpi-grid">
        <div className="tm-panel tm-hero">
          <div className="tm-inline tm-hero-top">
            <h2><i className="tm-provider-dot" />{i18n.t('today')}</h2><div className="grow" />
            {summary.todaySessions !== undefined && <span>{i18n.t('mainSessions', { count: summary.todaySessions })}</span>}
            {summary.cacheHit !== undefined && <span>{i18n.t('cacheHit')} {i18n.percent(summary.cacheHit)}</span>}
          </div>
          <div className="tm-inline">
            <AnimatedMetric className="tm-hero-number tm-token tm-mono" value={reportedTokens(summary.today)} format={(value) => i18n.tokens(value, true)} />
            {summary.today && summary.yesterday !== undefined && summary.yesterday > 0 && !summary.today.unknownTokens &&
              <span className="tm-badge" data-tone={summary.today.tokens >= summary.yesterday ? 'ok' : 'muted'}>
                {i18n.t(summary.sameTime ? 'yesterdaySameTime' : 'yesterdayComparison', {
                  value: i18n.signedPercent(summary.today.tokens / summary.yesterday - 1),
                })}
              </span>}
          </div>
          <Spend amount={summary.today} hero />
        </div>
        <SummaryTile title={i18n.t('week')} amount={summary.week} />
        <SummaryTile title={i18n.t('month')} amount={summary.month} />
        <SummaryTile title={i18n.t('lifetime')} amount={summary.total}
          sessions={!showRemote || scopeValue === 'all' ? ready?.kpis.totalSessions : undefined}
          sessionNote={showRemote ? i18n.t(scopeValue === 'all' ? 'localOnly' : 'remoteSessionsUnavailable') : undefined} />
      </div> : !data && !failed ? <div className="tm-skeleton" role="status" aria-label={i18n.t('loading')} /> : (
        <div className="tm-panel tm-inline">
          <span>{i18n.t(data?.dataState === 'needs-reindex' ? 'reindexNeeded' : 'noUsage')}</span>
          {data?.dataState === 'needs-reindex' && <Button size="sm" variant="outline" disabled={refreshing}
            onClick={() => void refresh(true)}>{i18n.t('reindex')}</Button>}
        </div>
      )}
      <section>
        <div className="tm-section-head"><h2>{i18n.t('accountQuotas')}</h2>
          <SectionLink onClick={() => onOpenQuota()}>{i18n.t('quotaLink')}</SectionLink>
        </div>
        {quotaCards.length ? <div className="tm-card-grid">
          {quotaCards.map(({ quota, account, item }) => {
            const key = quotaSelection(account, item.id);
            return <ProviderQuotaCard key={key} account={account} window={item} title={quotaTitle(quota, account)}
              plan={item.modelPlan} now={now} quick selected={key === selectedWindow} onOpen={() => setSelectedWindow(key)} />;
          })}
        </div> : <p className="tm-panel tm-muted">{i18n.t('noQuotas')}</p>}
        {selection && currentWindow && <QuotaWindowSheet account={selection.account}
          accountCount={selection.quota.primary.length + selection.quota.other.length}
          title={quotaTitle(selection.quota, selection.account)} selected={currentWindow} estimate={currentWindow.modelPlan} windowOrder={windowOrder}
          open onSelect={(id) => setSelectedWindow(quotaSelection(selection.account, id))} onClose={() => setSelectedWindow(undefined)} />}
      </section>
      {data && <LiveStrip sessions={data.sessionRail ?? []} todayCount={ready?.kpis.todaySessions}
        multi={multi} now={now} onOpenSessions={onOpenSessions} />}
      {summary && <UsagePulse days={inventoryPending ? undefined : summary.days} failed={remote.failed} onOpenAnalytics={onOpenAnalytics} />}
    </div>
  </section>;
}

function reportedTokens(amount?: UsageAmount) {
  return amount && (amount.tokens > 0 || amount.unknownTokens === 0) ? amount.tokens : undefined;
}

function Spend({ amount, hero }: { amount?: UsageAmount; hero?: boolean }) {
  const i18n = useI18n();
  const known = amount && (amount.cost !== 0 || !amount.unknownCost) ? amount.cost : undefined;
  return <div className="tm-spend">
    {hero && <span className="tm-muted">{i18n.t('daySpend')}</span>}
    <AnimatedMetric className="tm-cost tm-mono" value={known} format={(value) => i18n.t('estimate', { amount: i18n.money(value) })} />
    <span className={hero ? 'tm-badge' : 'tm-cost'} data-tone="cost">{i18n.t('apiEquivalent')}</span>
    {Boolean(amount?.unknownCost) && <span className="tm-badge" data-tone="warn">
      {i18n.t('unknownPrice', { count: amount!.unknownCost })}</span>}
    {Boolean(amount?.unknownTokens) && <span className="tm-badge" data-tone="warn">
      {i18n.t('unknownTokens', { count: amount!.unknownTokens })}</span>}
  </div>;
}

function SummaryTile({ title, amount, sessions, sessionNote }: {
  title: string; amount?: UsageAmount; sessions?: number; sessionNote?: string;
}) {
  const i18n = useI18n();
  return <div className="tm-panel tm-summary">
    <h2>{title}</h2>
    <AnimatedMetric value={reportedTokens(amount)} className="tm-summary-number tm-mono" format={i18n.tokens} />
    <Spend amount={amount} />
    {sessions !== undefined && <small className="tm-muted">
      {i18n.t('mainSessions', { count: sessions })}{sessionNote ? ' · ' + sessionNote : ''}
    </small>}
    {sessions === undefined && amount && sessionNote && <small className="tm-muted">{sessionNote}</small>}
  </div>;
}

function SectionLink({ children, onClick }: { children: string; onClick: () => void }) {
  return <Button size="xs" variant="ghost" className="tm-token" onClick={onClick}>{children}<ArrowRight /></Button>;
}

function LiveStrip({ sessions, todayCount, multi, now, onOpenSessions }: {
  sessions: ActivityRow[]; todayCount?: number; multi: boolean; now: number; onOpenSessions: () => void;
}) {
  const i18n = useI18n();
  const [detail, setDetail] = useState<{ session: ActivityRow; rows?: SubagentRow[]; failed?: boolean }>();
  const active = sessions.filter(({ state }) => state !== 'ended');
  const last = sessions.reduce<ActivityRow | undefined>((latest, item) =>
    !latest || item.msSinceLastEvent < latest.msSinceLastEvent ? item : latest, undefined);

  function openBreakdown(session: ActivityRow) {
    setDetail({ session });
    window.tokenMeter.overview.subagentBreakdown(session.sessionId).then(
      (rows) => setDetail((current) => current?.session === session ? { session, rows } : current),
      () => setDetail((current) => current?.session === session ? { session, failed: true } : current),
    );
  }

  if (!active.length) {
    return <section className="tm-panel tm-quiet tm-inline" aria-label={i18n.t('sessionsLive')}>
      <i className="tm-status-dot" data-state="ended" />
      <strong className="whitespace-nowrap">{i18n.t('noActive')}</strong>
      {multi && <span className="tm-badge">{i18n.t('localOnly')}</span>}
      {last && <span className="tm-muted truncate" title={last.projectName}>
        {i18n.t('lastActivity')} · {last.projectName || i18n.t('unknownProject')} · {i18n.relative(-last.msSinceLastEvent)}
        {' · '}{i18n.tokens(last.tokensTotal)} {i18n.t('tokens')}
      </span>}
      <div className="grow" />
      <SectionLink onClick={onOpenSessions}>{todayCount === undefined ? i18n.t('allSessions') :
        i18n.t('historyToday', { count: todayCount })}</SectionLink>
    </section>;
  }

  return <section aria-label={i18n.t('sessionsLive')}>
    <div className="tm-section-head">
      <h2>{i18n.t('sessionsLive')}</h2>
      <span className="tm-badge" data-tone="ok">{i18n.t('sessionsLiveCount', { count: active.length })}</span>
      {multi && <span className="tm-badge">{i18n.t('localOnly')}</span>}
      <div className="grow" /><SectionLink onClick={onOpenSessions}>{i18n.t('allSessions')}</SectionLink>
    </div>
    <div className="tm-card-grid">
      {active.slice(0, 3).map((session) => {
        const name = session.projectName || i18n.t('newSession');
        const agent = [providerLabel(session.providerId), session.primaryModel].filter(Boolean).join(' · ');
        const tone = session.state === 'working' ? 'ok' : session.state === 'blocked' ? 'warn' : 'info';
        return <article className="tm-panel tm-session" key={session.sourceKind + ':' + session.sourceSessionKey}>
          <div className="tm-inline">
            <span className="tm-badge" data-tone={tone}><i className="tm-status-dot" data-state={session.state} />{i18n.t(session.state)}</span>
            <div className="grow" />
            {session.subagentCount > 0 && <Button size="xs" variant="outline" onClick={() => openBreakdown(session)}>
              {i18n.t('subagents', { count: session.subagentCount })}
            </Button>}
          </div>
          <h3 className="truncate" title={name}>{name}</h3>
          <div className="tm-muted tm-mono truncate" title={agent}>{agent}</div>
          <div className="tm-session-metrics tm-mono">
            <span>{session.sessionId ? i18n.tokens(session.tokensTotal) : i18n.t('dash')}</span>
            {session.sessionId > 0 && <>
              <span>{session.costUsdMicros || !session.costUnknownEvents ? i18n.t('estimate', { amount: i18n.money(session.costUsdMicros) }) : i18n.t('dash')}</span>
              <span>{i18n.duration(now - session.firstEventEpochMs)}</span>
            </>}
          </div>
          {session.costUnknownEvents > 0 && <span className="tm-warn">{i18n.t('unknownPrice', { count: session.costUnknownEvents })}</span>}
          {session.tokenUnreportedEvents > 0 && <span className="tm-warn">{i18n.t('unknownTokens', { count: session.tokenUnreportedEvents })}</span>}
        </article>;
      })}
    </div>
    <Sheet open={Boolean(detail)} title={i18n.t('subagentDetail')} description={detail?.session.projectName}
      onClose={() => setDetail(undefined)}>
      {detail?.rows?.length ? <div className="tm-table-frame"><table>
        <thead><tr><th>{i18n.t('model')}</th><th>{i18n.t('tokens')}</th><th>{i18n.t('apiEquivalent')}</th></tr></thead>
        <tbody>{detail.rows.map((row, index) => <tr key={index}>
          <td title={row.label}>{row.model ?? row.label}</td>
          <td>{i18n.tokens(row.tokens)}{row.tokenUnreportedEvents ? ' †' : ''}</td>
          <td>{row.costUsdMicros > 0 ? i18n.money(row.costUsdMicros) : i18n.t('dash')}</td>
        </tr>)}</tbody>
      </table></div> : <p>{i18n.t(detail?.failed ? 'loadFailed' : detail?.rows ? 'noSubagents' : 'loading')}</p>}
    </Sheet>
  </section>;
}

function UsagePulse({ days = [], failed, onOpenAnalytics }: { days?: UsageSummary['days']; failed: boolean; onOpenAnalytics: () => void }) {
  const i18n = useI18n();
  const [metric, setMetric] = useState<'tokens' | 'spend'>('tokens');
  const values = days.map(({ amount }) => metric === 'tokens' ? reportedTokens(amount)
    : amount.cost > 0 || amount.unknownCost === 0 ? amount.cost : undefined);
  const peak = Math.max(0, ...values.map((value) => value ?? 0));
  const peakIndex = values.findIndex((item) => item === peak);
  const format = metric === 'tokens' ? (value: number) => i18n.tokens(value, true) : i18n.money;

  return <section className="tm-panel tm-pulse">
    <div className="tm-section-head">
      <h2>{i18n.t('pulse')}</h2>
      {values.length > 0 && values.every((value) => value !== undefined) && <span className="tm-muted">
        {i18n.t('dailyAverage', { value: format(values.reduce<number>((sum, value) => sum + (value ?? 0), 0) / days.length) })}
        {peak > 0 ? ' · ' + i18n.t('peak', { date: i18n.date(new Date(days[peakIndex].date + 'T00:00:00')), value: format(peak) }) : null}
      </span>}
      <div className="grow" />
      <div className="tm-tabs" role="group" aria-label={i18n.t('pulse')}>
        {(['tokens', 'spend'] as const).map((item) => <Button key={item} size="xs"
          variant={metric === item ? 'secondary' : 'ghost'} aria-pressed={metric === item} onClick={() => setMetric(item)}>
          {i18n.t(item)}
        </Button>)}
      </div>
      <SectionLink onClick={onOpenAnalytics}>{i18n.t('analyticsLink')}</SectionLink>
    </div>
    {days.length ? <UsageStack compact label={i18n.t('pulse')} buckets={days.map(({ date }) => date)}
      series={[{ id: 'usage', label: i18n.t(metric),
        color: metric === 'tokens' ? 'var(--accent)' : 'var(--cost)' }]}
      rows={days.flatMap(({ date }, index) => values[index] === undefined ? []
        : [{ bucket: date, series: 'usage', value: values[index] }])}
      format={format} reading={(date, total) => {
        const index = days.findIndex((day) => day.date === date);
        const amount = days[index]?.amount;
        const note = metric === 'spend' && amount?.unknownCost ? i18n.t('unknownPrice', { count: amount.unknownCost })
          : metric === 'tokens' && amount?.unknownTokens ? i18n.t('unknownTokens', { count: amount.unknownTokens }) : '';
        return [values[index] === undefined ? i18n.t('dash') : format(total), note].filter(Boolean).join(' · ');
      }} /> : <p className="tm-state">{i18n.t(failed ? 'noUsageRows' : 'loading')}</p>}
  </section>;
}
