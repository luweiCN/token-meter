import { Dialog } from 'radix-ui';
import { useId, useState } from 'react';

import type { MeterSample, QuotaValuation, WindowAccount, WindowAmount, WindowView } from '../api.js';
import { DetailDialog } from '../components/DetailDialog.js';
import { ProviderBrandMark } from '../components/ProviderBrandMark.js';
import { Button, Pager } from '../components/ui.js';
import { formatTokens, parseUtcTimestamp } from '../format.js';
import { quotaWindowLabel } from '../providers.js';
import { QuotaMoney } from './QuotaMoney.js';
import { PlanSummary, TokenEstimator } from './TokenEstimator.js';
import { planPoolEntries, quotaPoolId, type TokenEstimatorScope, type TokenPlan, type TokenPlanEntry, type TokenQuotaPool } from './tokenEstimate.js';
import { readTokenPlans, updateTokenPlans, type TokenPlanChange } from './tokenPlanStore.js';

interface QuotaWindow {
  window: WindowView;
  label: string;
}

interface QuotaPool {
  id: TokenQuotaPool;
  name: string;
  windows: QuotaWindow[];
}

const decimalFormat = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2 });
const smallCreditFormat = new Intl.NumberFormat('zh-CN', { maximumSignificantDigits: 3 });
const timestampFormat = new Intl.DateTimeFormat('zh-CN', {
  month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
});

function numericAmount(amount: string): number {
  return Number(amount.replaceAll(',', ''));
}

function hasReportedAmount(balance: WindowAmount): boolean {
  return numericAmount(balance.amount) !== 0;
}

function isCreditAmount(provider: string, balance: WindowAmount): boolean {
  return balance.isCredit ?? (/^(credits?|points?|积分)$/i.test(balance.unit ?? '') ||
    (provider === 'codex' && balance.label === '余额' && !balance.unit));
}

export function hasReportableQuota(account: WindowAccount): boolean {
  return account.windows.length > 0 || (account.balances?.some(hasReportedAmount) ?? false);
}

function creditNumber(value: number, fractionDigits = 2) {
  if (value !== 0 && Math.abs(value) < 10 ** -fractionDigits) return smallCreditFormat.format(value);
  return fractionDigits === 2 ? decimalFormat.format(value) : value.toLocaleString('zh-CN', {
    maximumFractionDigits: fractionDigits
  });
}

function formatPercent(value: number) {
  if (value > 0 && value < 0.01) return '<0.01%';
  if (value < 100 && value > 99.99) return '>99.99%';
  return `${decimalFormat.format(value)}%`;
}

function dateLabel(value: string | undefined) {
  if (!value) return null;
  const time = parseUtcTimestamp(value);
  return Number.isFinite(time) ? timestampFormat.format(time) : null;
}

function isIdentified(account: WindowAccount): boolean {
  return Boolean(account.hash || (account.label && account.label !== '未指定'));
}

function remainingPercent(window: WindowView): number | undefined {
  const raw = window.remainingPercent ?? (window.officialUsed === undefined ? undefined : 100 - window.officialUsed);
  return raw === undefined ? undefined : Math.max(0, Math.min(100, raw));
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

function quotaPools(provider: string, windows: WindowView[]): QuotaPool[] {
  if (windows.length === 0) return [];
  if (provider !== 'antigravity') {
    return [{ id: '', name: '', windows: windows.map((window) => ({ window, label: quotaWindowLabel(window.label) })) }];
  }
  const pools: Record<Exclude<TokenQuotaPool, ''>, QuotaPool> = {
    gemini: { id: 'gemini', name: 'Gemini', windows: [] },
    '3p': { id: '3p', name: 'Claude / GPT', windows: [] },
    other: { id: 'other', name: '其他额度', windows: [] },
  };
  for (const window of windows) {
    const id = quotaPoolId(provider, window.id) || 'other';
    const label = id === 'other' ? quotaWindowLabel(window.label) : window.id.endsWith('-5h') ? '5 小时' : '每周';
    pools[id].windows.push({ window, label });
  }
  return Object.values(pools).filter((pool) => pool.windows.length > 0);
}

function plannerScopeId(account: WindowAccount, kind: 'window' | 'credits', id: string | number): string {
  return JSON.stringify([account.hash ? `login:${account.hash}` : `alias:${account.label}`, kind, id]);
}

function plannerScopes(accounts: WindowAccount[]): Map<string, TokenEstimatorScope> {
  const scopes = new Map<string, TokenEstimatorScope>();
  for (const account of accounts) {
    const identity = accounts.length > 1 ? accountIdentity(account) : null;
    for (const pool of quotaPools(account.provider, account.windows)) {
      for (const item of pool.windows) {
        const id = plannerScopeId(account, 'window', item.window.id);
        scopes.set(id, {
          id,
          pool: pool.id,
          label: [identity, pool.name, item.label].filter(Boolean).join(' · '),
          budgetMicros: item.window.valuation?.fullCostMicros,
          models: item.window.plannerModels ?? [],
        });
      }
    }
    for (const [index, balance] of (account.balances ?? []).entries()) {
      if (!isCreditAmount(account.provider, balance) || !(numericAmount(balance.amount) > 0)) continue;
      const id = plannerScopeId(account, 'credits', index);
      scopes.set(id, {
        id,
        label: [identity, '积分'].filter(Boolean).join(' · '),
        budgetMicros: balance.valuation?.costMicros,
        models: balance.plannerModels ?? account.windows.find((window) => window.plannerModels?.length)?.plannerModels ?? [],
      });
    }
  }
  return scopes;
}

export function ProviderQuotaCard({ provider, name, accounts }: {
  provider: string;
  name: string;
  accounts: WindowAccount[];
}) {
  const titleId = useId();
  const [saved, setSaved] = useState(() => readTokenPlans(provider));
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
  const headerIdentity = primary.length === 1 ? accountIdentity(primary[0]) : null;
  const scopes = plannerScopes(primary);
  const active = saved.plans.find((plan) => plan.id === saved.activeId);

  function changePlans(change: TokenPlanChange): boolean {
    try {
      setSaved(updateTokenPlans(provider, change));
      return true;
    } catch {
      return false;
    }
  }

  return (
    <article className="quota-provider" data-provider={provider} aria-labelledby={titleId}>
      <header className="quota-provider-heading">
        <ProviderBrandMark providerId={provider} />
        <div>
          <h2 id={titleId}>{name}</h2>
          {headerIdentity ? <p className="quota-identity">{headerIdentity}</p> : null}
        </div>
        <TokenEstimator providerName={name} scopes={[...scopes.values()]} saved={saved} onChange={changePlans} />
      </header>
      {primary.map((entry) => (
        <QuotaAccount account={entry} providerName={name} identity={headerIdentity ? null : accountIdentity(entry)}
          scopes={scopes} plan={active}
          key={entry.hash || entry.label} />
      ))}
      {other.length ? (
        <details className="quota-other-account">
          <summary>未归属的设备读数</summary>
          {other.map((entry) => (
            <QuotaAccount account={entry} providerName={name}
              identity={entry.devices.map((device) => device.name).filter(Boolean).join('、')}
              key={entry.hash || entry.label} />
          ))}
        </details>
      ) : null}
    </article>
  );
}

function accountIdentity(account: WindowAccount): string | null {
  return account.label && account.label !== '未指定' ? account.label : null;
}

function QuotaAccount({ account, providerName, identity, scopes, plan }: {
  account: WindowAccount;
  providerName: string;
  identity?: string | null;
  scopes?: ReadonlyMap<string, TokenEstimatorScope>;
  plan?: TokenPlan;
}) {
  const pools = quotaPools(account.provider, account.windows);
  const planFor = (scope: TokenEstimatorScope | undefined) => scope && plan ? planPoolEntries(plan.entries, scope.pool) : [];

  return (
    <div className="quota-account">
      {identity ? <p className="quota-identity">{identity}</p> : null}
      {pools.map((pool) => (
        <div className="quota-pool" key={pool.name}>
          {pool.name ? <h3>{pool.name}</h3> : null}
          <div className="quota-windows">
            {pool.windows.map((item) => {
              const scope = scopes?.get(plannerScopeId(account, 'window', item.window.id));
              return <WindowValue key={item.window.id} {...item} scope={scope} entries={planFor(scope)}
                poolName={pool.name} providerName={providerName} provider={account.provider} />;
            })}
          </div>
        </div>
      ))}
      {account.balances?.map((balance, index) => {
        if (!hasReportedAmount(balance)) return null;
        const scope = scopes?.get(plannerScopeId(account, 'credits', index));
        return <AccountAmount key={`${balance.label}:${balance.unit ?? ''}:${index}`} balance={balance}
          provider={account.provider} providerName={providerName} scope={scope} entries={planFor(scope)} />;
      })}
    </div>
  );
}

function WindowValue({ window, label, poolName, providerName, provider, scope, entries }: QuotaWindow & {
  poolName: string;
  providerName: string;
  provider: string;
  scope?: TokenEstimatorScope;
  entries: readonly TokenPlanEntry[];
}) {
  const remaining = remainingPercent(window);
  const reset = dateLabel(window.resetAt);
  const expired = Boolean(window.resetAt && parseUtcTimestamp(window.resetAt) <= Date.now());
  const valuation = window.valuation;
  const headingId = useId();
  const Heading = poolName ? 'h4' : 'h3';

  const hasRemainEstimate = remaining !== 0 && !expired && (valuation?.costMicros !== undefined || valuation?.tokens !== undefined);
  const fullTokens = entries.length ? undefined : valuation?.fullTokens;
  const hasFullEstimate = valuation?.fullCostMicros !== undefined || fullTokens !== undefined;
  const hasAnyEstimate = hasRemainEstimate || hasFullEstimate;

  return (
    <section className="quota-window" aria-labelledby={headingId}>
      <header className="quota-window-head">
        <Heading id={headingId} className="quota-window-tag">{label}</Heading>
        {reset && !expired ? <span className="quota-meta">{reset} 重置</span> : null}
        {expired && window.readingAt ? <span className="quota-meta">{dateLabel(window.readingAt)} 读数</span> : null}
        {valuation ? (
          <EstimateBasis valuation={valuation} title={[providerName, poolName, label].filter(Boolean).join(' · ')}
            shared={provider === 'grok' && window.id === 'grok-7d'} />
        ) : null}
      </header>
      <div className="quota-reading" data-empty={!hasAnyEstimate || undefined}>
        <div className="quota-gauge" data-low={remaining !== undefined && remaining < 20}>
          {remaining !== undefined ? (
            <>
              <div className="quota-gauge-value"><span>剩余</span><strong>{formatPercent(remaining)}</strong></div>
              <span className="quota-track" aria-hidden="true"><span style={{ inlineSize: `${remaining}%` }} /></span>
            </>
          ) : <span className="quota-meta">余量未上报</span>}
        </div>
        {hasRemainEstimate ? (
          <EstimateTile kind="remaining" label="当前可用" cost={valuation?.costMicros} tokens={valuation?.tokens} />
        ) : null}
        {hasFullEstimate ? (
          <EstimateTile kind="full" label="整窗估算" cost={valuation?.fullCostMicros} tokens={fullTokens} />
        ) : null}
        {!hasAnyEstimate && !entries.length && !expired ? (
          <div className="quota-estimate-empty">等待用量样本</div>
        ) : null}
      </div>
      {scope && entries.length ? <PlanSummary entries={entries} scope={scope} /> : null}
    </section>
  );
}

function EstimateTile({ kind, label, cost, tokens }: {
  kind: 'remaining' | 'full' | 'credits';
  label: string;
  cost: number | undefined;
  tokens: number | undefined;
}) {
  if (cost === undefined && tokens === undefined) return null;
  return (
    <dl className="quota-estimate-tile" data-kind={kind}>
      <dt>{label}</dt>
      {cost !== undefined ? (
        <dd className="quota-estimate-money"><QuotaMoney micros={cost} approximate /><span>API</span></dd>
      ) : null}
      {tokens !== undefined ? (
        <dd className="quota-estimate-tokens">{cost === undefined ? '约 ' : ''}{formatTokens(tokens)} <span>Token</span></dd>
      ) : null}
    </dl>
  );
}

function AccountAmount({ balance, provider, providerName, scope, entries }: {
  balance: WindowAmount;
  provider: string;
  providerName: string;
  scope?: TokenEstimatorScope;
  entries: readonly TokenPlanEntry[];
}) {
  if (!isCreditAmount(provider, balance)) {
    return (
      <dl className="quota-asset">
        <div>
          <dt>{balance.label}</dt>
          <dd>{balance.amount}{balance.unit ? ` ${balance.unit}` : ''}</dd>
        </div>
      </dl>
    );
  }

  const unit = balance.unit || 'Credits';
  const value = numericAmount(balance.amount);
  const amount = Number.isFinite(value) && Math.abs(value) <= Number.MAX_SAFE_INTEGER ? creditNumber(value) : balance.amount;
  const valuation = balance.valuation;
  return (
    <section className="quota-credit" aria-label="积分">
      <header className="quota-window-head">
        <h3 className="quota-window-tag">积分</h3>
        <span className="quota-credit-count" title={`${balance.amount} ${unit}`}>{amount} {unit}</span>
        {valuation ? <EstimateBasis valuation={valuation} title={`${providerName} · 积分`} unit={unit} /> : null}
      </header>
      <EstimateTile kind="credits" label="积分折合" cost={valuation?.costMicros} tokens={entries.length ? undefined : valuation?.tokens} />
      {scope && entries.length ? <PlanSummary entries={entries} scope={scope} credits /> : null}
    </section>
  );
}

function EstimateBasis({ valuation, title, unit, shared }: {
  valuation: QuotaValuation;
  title: string;
  unit?: string;
  shared?: boolean;
}) {
  return (
    <Dialog.Root>
      <Dialog.Trigger asChild>
        <Button className="quota-basis-button" aria-label={`查看 ${title} 的估算依据`}>估算依据</Button>
      </Dialog.Trigger>
      <DetailDialog title={title + ' · 估算依据'} wide className="quota-evidence-dialog">
        <EvidenceBody valuation={valuation} unit={unit} shared={shared} />
      </DetailDialog>
    </Dialog.Root>
  );
}

function EvidenceBody({ valuation, unit, shared }: { valuation: QuotaValuation; unit?: string; shared?: boolean }) {
  const [requestedPage, setPage] = useState(1);
  const { samples, step, stepCostMicros, stepTokens } = valuation;
  const pageSize = 5;
  const pageCount = Math.max(1, Math.ceil(samples.length / pageSize));
  const page = Math.min(requestedPage, pageCount);
  const first = (page - 1) * pageSize;
  const priced = samples.filter((sample) => sample.costMicros !== undefined && !sample.costExcluded).length;
  const counted = samples.filter((sample) => sample.tokens !== undefined && !sample.tokenExcluded).length;
  const marked = samples.filter((sample) => sample.costExcluded || sample.tokenExcluded).length;
  const history = samples.some((sample) => sample.historical);
  const maxCost = samples.reduce((max, sample) => Math.max(max, sample.costMicros ?? 0), 1);
  const stepLabel = unit ? `${creditNumber(step)} ${unit}` : `${step} 个百分点`;

  return (
    <>
      <div className="quota-evidence" key={page}>
        <div className="quota-evidence-summary">
          <div className="quota-evidence-badges">
            <span>每段 {stepLabel}</span>
            {priced > 0 && counted === priced ? <span>每项 {priced} 段</span> : (
              <>
                {priced > 0 ? <span>金额 {priced} 段</span> : null}
                {counted > 0 ? <span>Token {counted} 段</span> : null}
              </>
            )}
            {history ? <span>含近期历史</span> : null}
            {marked ? <span className="quota-evidence-excluded">{marked} 段有偏离项</span> : null}
          </div>
          <div className="quota-evidence-typical">
            <span>每段典型值</span>
            {stepCostMicros !== undefined ? <strong><QuotaMoney micros={stepCostMicros} /> <small>API</small></strong> : null}
            {stepTokens !== undefined ? <strong>{formatTokens(stepTokens)} <small>Token</small></strong> : null}
          </div>
          <p>{unit
            ? '同一账号的扣减记录取中位数，按当前积分数折算。'
            : `费用和 Token 各取中位数。整窗乘 ${100 / step}，当前可用再乘剩余比例。`}</p>
          {shared ? <p>周额度在 Grok 产品间共享，这里按匹配到的 Build 用量估算。</p> : null}
          {marked ? <p>分段足够时，明显偏离常见范围的金额或 Token 会单独标记。</p> : null}
        </div>
        <div>
          <h3 className="quota-evidence-list-heading">{unit ? '积分扣减' : '已用额度分段'}</h3>
          <ul className="quota-samples" aria-label="估算分段">
            {samples.slice(first, first + pageSize).map((sample, index) => (
              <EvidenceSample key={`${sample.fromAt ?? ''}:${sample.from}:${first + index}`} sample={sample} step={step}
                maxCost={maxCost} unit={unit} />
            ))}
          </ul>
        </div>
      </div>
      {pageCount > 1 ? (
        <footer className="quota-evidence-footer">
          <Pager page={page} pageCount={pageCount} onPage={setPage}
            info={<span aria-live="polite">第 {first + 1}–{Math.min(first + pageSize, samples.length)} 段 / 共 {samples.length} 段</span>} />
        </footer>
      ) : null}
    </>
  );
}

function EvidenceSample({ sample, step, maxCost, unit }: {
  sample: MeterSample;
  step: number;
  maxCost: number;
  unit?: string;
}) {
  const start = sample.fromAt ? parseUtcTimestamp(sample.fromAt) : NaN;
  const end = sample.toAt ? parseUtcTimestamp(sample.toAt) : NaN;
  const dates = Number.isFinite(end)
    ? (start < end ? timestampFormat.formatRange(start, end) : timestampFormat.format(end))
    : null;
  const decimals = Math.min(12, Math.max(2, Math.ceil(-Math.log10(step))));
  const range = unit
    ? `${creditNumber(sample.from, decimals)} → ${creditNumber(sample.to, decimals)} ${unit}`
    : `${formatPercent(sample.from)} → ${formatPercent(sample.to)}`;

  return (
    <li className="quota-sample">
      <div className="quota-sample-reading">
        <strong className="quota-sample-range">{range}</strong>
        {dates ? <span className="quota-sample-time">{dates}{sample.historical ? ' · 历史' : ''}</span> : null}
      </div>
      <div className="quota-sample-values">
        {sample.costMicros !== undefined ? (
          <span className="quota-sample-chip quota-sample-price" data-excluded={sample.costExcluded}>
            <span className="quota-sample-fill" aria-hidden="true" style={{ inlineSize: `${sample.costMicros / maxCost * 100}%` }} />
            <span>API</span><QuotaMoney micros={sample.costMicros} />
            {sample.costExcluded ? <small>未计入</small> : null}
          </span>
        ) : <span className="quota-sample-chip">价格未匹配</span>}
        {sample.tokens !== undefined ? (
          <span className="quota-sample-chip" data-excluded={sample.tokenExcluded}>
            <span>Token</span>{formatTokens(sample.tokens)}
            {sample.tokenExcluded ? <small>未计入</small> : null}
          </span>
        ) : null}
      </div>
    </li>
  );
}
