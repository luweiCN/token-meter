import type { MenubarWindowOrder, WindowAccount, WindowAmount, WindowProviderPlan, WindowReport, WindowView } from '../api.js';
import { parseUtcTimestamp } from '../format.js';
import { QUOTA_PROVIDERS, quotaProviderLabel, quotaWindowLabel } from '../providers.js';
import { quotaPoolId, type TokenEstimatorScope, type TokenQuotaPool } from './tokenEstimate.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { quotaEvidence } from './quotaForecast.js';

interface QuotaPool {
  id: TokenQuotaPool;
  name: string;
  windows: { window: WindowView; label: string }[];
}

function numericAmount(amount: string): number {
  return Number(amount.replaceAll(',', ''));
}

function hasReportedAmount(balance: WindowAmount): boolean {
  return numericAmount(balance.amount) !== 0;
}

export function isCreditAmount(provider: string, balance: WindowAmount): boolean {
  return balance.isCredit ?? (/^(credits?|points?|积分)$/i.test(balance.unit ?? '') ||
    (provider === 'codex' && balance.label === '余额' && !balance.unit));
}

export function hasReportableQuota(account: WindowAccount): boolean {
  return account.windows.length > 0 || (account.balances?.some(hasReportedAmount) ?? false);
}

export function displayedBalances(account: WindowAccount): WindowAmount[] {
  const balances = account.balances ?? [];
  const unique = new Set<string>();
  const reported = balances.filter((balance) => {
    if (!hasReportedAmount(balance) && !(balance.amount.trim() && account.provider === 'antigravity' &&
      isCreditAmount(account.provider, balance))) return false;
    const key = JSON.stringify([balance.label, balance.unit, balance.amount]);
    if (unique.has(key)) return false;
    unique.add(key);
    return true;
  });
  return reported.length || account.windows.length ? reported : balances.slice(0, 1);
}

export function quotaBalances(account: WindowAccount, spending?: WindowAmount) {
  const balances = displayedBalances(account).filter(balance => balance !== spending);
  const credits = account.provider === 'antigravity' ? balances.filter(balance => isCreditAmount(account.provider, balance)) : [];
  return { credits, other: balances.filter(balance => !credits.includes(balance)) };
}

function isIdentified(account: WindowAccount): boolean {
  return Boolean(account.hash || (account.label && account.label !== '未指定'));
}

export function remainingPercent(window: WindowView): number | undefined {
  const raw = window.remainingPercent ?? (window.officialUsed === undefined ? undefined : 100 - window.officialUsed);
  return raw === undefined ? undefined : Math.max(0, Math.min(100, raw));
}

function windowIsCurrent(window: WindowView, now: number) {
  return !window.resetAt || parseUtcTimestamp(window.resetAt) > now;
}

function isWeekly(window: WindowView) {
  return /weekly|(?:^|[-_\s])7d\b|7\s*(?:days?|天|日)|每周/i.test(window.id + ' ' + window.label);
}

export function isShort(window: WindowView) {
  return /(?:^|[-_\s])5h\b|5\s*(?:hours?|小时)/i.test(window.id + ' ' + window.label);
}

function windowRank(window: WindowView, order: MenubarWindowOrder) {
  if (isWeekly(window)) return order === 'shortFirst' ? 1 : 0;
  if (isShort(window)) return order === 'shortFirst' ? 0 : 1;
  return /monthly|(?:^|[-_\s])30d\b|30\s*(?:days?|天|日)|每月/i.test(window.id + ' ' + window.label) ? 2 : 3;
}

export function orderedQuotaWindows(account: WindowAccount, order: MenubarWindowOrder): WindowView[] {
  return quotaPools(account.provider, account.windows).flatMap(({ windows }) =>
    windows.map(({ window }) => window).sort((a, b) => windowRank(a, order) - windowRank(b, order)));
}

export function primaryQuotaWindow(account: WindowAccount, now: number): WindowView | undefined {
  const pools = quotaPools(account.provider, account.windows);
  const pool = account.provider === 'antigravity'
    ? pools.find(({ id }) => id === 'gemini') ?? pools.find(({ id }) => id === '3p') ?? pools[0]
    : pools[0];
  const windows = pool?.windows.map(({ window }) => window) ?? [];
  const current = windows.filter((window) => windowIsCurrent(window, now));
  const candidates = current.length ? current : windows;
  return candidates.find(isWeekly) ?? candidates.find((window) => remainingPercent(window) !== undefined) ?? candidates[0];
}

export function creditSpending(account: WindowAccount, window: WindowView, now: number): WindowAmount | undefined {
  if (remainingPercent(window) !== 0 || !windowIsCurrent(window, now) || primaryQuotaWindow(account, now)?.id !== window.id) return undefined;
  return displayedBalances(account).find((balance) => {
    const amount = numericAmount(balance.amount);
    return isCreditAmount(account.provider, balance) && Number.isFinite(amount) && amount > 0;
  });
}

export function overviewQuotaWindow(account: WindowAccount, now: number): WindowView | undefined {
  const primary = primaryQuotaWindow(account, now);
  if (!primary || account.provider === 'antigravity' || creditSpending(account, primary, now)) return primary;
  return account.windows.find((window) => {
    const remaining = remainingPercent(window);
    return isShort(window) && windowIsCurrent(window, now) && remaining !== undefined && remaining < 20;
  }) ?? primary;
}

function hasNewerCodexReading(window: WindowView, confirmedWindows: readonly WindowView[]): boolean {
  const remaining = remainingPercent(window);
  if (remaining === undefined || !window.resetAt || !window.readingAt) return false;
  const readAt = parseUtcTimestamp(window.readingAt);
  const resetAt = parseUtcTimestamp(window.resetAt);
  return confirmedWindows.some((confirmed) => {
    const confirmedRemaining = remainingPercent(confirmed);
    // The same Codex reset can be reported one second apart on successive reads.
    return confirmed.id === window.id && Boolean(confirmed.resetAt &&
      Math.abs(parseUtcTimestamp(confirmed.resetAt) - resetAt) <= 1_000) &&
      Boolean(confirmed.readingAt && parseUtcTimestamp(confirmed.readingAt) > readAt) &&
      confirmedRemaining !== undefined && confirmedRemaining <= remaining;
  });
}

export function quotaPools(provider: string, windows: WindowView[]): QuotaPool[] {
  if (windows.length === 0) return [];
  if (provider !== 'antigravity') {
    return [{ id: '', name: '', windows: windows.map((window) => ({ window, label: window.label })) }];
  }
  const pools: Record<Exclude<TokenQuotaPool, ''>, QuotaPool> = {
    gemini: { id: 'gemini', name: 'Gemini', windows: [] },
    '3p': { id: '3p', name: 'Claude/GPT', windows: [] },
    other: { id: 'other', name: '', windows: [] },
  };
  for (const window of windows) {
    const id = quotaPoolId(provider, window.id) || 'other';
    const label = id === 'other' ? window.label : window.id.endsWith('-5h') ? '5h' : '7d';
    pools[id].windows.push({ window, label });
  }
  return Object.values(pools).filter((pool) => pool.windows.length > 0);
}

export function plannerScopeId(account: WindowAccount, kind: 'window' | 'credits', id: string | number): string {
  return JSON.stringify([account.hash ? `login:${account.hash}` : `alias:${account.label}`, kind, id]);
}

function plannerScopes(accounts: WindowAccount[]): Map<string, TokenEstimatorScope> {
  const scopes = new Map<string, TokenEstimatorScope>();
  for (const account of accounts) {
    const identity = accounts.length > 1 && isIdentified(account) ? account.label : null;
    for (const pool of quotaPools(account.provider, account.windows)) {
      for (const item of pool.windows) {
        const id = plannerScopeId(account, 'window', item.window.id);
        const evidence = quotaEvidence(item.window);
        scopes.set(id, {
          id,
          pool: pool.id,
          poolLabel: pool.name || undefined,
          label: [identity, pool.name, item.label].filter(Boolean).join(' · '),
          budgetSource: evidence.historical ? 'historicalWindow' : 'window',
          budgetMicros: evidence.valuation?.fullCostMicros,
          models: item.window.plannerModels ?? [],
        });
      }
    }
    for (const [index, balance] of (account.balances ?? []).entries()) {
      if (!isCreditAmount(account.provider, balance) || !(numericAmount(balance.amount) > 0)) continue;
      const id = plannerScopeId(account, 'credits', index);
      scopes.set(id, {
        id,
        label: identity ?? '',
        budgetSource: 'credits',
        budgetMicros: balance.valuation?.costMicros,
        models: balance.plannerModels ?? account.windows.find((window) => window.plannerModels?.length)?.plannerModels ?? [],
      });
    }
  }
  return scopes;
}

export function quotaProviderCard(provider: string, name: string, accounts: WindowAccount[], providerPlan?: WindowProviderPlan) {
  const identified = accounts.filter(isIdentified);
  const primary = identified.length > 0 ? identified : accounts;
  const confirmedWindows = provider === 'codex' && identified.length === 1 && identified[0].hash
    ? identified[0].windows
    : [];
  const other = identified.length > 0
    ? accounts.filter((account) => !isIdentified(account)).map((account) => ({
      ...account,
      windows: account.windows.filter((window) => !hasNewerCodexReading(window, confirmedWindows))
    })).filter(hasReportableQuota)
    : [];
  const scopes = [...plannerScopes(primary).values()];
  if (scopes.length === 0 && providerPlan?.models.length) {
    scopes.push({ id: 'provider-models', label: '', models: providerPlan.models, providerOnly: true });
  }
  return { id: provider, name, primary, other, scopes, providerEstimate: providerPlan?.modelPlan };
}


export type ProviderQuota = ReturnType<typeof quotaProviderCard>;

export function groupQuotas(report: WindowReport | null, overrides: Record<string, string>) {
  const providers = new Map<string, WindowAccount[]>();
  for (const account of report?.groups ?? report?.accounts ?? []) {
    if (!hasReportableQuota(account) && !account.balances?.length) continue;
    const accounts = providers.get(account.provider) ?? [];
    accounts.push(account);
    providers.set(account.provider, accounts);
  }
  for (const plan of report?.providerPlans ?? []) {
    if (!providers.has(plan.provider)) providers.set(plan.provider, []);
  }
  const rank = new Map(QUOTA_PROVIDERS.map(({ id }, index) => [id, index]));
  return [...providers]
    .sort(([a], [b]) => (rank.get(a) ?? rank.size) - (rank.get(b) ?? rank.size) || a.localeCompare(b))
    .map(([id, accounts]) => quotaProviderCard(id, quotaProviderLabel(id, overrides[id]), accounts,
      report?.providerPlans?.find((plan) => plan.provider === id)));
}

export function quotaSelection(account: WindowAccount, id: string) {
  return JSON.stringify([account.provider, account.hash || account.label, id]);
}

export function quotaAlert(window: WindowView) {
  const remaining = remainingPercent(window);
  const evidence = quotaEvidence(window);
  return (!evidence.expired && remaining !== undefined && remaining <= 20) ||
    compareQuotaRounds(evidence.comparisonBasis).status === 'shrink';
}

export function quotaTitle(quota: ProviderQuota, account: WindowAccount) {
  return isIdentified(account) && account.label !== quota.name ? `${quota.name} · ${account.label}` : quota.name;
}

export function windowName(account: WindowAccount, window: WindowView, locale?: string) {
  const pool = quotaPools(account.provider, [window])[0];
  const label = pool?.windows[0].label ?? window.label;
  return [pool?.name, locale === 'zh-CN' ? quotaWindowLabel(label, locale) : label].filter(Boolean).join(' · ');
}
