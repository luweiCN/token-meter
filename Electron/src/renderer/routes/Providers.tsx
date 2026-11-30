import { RefreshCw, Settings2 } from 'lucide-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import type { WindowAccount, WindowPreferencePatch, WindowReport } from '../api.js';
import { QuotaProviders } from '../components/QuotaProviders.js';
import { Button } from '../components/ui.js';
import { useAutoRefresh } from '../hooks/useAutoRefresh.js';
import { QUOTA_PROVIDERS, quotaProviderLabel } from '../providers.js';
import { useSettings } from '../stores/settingsStore.js';
import { hasReportableQuota, ProviderQuotaCard } from './ProviderQuotaCard.js';
import './providers.css';

export function Providers({ onManageProviders }: { onManageProviders?: (providerId?: string) => void } = {}) {
  const settings = useSettings();
  const [report, setReport] = useState<WindowReport | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [refreshing, setRefreshing] = useState(false);
  const [manageOpen, setManageOpen] = useState(false);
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
        <h1 id="quota-report-title">额度报告</h1>
        <div className="quota-head-actions">
          <Button className="quota-action-btn" loading={refreshing} title="刷新额度报告" onClick={() => void handleRefresh()}>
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
            <span className="status-error">额度报告加载失败（{error}）</span>
            <Button onClick={() => void handleRefresh()}>重试</Button>
          </div>
        ) : null}
        {report?.note ? <p className="quota-notice" role="note">{report.note}</p> : null}
        {report === null ? (
          !error ? <p className="quota-state" role="status">正在读取额度窗口…</p> : null
        ) : providers.size === 0 ? (
          <div className="quota-state">
            <div>
              <strong>暂无额度记录</strong>
              <p>接入供应商后，报告会读取其套餐和积分。</p>
            </div>
            <Button onClick={() => (onManageProviders ? onManageProviders() : setManageOpen(true))}>配置供应商</Button>
          </div>
        ) : (
          <div className="quota-providers">
            {[...providers].map(([id, entries]) => (
              <ProviderQuotaCard
                key={id}
                provider={id}
                name={quotaProviderLabel(id, settings.providerOverrides.find((item) => item.providerId === id)?.displayName)}
                accounts={entries}
              />
            ))}
          </div>
        )}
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
  return { accounts, providers };
}
