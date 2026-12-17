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

export function hasReportedAmount(balance: WindowAmount): boolean {
  return balance.amount.trim() !== '' && numericAmount(balance.amount) !== 0;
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
  const label = account.label.trim();
  return Boolean(account.hash || (label && label !== '未指定'));
}

export function remainingPercent(window: WindowView): number | undefined {
  const raw = window.remainingPercent ?? (window.officialUsed === undefined ? undefined : 100 - window.officialUsed);
  return raw === undefined ? undefined : Math.max(0, Math.min(100, raw));
}

export function isExpiredWindow(window: WindowView, now = Date.now()): boolean {
  return Boolean(window.resetAt) && parseUtcTimestamp(window.resetAt!) <= now;
}

export function windowIsCurrent(window: WindowView, now = Date.now()): boolean {
  return !isExpiredWindow(window, now);
}

export function hasCurrentWindow(account: WindowAccount, now = Date.now()): boolean {
  return account.windows.some((window) => windowIsCurrent(window, now));
}

export function hasIndependentBalance(account: WindowAccount): boolean {
  return account.balances?.some(hasReportedAmount) ?? false;
}

function latestExpiredWindowResetAt(account: WindowAccount, now: number): number | undefined {
  if (account.windows.length === 0 || !account.windows.every((window) => isExpiredWindow(window, now))) {
    return undefined;
  }
  let latest = -Infinity;
  for (const window of account.windows) {
    const resetAt = parseUtcTimestamp(window.resetAt!);
    if (!Number.isFinite(resetAt)) return undefined;
    if (resetAt > latest) latest = resetAt;
  }
  return Number.isFinite(latest) ? latest : undefined;
}

export function isCurrentBalanceForAccount(
  account: WindowAccount,
  balance: WindowAmount,
  providerHasCurrentWindow: boolean,
  now = Date.now(),
): boolean {
  if (!hasReportedAmount(balance)) return false;
  if (!providerHasCurrentWindow) return true;
  const latestResetAt = latestExpiredWindowResetAt(account, now);
  if (latestResetAt === undefined) return true;
  const readingAt = balance.readingAt ? parseUtcTimestamp(balance.readingAt) : NaN;
  return !Number.isFinite(readingAt) || readingAt > latestResetAt;
}

export function hasCurrentBalance(
  account: WindowAccount,
  providerHasCurrentWindow: boolean,
  now = Date.now(),
): boolean {
  return account.balances?.some((balance) =>
    isCurrentBalanceForAccount(account, balance, providerHasCurrentWindow, now)) ?? false;
}

export function isCurrentQuotaAccount(
  account: WindowAccount,
  providerHasCurrentWindow = false,
  now = Date.now(),
): boolean {
  return hasCurrentWindow(account, now) || hasCurrentBalance(account, providerHasCurrentWindow, now);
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

function sameReset(a: WindowView, b: WindowView): boolean {
  if (!a.resetAt || !b.resetAt) return !a.resetAt && !b.resetAt;
  return Math.abs(parseUtcTimestamp(a.resetAt) - parseUtcTimestamp(b.resetAt)) <= 60_000;
}

function latestReadingAt(readings: readonly { readingAt?: string }[]): number {
  let latest = -Infinity;
  for (const { readingAt } of readings) {
    if (!readingAt) continue;
    const time = parseUtcTimestamp(readingAt);
    if (time > latest) latest = time;
  }
  return latest;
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

function plannerScopes(
  accounts: WindowAccount[],
  providerHasCurrentWindow: boolean,
  now: number,
): Map<string, TokenEstimatorScope> {
  const scopes = new Map<string, TokenEstimatorScope>();
  for (const account of accounts) {
    const identity = accounts.length > 1 && isIdentified(account) ? account.label : null;
    for (const pool of quotaPools(account.provider, account.windows)) {
      for (const item of pool.windows) {
        if (!windowIsCurrent(item.window, now)) continue;
        const id = plannerScopeId(account, 'window', item.window.id);
        const evidence = quotaEvidence(item.window, now);
        scopes.set(id, {
          id,
          pool: pool.id,
          poolLabel: pool.name || undefined,
          label: [identity, pool.name, item.label].filter(Boolean).join(' · '),
          budgetSource: evidence.historical ? 'historicalWindow' : 'window',
          budgetMicros: evidence.valuation?.fullCostMicros,
          models: item.window.plannerModels ?? [],
          resetAt: item.window.resetAt,
        });
      }
    }
    for (const [index, balance] of (account.balances ?? []).entries()) {
      if (!isCreditAmount(account.provider, balance) || !(numericAmount(balance.amount) > 0) ||
        !isCurrentBalanceForAccount(account, balance, providerHasCurrentWindow, now)) continue;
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

function filterReportableAccounts(accounts: readonly WindowAccount[]): WindowAccount[] {
  return accounts.filter((account) => hasReportableQuota(account) || Boolean(account.balances?.length));
}

function fallbackAccounts(accounts: readonly WindowAccount[]): WindowAccount[] {
  const reportable = accounts.filter(hasReportableQuota);
  return reportable.length > 0 ? reportable : [...accounts];
}

export function reportQuotaAccounts(report: WindowReport | null): WindowAccount[] {
  const source = Array.isArray(report?.groups) ? report.groups : report?.accounts ?? [];
  return [...source];
}

export interface ProviderQuotaSelection {
  primary: WindowAccount[];
  other: WindowAccount[];
  settingsCurrent: WindowAccount[];
  providerHasCurrentWindow: boolean;
}

export function selectProviderQuotaAccounts(
  provider: string,
  accounts: readonly WindowAccount[],
  now = Date.now(),
): ProviderQuotaSelection {
  const reportable = filterReportableAccounts(accounts);
  const identified = reportable.filter(isIdentified);
  const anonymous = reportable.filter((account) => !isIdentified(account));
  const providerHasCurrentWindow = reportable.some((account) => hasCurrentWindow(account, now));

  const currentIdentified = identified.filter((account) =>
    isCurrentQuotaAccount(account, providerHasCurrentWindow, now));

  if (identified.length > 0) {
    const preCurrentAnonymous = anonymous.filter((account) =>
      isCurrentQuotaAccount(account, providerHasCurrentWindow, now));
    const primary = currentIdentified.length > 0
      ? currentIdentified
      : preCurrentAnonymous.length > 0
        ? preCurrentAnonymous
        : fallbackAccounts(identified);
    const primarySet = new Set(primary);
    const confirmed = primary.filter((account) => account.provider === provider && isIdentified(account));
    const confirmedReadingByDevice = new Map<string, number>();
    // Keep every reset for each id: another account may already be on its next cycle.
    const confirmedWindows = new Map<string, WindowView[]>();
    for (const account of confirmed) {
      const latest = latestReadingAt([...account.windows, ...(account.balances ?? [])]);
      for (const { id } of account.devices) {
        if (id) confirmedReadingByDevice.set(id, Math.max(confirmedReadingByDevice.get(id) ?? -Infinity, latest));
      }
      for (const window of account.windows) {
        const readings = confirmedWindows.get(window.id) ?? [];
        readings.push(window);
        confirmedWindows.set(window.id, readings);
      }
    }
    const cleanedAnonymous = anonymous
      .filter((account) => !primarySet.has(account))
      .map((account) => {
        // Removing the last expired window also removes its reset boundary.
        const currentBalances = account.balances?.filter((balance) =>
          isCurrentBalanceForAccount(account, balance, providerHasCurrentWindow, now));
        const devicesCovered = account.devices.length > 0 && account.devices.every(({ id }) => confirmedReadingByDevice.has(id));
        const windows = account.windows.filter((window) => {
          if (!window.readingAt) return true;
          const readAt = parseUtcTimestamp(window.readingAt);
          return !confirmedWindows.get(window.id)?.some((other) => other.readingAt &&
            parseUtcTimestamp(other.readingAt) > readAt && (devicesCovered || sameReset(window, other)));
        });
        if (!account.windows.length || windows.length || !currentBalances?.length) {
          return { ...account, windows, balances: currentBalances };
        }
        const lastWindowReading = latestReadingAt(account.windows);
        const lastDeviceReading = devicesCovered
          ? Math.max(...account.devices.map(({ id }) => confirmedReadingByDevice.get(id)!))
          : -Infinity;
        const balances = currentBalances.filter((balance) => {
          if (!balance.readingAt) return true;
          const readAt = parseUtcTimestamp(balance.readingAt);
          return !Number.isFinite(readAt) || (readAt > lastWindowReading && readAt >= lastDeviceReading);
        });
        return { ...account, windows, balances };
      })
      .filter(hasReportableQuota);
    const currentAnonymous = cleanedAnonymous.filter((account) =>
      isCurrentQuotaAccount(account, providerHasCurrentWindow, now));
    const historicalIdentified = identified.filter((account) =>
      !primarySet.has(account) && hasReportableQuota(account));
    const historicalAnonymous = cleanedAnonymous.filter((account) =>
      !currentAnonymous.includes(account));
    const other = [
      ...currentAnonymous,
      ...historicalIdentified,
      ...historicalAnonymous,
    ];
    return {
      primary,
      other,
      settingsCurrent: [...primary, ...currentAnonymous],
      providerHasCurrentWindow,
    };
  }

  const currentAnonymous = anonymous.filter((account) =>
    isCurrentQuotaAccount(account, providerHasCurrentWindow, now));
  const primary = currentAnonymous.length > 0 ? currentAnonymous : fallbackAccounts(reportable);
  const primarySet = new Set(primary);
  const other = anonymous.filter((account) => !primarySet.has(account) && hasReportableQuota(account));
  return {
    primary,
    other,
    settingsCurrent: primary,
    providerHasCurrentWindow,
  };
}

export function quotaProviderCard(
  provider: string,
  name: string,
  accounts: WindowAccount[],
  providerPlan?: WindowProviderPlan,
  now = Date.now(),
) {
  const { primary, other, providerHasCurrentWindow } = selectProviderQuotaAccounts(provider, accounts, now);
  const scopes = [...plannerScopes(primary, providerHasCurrentWindow, now).values()];
  if (scopes.length === 0 && providerPlan?.models.length) {
    scopes.push({ id: 'provider-models', label: '', models: providerPlan.models, providerOnly: true });
  }
  return { id: provider, name, primary, other, scopes, providerEstimate: providerPlan?.modelPlan };
}


export type ProviderQuota = ReturnType<typeof quotaProviderCard>;

export function groupQuotas(report: WindowReport | null, overrides: Record<string, string>, now = Date.now()) {
  const providers = new Map<string, WindowAccount[]>();
  for (const account of reportQuotaAccounts(report)) {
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
      report?.providerPlans?.find((plan) => plan.provider === id), now));
}

export function quotaSelection(account: WindowAccount, id: string) {
  const identity = isIdentified(account) || !account.devices.length
    ? account.hash || account.label
    : account.devices.map(device => device.id || device.name).sort();
  return JSON.stringify([account.provider, identity, id]);
}

export function scopeIsCurrent(scope: Pick<TokenEstimatorScope, 'resetAt'>, now = Date.now()): boolean {
  return !scope.resetAt || parseUtcTimestamp(scope.resetAt) > now;
}

function earliestWindowReset(accounts: readonly WindowAccount[], now: number): number | undefined {
  let earliest: number | undefined;
  for (const account of accounts) {
    for (const window of account.windows) {
      if (!window.resetAt) continue;
      const resetAt = parseUtcTimestamp(window.resetAt);
      if (Number.isFinite(resetAt) && resetAt > now && (earliest === undefined || resetAt < earliest)) {
        earliest = resetAt;
      }
    }
  }
  return earliest;
}

export function nextQuotaResetAt(report: WindowReport | null, now = Date.now()): number | undefined {
  return earliestWindowReset(reportQuotaAccounts(report), now);
}

const MAX_TIMEOUT_MS = 2_147_483_647;

export function scheduleQuotaReset(targetAt: number, onReached: (now: number) => void): () => void {
  let cancelled = false;
  let timer: number | undefined;

  const arm = () => {
    if (cancelled) return;
    const remaining = targetAt - Date.now();
    const delay = remaining <= 0 ? 0 : remaining >= MAX_TIMEOUT_MS ? MAX_TIMEOUT_MS : remaining + 1;
    timer = window.setTimeout(() => {
      timer = undefined;
      if (cancelled) return;
      const current = Date.now();
      if (current < targetAt) {
        arm();
        return;
      }
      onReached(current);
    }, delay);
  };

  arm();
  return () => {
    cancelled = true;
    if (timer !== undefined) {
      window.clearTimeout(timer);
      timer = undefined;
    }
  };
}

export function nextProviderQuotaResetAt(quotas: readonly ProviderQuota[], now = Date.now()): number | undefined {
  let earliest: number | undefined;
  for (const quota of quotas) {
    const candidate = earliestWindowReset([...quota.primary, ...quota.other], now);
    if (candidate !== undefined && (earliest === undefined || candidate < earliest)) {
      earliest = candidate;
    }
  }
  return earliest;
}

export function quotaAlert(window: WindowView, now = Date.now()) {
  const remaining = remainingPercent(window);
  const evidence = quotaEvidence(window, now);
  return (!evidence.expired && remaining !== undefined && remaining <= 20) ||
    compareQuotaRounds(evidence.comparisonBasis).status === 'shrink';
}

export function quotaTitle(quota: ProviderQuota, account: WindowAccount) {
  if (!isIdentified(account)) {
    const device = account.devices.length === 1 ? account.devices[0].name.trim() : '';
    return device ? `${quota.name} · ${device}` : quota.name;
  }
  const label = account.label.trim();
  return label && label !== quota.name ? `${quota.name} · ${label}` : quota.name;
}

export function windowName(account: WindowAccount, window: WindowView, locale?: string) {
  const pool = quotaPools(account.provider, [window])[0];
  const label = pool?.windows[0].label ?? window.label;
  return [pool?.name, locale === 'zh-CN' ? quotaWindowLabel(label, locale) : label].filter(Boolean).join(' · ');
}
