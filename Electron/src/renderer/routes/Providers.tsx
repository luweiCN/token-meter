import { Plus, RefreshCw, SlidersHorizontal } from 'lucide-react';
import { useEffect, useState } from 'react';
import type { MenubarWindowOrder, TokenPlanEstimate, WindowAccount, WindowView } from '../api.js';
import { Button } from '../components/ui/button.js';
import { Choice } from '../components/ui/choice.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { usePlanPreview } from '../hooks/usePlanPreview.js';
import { useI18n } from '../i18n/index.js';
import { parseUtcTimestamp } from '../format.js';
import { ProviderDot, ProviderQuotaCard, QuotaBalance } from './ProviderQuotaCard.js';
import { creditSpending, nextProviderQuotaResetAt, orderedQuotaWindows, primaryQuotaWindow, quotaBalances, quotaSelection, quotaTitle, remainingPercent, scheduleQuotaReset, scopeIsCurrent, windowIsCurrent, windowName, type ProviderQuota } from './quotaData.js';
import { quotaDate, quotaProjection } from './quotaForecast.js';
import { QuotaWindowSheet } from './QuotaWindowSheet.js';
import { TokenEstimator, type PlanSelection } from './TokenEstimator.js';
import { readSavedTokenPlans, updateTokenPlans, type ProviderTokenPlans, type TokenPlanChange } from './tokenPlanStore.js';


export function Providers({ quotas, initialWindow, windowOrder = 'longFirst', loading, failed, onReload, onManageProviders, now: reportedNow }: {
  quotas: ProviderQuota[]; initialWindow?: string; windowOrder?: MenubarWindowOrder; loading: boolean; failed: boolean;
  onReload: () => Promise<void>; onManageProviders: () => void; now?: number;
}) {
  const i18n = useI18n();
  const [tab, setTab] = useState('monitor');
  const [selectedWindow, setSelectedWindow] = useState(initialWindow);
  const [detailOpen, setDetailOpen] = useState(Boolean(initialWindow));
  const [selection, setSelection] = useState<PlanSelection | null>(null);
  const [saved, setSaved] = useState(readSavedTokenPlans);
  const [saving, setSaving] = useState(false);
  const [temp, setTemp] = useState<Record<string, string>>({});
  const [refreshing, setRefreshing] = useState(false);
  const [actionError, setActionError] = useState(false);
  const [resetTick, setResetTick] = useState(0);
  const now = Math.max(reportedNow ?? Date.now(), resetTick);
  const nextResetAt = nextProviderQuotaResetAt(quotas, now);
  useEffect(() => {
    if (reportedNow !== undefined || nextResetAt === undefined) return;
    return scheduleQuotaReset(nextResetAt, (current) => {
      setResetTick(current);
      if (document.visibilityState !== 'hidden') void onReload();
    });
  }, [reportedNow, nextResetAt, onReload]);

  function openWindow(key: string) {
    setSelectedWindow(key);
    setDetailOpen(true);
  }

  async function refresh() {
    setRefreshing(true);
    setActionError(false);
    try {
      await window.tokenMeter.windows.refresh?.();
    } catch {
      setActionError(true);
    } finally {
      await onReload();
      setRefreshing(false);
    }
  }

  async function changePlan(provider: string, change: TokenPlanChange) {
    setSaving(true);
    try {
      const updated = await updateTokenPlans(provider, change);
      setSaved((previous) => new Map(previous).set(provider, updated));
      setTemp((previous) => {
        const next = { ...previous };
        for (const quota of quotas) {
          if (quota.id !== provider) continue;
          for (const account of [...quota.primary, ...quota.other]) delete next[quotaSelection(account, '')];
        }
        return next;
      });
      await onReload();
      return true;
    } catch {
      return false;
    } finally {
      setSaving(false);
    }
  }

  const accountRows = quotas.flatMap((quota) =>
    [...quota.primary, ...quota.other].map((account) => ({ quota, account })));
  const windows = accountRows.flatMap(({ quota, account }) =>
    account.windows.map((item) => ({ item, quota, account, key: quotaSelection(account, item.id) })));
  const chosen = windows.find((row) => row.key === selectedWindow);
  const upcoming = windows.flatMap((row) => {
    const time = row.item.resetAt ? parseUtcTimestamp(row.item.resetAt) : NaN;
    return time > now ? [{ ...row, time }] : [];
  }).sort((a, b) => a.time - b.time).slice(0, 3);
  const activeScopes = (quota: ProviderQuota) => quota.scopes.filter((scope) => scopeIsCurrent(scope, now));
  const eligible = quotas.some((quota) => activeScopes(quota).some((scope) => scope.models.length > 0));

  return <section className="tm-view tm-quota-report">
    <Tabs.Root value={tab} onValueChange={setTab}>
      <header className="tm-topbar">
        <h1>{i18n.t('quotas')}</h1>
        <TabList label={i18n.t('quotas')} options={[
          { value: 'monitor', label: i18n.t('valuation') }, { value: 'plans', label: i18n.t('plans') },
        ]} />
        <div className="grow" />
        {tab === 'plans' ? <Button size="sm" disabled={!eligible}
          onClick={() => setSelection({ provider: quotas.filter((quota) => activeScopes(quota).some((scope) => scope.models.length)).length === 1
            ? quotas.find((quota) => activeScopes(quota).some((scope) => scope.models.length))?.id ?? '' : '' })}>
          <Plus />{i18n.t('newPlan')}
        </Button> : <>
          <Button size="sm" variant="outline" disabled={refreshing} onClick={() => void refresh()}>
            <RefreshCw className={refreshing ? 'tm-spin' : ''} />{i18n.t('refresh')}
          </Button>
          <Button size="sm" variant="outline" className="tm-manage-providers" onClick={() => onManageProviders()}>
            <SlidersHorizontal className="size-[13px]" aria-hidden="true" />{i18n.t('manageProviders')}
          </Button>
        </>}
      </header>
      {failed || actionError ? <p className="tm-inline tm-state tm-warn" role="status">{i18n.t('loadFailed')}</p> : null}
      <Tabs.Content value="monitor" className="tm-content tm-monitor tm-enter">
        {loading && <div className="tm-skeleton" role="status" aria-label={i18n.t('loading')} />}
        {!loading && !accountRows.length && <p className="tm-panel tm-muted">{i18n.t('noQuotas')}</p>}
        {upcoming.length > 0 && <section className="tm-upcoming">
          <h2>{i18n.t('resetSoon')}</h2>
          <div className="tm-card-grid">
            {upcoming.map(({ key, item, quota, account, time }) => {
              const remaining = remainingPercent(item);
              const label = quotaTitle(quota, account) + ' · ' + windowName(account, item, i18n.locale);
              return <Button key={key} variant="outline" className="tm-reset-card"
                data-selected={detailOpen && key === selectedWindow} onClick={() => openWindow(key)}>
                <span className="tm-inline min-w-0">
                  <strong className="truncate" title={label}>{label}</strong>
                  {remaining !== undefined && <span className="tm-mono tm-muted">{i18n.t('remaining', { value: i18n.percent(remaining / 100) })}</span>}
                </span>
                <span className="tm-inline tm-mono">
                  <strong className="tm-reset-time" data-tone={remaining !== undefined && remaining < 45 ? 'warn' : 'ok'}>
                    {i18n.duration(time - now)}
                  </strong>
                  <time dateTime={item.resetAt}>{quotaDate(item.resetAt!, i18n.locale, true)}</time>
                </span>
              </Button>;
            })}
          </div>
        </section>}
        {accountRows.map(({ quota, account }) => {
          const key = quotaSelection(account, '');
          return <QuotaAccount key={key} account={account} quota={quota} windowOrder={windowOrder} saved={saved.get(quota.id)}
            selectedWindow={selectedWindow} selectedPlan={temp[key]}
            onPlan={(id) => setTemp((previous) => ({ ...previous, [key]: id }))}
            onOpen={openWindow} onClose={() => setDetailOpen(false)} now={now} detailOpen={detailOpen}
            showDetail={chosen?.account === account} />;
        })}
      </Tabs.Content>
      <Tabs.Content value="plans" className="tm-enter">
        <TokenEstimator quotas={quotas} saved={saved} selection={selection} onSelect={setSelection}
          onChange={changePlan} saving={saving} now={now} />
      </Tabs.Content>
    </Tabs.Root>
  </section>;
}

function QuotaAccount({ account, quota, windowOrder, saved, selectedWindow, selectedPlan, showDetail, detailOpen, now, onPlan, onOpen, onClose }: {
  account: WindowAccount; quota: ProviderQuota; windowOrder: MenubarWindowOrder; saved?: ProviderTokenPlans;
  selectedWindow?: string; selectedPlan?: string; showDetail: boolean; detailOpen: boolean; now: number;
  onPlan: (id: string) => void; onOpen: (key: string) => void; onClose: () => void;
}) {
  const i18n = useI18n();
  const title = quotaTitle(quota, account);
  const primary = primaryQuotaWindow(account, now);
  const spending = primary && creditSpending(account, primary, now);
  const { credits, other } = quotaBalances(account, spending);
  const ordered = orderedQuotaWindows(account, windowOrder);
  const activeIndices = ordered.flatMap((item, index) => windowIsCurrent(item, now) ? [index] : []);
  const hasActiveWindow = activeIndices.length > 0;
  const plan = hasActiveWindow
    ? saved?.plans.find((entry) => entry.id === (selectedPlan ?? saved.activeId))
    : undefined;
  const projections = new Map(
    activeIndices.map((index) => [index, quotaProjection(ordered[index], account.provider, plan, now)] as const)
  );
  const previewEntries = plan
    ? activeIndices.flatMap((index) => {
      const item = ordered[index];
      const request = projections.get(index)!;
      return request.entries.length > 0 && item.modelPlan?.id !== plan.id
        ? [{ index, request }]
        : [];
    })
    : [];
  const preview = usePlanPreview(previewEntries.map(({ request }) => request));
  const previewByIndex = new Map(
    previewEntries.map(({ index }, previewIndex) => [index, preview?.items?.[previewIndex]])
  );
  const current = showDetail ? ordered.find((item) => quotaSelection(account, item.id) === selectedWindow) : undefined;
  const estimateFor = (item: WindowView, index: number): TokenPlanEstimate | undefined => {
    if (!windowIsCurrent(item, now)) return undefined;
    if (!plan) return selectedPlan ? undefined : item.modelPlan;
    if (!projections.get(index)?.entries.length) return undefined;
    if (item.modelPlan?.id === plan.id) return item.modelPlan;
    return previewByIndex.get(index) ?? { allocations: [] };
  };

  return <article className="tm-panel tm-quota-account">
    <header className="tm-inline tm-account-head">
      <ProviderDot provider={quota.id} />
      <h2 className="truncate" title={title}>{title}</h2>
      {credits.map((balance, index) =>
        <QuotaBalance key={index} provider={account.provider} balance={balance} compact="badge" />)}
      <div className="grow" />
      {hasActiveWindow && (saved?.plans.length ?? 0) > 0 && <Choice label={i18n.t('defaultPlan')} className="tm-default-choice"
        value={selectedPlan ?? saved?.activeId ?? 'history'} onChange={onPlan}
        options={[{ value: 'history', label: i18n.t('noDefault') }, ...(saved?.plans ?? []).map((entry) => ({
          value: entry.id, label: (entry.id === saved?.activeId ? i18n.t('defaultBadge') + ' · ' : '') + entry.name,
        }))]} />}
    </header>
    {ordered.map((item, index) => {
      const key = quotaSelection(account, item.id);
      return <ProviderQuotaCard key={key} account={account} window={item} plan={estimateFor(item, index)}
        secondary={item !== primary} selected={detailOpen && key === selectedWindow} now={now} onOpen={() => onOpen(key)} />;
    })}
    {other.map((balance, index) =>
      <QuotaBalance key={index} provider={account.provider} balance={balance} />)}
    {current && <QuotaWindowSheet account={account} title={title} selected={current} open={detailOpen}
      windowOrder={windowOrder} estimate={estimateFor(current, ordered.indexOf(current))}
      now={now} showExpiredHistory
      onSelect={(id) => onOpen(quotaSelection(account, id))} onClose={onClose} />}
  </article>;
}
