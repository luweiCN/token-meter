import { RefreshCw, Settings2 } from 'lucide-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import type { WindowAccount, WindowPreferencePatch, WindowReport } from '../api.js';
import { QuotaProviders } from '../components/QuotaProviders.js';
import { Button } from '../components/ui.js';
import { useAutoRefresh } from '../hooks/useAutoRefresh.js';
import { QUOTA_PROVIDERS, quotaProviderLabel } from '../providers.js';
import { useSettings } from '../stores/settingsStore.js';
import { hasReportableQuota, ProviderQuotaCard, quotaProviderCard } from './ProviderQuotaCard.js';
import { AddTokenPlan } from './TokenEstimator.js';
import { readSavedTokenPlans, updateTokenPlans, type ProviderTokenPlans, type TokenPlanChange } from './tokenPlanStore.js';
import './providers.css';

const emptyPlans: ProviderTokenPlans = { plans: [], activeId: null };

export function Providers({ onManageProviders }: { onManageProviders?: (providerId?: string) => void } = {}) {
  const settings = useSettings();
  const [report, setReport] = useState<WindowReport | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [refreshing, setRefreshing] = useState(false);
  const [manageOpen, setManageOpen] = useState(false);
  const [savedPlans, setSavedPlans] = useState(readSavedTokenPlans);
  const requestIdRef = useRef(0);

  const load = useCallback(async () => {
    const requestId = ++requestIdRef.current;
    try {
      const next = await window.tokenMeter.windows.report({});
      if (requestId !== requestIdRef.current) return;
      setReport(next);
      setError(null);
    } catch (failure: unknown) {
      if (requestId !== requestIdRef.current) return;
      setError(failure instanceof Error ? failure.message : '读取失败');
    }
  }, []);
  const refresh = useAutoRefresh(load, { intervalMs: 60_000 });
  useEffect(() => {
    window.addEventListener('focus', refresh);
    return () => window.removeEventListener('focus', refresh);
  }, [refresh]);

  const { accounts, providers } = useMemo(() => groupAccounts(report), [report]);
  const quotas = [...providers].map(([id, entries]) => quotaProviderCard(id,
    quotaProviderLabel(id, settings.providerOverrides.find((item) => item.providerId === id)?.displayName),
    entries, report?.providerPlans?.find((plan) => plan.provider === id)));
  const eligible = quotas.filter((quota) => quota.scopes.some((scope) => scope.models.length > 0));
  const hasVisibleQuotas = quotas.some((quota) => quota.primary.length > 0 || savedPlans.get(quota.id)?.plans.length);

  function changePlans(provider: string, change: TokenPlanChange): boolean {
    try {
      const next = updateTokenPlans(provider, change);
      setSavedPlans((previous) => new Map(previous).set(provider, next));
      return true;
    } catch {
      return false;
    }
  }

  async function handleRefresh(providerId?: string) {
    if (refreshing) return;
    setRefreshing(true);
    let refreshFailure: string | null = null;
    try {
      const triggerRefresh = window.tokenMeter?.windows?.refresh;
      if (triggerRefresh) {
        try {
          await triggerRefresh(providerId);
        } catch (failure: unknown) {
          refreshFailure = failure instanceof Error ? failure.message : '额度刷新失败';
        }
      }
      await load();
      if (refreshFailure) setError(refreshFailure);
    } finally {
      setRefreshing(false);
    }
  }

  async function savePreferences(patch: WindowPreferencePatch) {
    await window.tokenMeter.windows.savePreferences(patch);
    await load();
  }

  return (
    <section className="view quota-report" aria-labelledby="quota-report-title">
      <header className="vhead quota-head">
        <h1 id="quota-report-title">额度</h1>
        <div className="quota-head-actions">
          <AddTokenPlan providers={eligible} saved={savedPlans} onChange={changePlans} />
          <Button className="quota-action-btn" loading={refreshing} title="刷新额度" onClick={() => void handleRefresh()}>
            <RefreshCw size={14} aria-hidden="true" />刷新
          </Button>
          {onManageProviders ? (
            <button className="btn quota-manage" type="button" onClick={() => onManageProviders()}>
              <Settings2 size={15} aria-hidden="true" />管理供应商
            </button>
          ) : (
            <QuotaProviders
              accounts={accounts}
              open={manageOpen}
              onOpenChange={setManageOpen}
              refreshing={refreshing}
              refreshError={error}
              onRefresh={handleRefresh}
              onSaveAccount={savePreferences}
            />
          )}
        </div>
      </header>

      <div>
        {error ? (
          <div className="quota-state" role="status">
            <span className="status-error">额度加载失败（{error}）</span>
            <Button onClick={() => void handleRefresh()}>重试</Button>
          </div>
        ) : null}
        {report?.note ? <p className="quota-notice" role="note">{report.note}</p> : null}
        {report === null ? (
          !error ? <p className="quota-state" role="status">正在读取额度窗口…</p> : null
        ) : !hasVisibleQuotas ? (
          <div className="quota-state">
            <div>
              <strong>暂无额度记录</strong>
              <p>接入供应商后会读取其套餐和积分。</p>
            </div>
            <Button onClick={() => (onManageProviders ? onManageProviders() : setManageOpen(true))}>配置供应商</Button>
          </div>
        ) : null}
        {quotas.length > 0 ? (
          <div className="quota-providers">
            {quotas.map((quota) => (
              <ProviderQuotaCard
                key={quota.id}
                quota={quota}
                saved={savedPlans.get(quota.id) ?? emptyPlans}
                onChange={(change) => changePlans(quota.id, change)}
                reload={load}
              />
            ))}
          </div>
        ) : null}
      </div>
    </section>
  );
}

function groupAccounts(report: WindowReport | null) {
  const source = Array.isArray(report?.groups) ? report.groups : report?.accounts ?? [];
  const rank = new Map(QUOTA_PROVIDERS.map((item, index) => [item.id, index]));
  const accounts = [...source].sort((a, b) =>
    (rank.get(a.provider) ?? rank.size) - (rank.get(b.provider) ?? rank.size) || a.provider.localeCompare(b.provider)
  );
  const providers = new Map<string, WindowAccount[]>();
  for (const account of accounts) {
    if (!hasReportableQuota(account)) continue;
    const group = providers.get(account.provider);
    if (group) group.push(account);
    else providers.set(account.provider, [account]);
  }
  for (const plan of report?.providerPlans ?? []) {
    if (!providers.has(plan.provider)) providers.set(plan.provider, []);
  }
  return { accounts, providers };
}
