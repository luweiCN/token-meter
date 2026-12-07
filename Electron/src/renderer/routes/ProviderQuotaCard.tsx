import { ChevronRight } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useEffect, useId, useState, type ReactNode } from 'react';

import type { MeterSample, QuotaValuation, QuotaWindowBasis, TokenPlanResult, WindowAccount, WindowAmount, WindowProviderPlan, WindowView } from '../api.js';
import { QuotaTrendChart } from '../charts/QuotaTrendChart.js';
import { DetailDialog } from '../components/DetailDialog.js';
import { ProviderBrandMark } from '../components/ProviderBrandMark.js';
import { Button, Pager } from '../components/ui.js';
import { formatCreditAmount, formatTokens, parseUtcTimestamp } from '../format.js';
import { quotaWindowLabel } from '../providers.js';
import { QuotaMoney } from './QuotaMoney.js';
import { PlanEditor, PlanSummary, QuotaPlanPicker } from './TokenEstimator.js';
import { planInput, quotaPoolId, type TokenEstimatorScope, type TokenPlan, type TokenQuotaPool } from './tokenEstimate.js';
import type { ProviderTokenPlans, TokenPlanChange } from './tokenPlanStore.js';

interface QuotaWindow {
  window: WindowView;
  label: string;
}

interface QuotaPool {
  id: TokenQuotaPool;
  name: string;
  windows: QuotaWindow[];
}

interface QuotaPlanControls {
  providerName: string;
  scopes: readonly TokenEstimatorScope[];
  saved: ProviderTokenPlans;
  updating: boolean;
  failed: boolean;
  onChange: (change: TokenPlanChange) => boolean;
}

const decimalFormat = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2 });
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

function readingRange(first: string | undefined, last: string | undefined) {
  if (!first || !last) return null;
  const start = parseUtcTimestamp(first);
  const end = parseUtcTimestamp(last);
  if (!Number.isFinite(start) || !Number.isFinite(end)) return null;
  return start < end ? timestampFormat.formatRange(start, end) : timestampFormat.format(end);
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
          poolLabel: pool.name || undefined,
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
    scopes.push({ id: 'provider-models', label: '按模型计算', models: providerPlan.models, providerOnly: true });
  }
  return { id: provider, name, primary, other, scopes, providerEstimate: providerPlan?.modelPlan };
}

export function ProviderQuotaCard({ quota, saved, onChange, reload }: {
  quota: ReturnType<typeof quotaProviderCard>;
  saved: ProviderTokenPlans;
  onChange: (change: TokenPlanChange) => boolean;
  reload: () => Promise<void>;
}) {
  const { id: provider, name, primary, other, scopes, providerEstimate } = quota;
  const titleId = useId();
  const [publication, setPublication] = useState<{ plan?: TokenPlan; failed?: boolean }>();
  const active = saved.plans.find((plan) => plan.id === saved.activeId);
  const headerIdentity = primary.length === 1 ? accountIdentity(primary[0]) : null;
  const updating = publication?.plan !== active;
  const failed = !updating && Boolean(publication?.failed);
  const controls: QuotaPlanControls = { providerName: name, scopes, saved, updating, failed, onChange };

  useEffect(() => {
    let obsolete = false;
    const published = active ? { id: active.id, name: active.name, entries: active.entries.map(planInput) } : null;
    window.tokenMeter.windows.saveActiveTokenPlan(provider, published).then(async (changed) => {
      if (obsolete) return;
      if (changed || active) await reload();
      if (!obsolete) setPublication({ plan: active });
    }).catch(() => {
      if (!obsolete) setPublication({ plan: active, failed: true });
    });
    return () => { obsolete = true; };
  }, [active, provider, reload]);

  if (primary.length === 0 && saved.plans.length === 0) return null;

  return (
    <article className="quota-provider" data-provider={provider} aria-labelledby={titleId}>
      <header className="quota-provider-heading">
        <ProviderBrandMark providerId={provider} />
        <div>
          <h2 id={titleId}>{name}</h2>
          {headerIdentity ? <p className="quota-identity">{headerIdentity}</p> : null}
        </div>
        {primary.length === 0 && saved.plans.length > 0 ? (
          <QuotaEstimateDetails title={name} plan={selectedEstimate(providerEstimate, controls)} controls={controls} providerOnly />
        ) : null}
      </header>
      {failed ? <p className="token-estimator-error" role="status">无法应用方案。重新打开额度页面可重试。</p> : null}
      {primary.map((entry) => (
        <QuotaAccount account={entry} providerName={name} identity={headerIdentity ? null : accountIdentity(entry)}
          controls={controls}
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

function selectedEstimate(estimate?: TokenPlanResult, controls?: QuotaPlanControls): TokenPlanResult | undefined {
  return controls && !controls.updating && !controls.failed && estimate?.id === controls.saved.activeId ? estimate : undefined;
}

function planTokensForBudget(plan: TokenPlanResult, budget?: number): number | undefined {
  if (budget === undefined || plan.totalTokens === undefined || !plan.totalCostMicros) return;
  const tokens = Math.floor(plan.totalTokens * (budget / plan.totalCostMicros));
  return Number.isSafeInteger(tokens) && tokens >= 0 ? tokens : undefined;
}

function QuotaAccount({ account, providerName, identity, controls }: {
  account: WindowAccount;
  providerName: string;
  identity?: string | null;
  controls?: QuotaPlanControls;
}) {
  const pools = quotaPools(account.provider, account.windows);
  const title = [providerName, identity].filter(Boolean).join(' · ');

  return (
    <div className="quota-account">
      {identity ? <p className="quota-identity">{identity}</p> : null}
      {pools.map((pool) => (
        <div className="quota-pool" key={pool.name}>
          {pool.name ? <h3>{pool.name}</h3> : null}
          <div className="quota-windows">
            {pool.windows.map((item) => <WindowValue key={item.window.id} {...item} controls={controls}
              poolName={pool.name} accountTitle={title} provider={account.provider} />)}
          </div>
        </div>
      ))}
      {account.balances?.map((balance, index) => {
        if (!hasReportedAmount(balance)) return null;
        return <AccountAmount key={`${balance.label}:${balance.unit ?? ''}:${index}`} balance={balance}
          provider={account.provider} accountTitle={title} controls={controls} />;
      })}
    </div>
  );
}

function WindowValue({ window, label, poolName, accountTitle, provider, controls }: QuotaWindow & {
  poolName: string;
  accountTitle: string;
  provider: string;
  controls?: QuotaPlanControls;
}) {
  const remaining = remainingPercent(window);
  const reset = dateLabel(window.resetAt);
  const expired = Boolean(window.resetAt && parseUtcTimestamp(window.resetAt) <= Date.now());
  const valuation = expired ? undefined : window.valuation;
  const currentPlan = expired ? undefined : selectedEstimate(window.modelPlan, controls);
  const headingId = useId();
  const Heading = poolName ? 'h4' : 'h3';

  const remainingCost = remaining === 0 ? undefined : valuation?.costMicros;
  const remainingTokens = remaining === 0 || controls?.updating ? undefined
    : currentPlan ? planTokensForBudget(currentPlan, remainingCost) : valuation?.tokens;
  const hasRemainEstimate = remainingCost !== undefined || remainingTokens !== undefined;
  const planBudget = currentPlan?.budgetMicros;
  const planCost = currentPlan?.totalCostMicros;
  const planFits = planBudget !== undefined && planBudget > 0 && planCost !== undefined && planCost <= planBudget;
  const fullTokens = controls?.updating ? undefined : currentPlan
    ? (planFits ? currentPlan.totalTokens : undefined) : valuation?.fullTokens;
  const hasFullEstimate = valuation?.fullCostMicros !== undefined || fullTokens !== undefined;
  const hasAnyEstimate = hasRemainEstimate || hasFullEstimate;
  const hasDetails = hasAnyEstimate || window.valuation || window.basis || Boolean(controls?.saved.plans.length);
  const summary = hasAnyEstimate ? (
    <div className="quota-estimate-grid">
      {hasRemainEstimate ? <EstimateTile kind="remaining" label="当前可用" cost={remainingCost} tokens={remainingTokens} /> : null}
      {hasFullEstimate ? <EstimateTile kind="full" label="整窗估算" cost={valuation?.fullCostMicros} tokens={fullTokens} /> : null}
    </div>
  ) : null;

  return (
    <section className="quota-window" aria-labelledby={headingId}>
      <header className="quota-window-head">
        <Heading id={headingId} className="quota-window-tag">{label}</Heading>
        {reset && !expired ? <span className="quota-meta">{reset} 重置</span> : null}
        {expired && window.readingAt ? <span className="quota-meta">{dateLabel(window.readingAt)} 读数</span> : null}
        {hasDetails ? (
          <QuotaEstimateDetails valuation={window.basis ? valuation : window.valuation} basis={window.basis}
            title={[accountTitle, poolName, label].filter(Boolean).join(' · ')} plan={currentPlan} summary={summary} controls={controls}
            shared={provider === 'grok' && window.id === 'grok-7d'} />
        ) : !expired ? <span className="quota-meta quota-estimate-pending">等待用量样本</span> : null}
      </header>
      <div className="quota-gauge" data-low={remaining !== undefined && remaining < 20}>
        {remaining !== undefined ? (
          <>
            <div className="quota-gauge-value">
              <span className="quota-meta">剩余</span>
              <strong>{formatPercent(remaining)}</strong>
              <CardMoneyEstimate micros={remainingCost} />
            </div>
            <span className="quota-track" aria-hidden="true"><span style={{ inlineSize: `${remaining}%` }} /></span>
          </>
        ) : <span className="quota-meta">余量未上报</span>}
      </div>
    </section>
  );
}

function CardMoneyEstimate({ micros }: { micros: number | undefined }) {
  if (micros === undefined) return null;
  return (
    <span className="quota-card-estimate">
      <QuotaMoney micros={micros} approximate />
      <small>API 等值</small>
    </span>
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
      {cost !== undefined ? <dd className="quota-estimate-money"><QuotaMoney micros={cost} approximate /><span>API 等值</span></dd> : null}
      {tokens !== undefined ? (
        <dd className="quota-estimate-tokens">{cost === undefined ? '约 ' : ''}{formatTokens(tokens)} <span>Token</span></dd>
      ) : null}
      {cost === undefined ? <dd className="quota-meta">费用样本不足</dd> : null}
    </dl>
  );
}

function AccountAmount({ balance, provider, accountTitle, controls }: {
  balance: WindowAmount;
  provider: string;
  accountTitle: string;
  controls?: QuotaPlanControls;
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
  const amount = formatCreditAmount(balance.amount);
  const valuation = balance.valuation;
  const plan = selectedEstimate(balance.modelPlan, controls);
  return (
    <section className="quota-credit" aria-label="积分">
      <header className="quota-window-head">
        <h3 className="quota-window-tag">积分</h3>
        <span className="quota-credit-count" title={`${balance.amount} ${unit}`}>{amount} {unit}</span>
        <CardMoneyEstimate micros={valuation?.costMicros} />
        {valuation || controls?.saved.plans.length ? (
          <QuotaEstimateDetails valuation={valuation} title={`${accountTitle} · 积分`} unit={unit} plan={plan} controls={controls}
            summary={valuation ? <EstimateTile kind="credits" label="积分折合" cost={valuation.costMicros}
              tokens={plan || controls?.updating ? undefined : valuation.tokens} /> : null} />
        ) : null}
      </header>
    </section>
  );
}

function QuotaEstimateDetails({ valuation, basis, title, unit, shared, plan, providerOnly, summary, controls }: {
  valuation?: QuotaValuation;
  basis?: QuotaWindowBasis;
  title: string;
  unit?: string;
  shared?: boolean;
  plan?: TokenPlanResult;
  providerOnly?: boolean;
  summary?: ReactNode;
  controls?: QuotaPlanControls;
}) {
  const [editing, setEditing] = useState<TokenPlan>();
  const label = providerOnly ? '方案预估' : '额度预估';
  const overview = (
    <>
      {summary}
      {plan ? <PlanSummary estimate={plan} providerOnly={providerOnly} /> : null}
      {controls?.updating ? <p className="quota-meta" role="status">正在更新方案预估…</p> : null}
      {controls?.failed ? <p className="quota-meta" role="status">无法应用方案。重新打开额度页面可重试。</p> : null}
      {!summary && !plan && !basis && !valuation && !controls?.updating && !controls?.failed
        ? <p className="quota-meta">{controls?.saved.activeId ? '暂无此方案的预估' : '暂无预估结果'}</p> : null}
      {basis || valuation ? <h3 className="quota-estimate-heading">估算依据</h3> : null}
    </>
  );
  return (
    <Dialog.Root onOpenChange={(open) => { if (!open) setEditing(undefined); }}>
      <Dialog.Trigger asChild>
        <Button className="quota-estimate-button" aria-label={`查看 ${title} 的${label}`}>
          {label}<ChevronRight size={14} aria-hidden="true" />
        </Button>
      </Dialog.Trigger>
      <DetailDialog title={editing && controls ? controls.providerName + ' · 编辑 Token 方案' : title + ' · ' + label} wide
        className={editing ? 'token-estimator-dialog' : 'quota-evidence-dialog'} preventOutsideClose={Boolean(editing)}
        back={editing ? { label: '返回额度预估', onClick: () => setEditing(undefined) } : undefined}>
        {editing && controls ? (
          <PlanEditor scopes={controls.scopes} plan={editing} onChange={controls.onChange} onDone={() => setEditing(undefined)} />
        ) : (
          <>
            {controls && controls.saved.plans.length > 0 ? (
              <QuotaPlanPicker saved={controls.saved} onChange={controls.onChange} onEdit={setEditing}
                canEdit={controls.scopes.length > 0} />
            ) : null}
            {valuation && !basis ? <EvidenceBody valuation={valuation} unit={unit} shared={shared}>{overview}</EvidenceBody> : (
              <div className="quota-evidence">
                {overview}
                {basis ? <WindowBasisBody basis={basis} valuation={valuation} shared={shared} /> : null}
              </div>
            )}
          </>
        )}
      </DetailDialog>
    </Dialog.Root>
  );
}

function WindowBasisBody({ basis, valuation, shared }: { basis: QuotaWindowBasis; valuation?: QuotaValuation; shared?: boolean }) {
  const cycles = [{ label: '本窗口', cycle: basis.current }, { label: '上个窗口', cycle: basis.previous }];
  const maxCost = cycles.reduce((max, { cycle }) => (
    (cycle?.samples ?? []).reduce((peak, sample) => Math.max(peak, sample.costMicros ?? 0), max)
  ), 1);
  return (
    <>
      <QuotaTrendChart basis={basis} />
      {valuation ? (
        <div className="quota-evidence-summary">
          <div className="quota-evidence-typical">
            <span>{valuation.step < 5 ? '初步估算' : '每段中位数'} · {decimalFormat.format(valuation.step)} 个百分点</span>
            {valuation.stepCostMicros !== undefined ? <strong><QuotaMoney micros={valuation.stepCostMicros} /> <small>API</small></strong> : null}
            {valuation.stepTokens !== undefined ? <strong>{formatTokens(valuation.stepTokens)} <small>Token</small></strong> : null}
          </div>
          {shared ? <p>周额度在 Grok 产品间共享。估算采用匹配到的 Build 用量。</p> : null}
        </div>
      ) : null}
      {cycles.map(({ label, cycle }) => {
        const samples = cycle?.samples ?? [];
        const dates = readingRange(cycle?.readings[0]?.at, cycle?.readings.at(-1)?.at);
        return (
          <section className="quota-basis-cycle" aria-label={label} key={label}>
            <header className="quota-basis-cycle-heading">
              <h3 className="quota-evidence-list-heading">{label}</h3>
              {dates ? <span className="quota-meta">{dates}</span> : null}
            </header>
            {samples.length > 0 ? <ul className="quota-samples" aria-label="已用额度分段">
              {samples.map(sample => <EvidenceSample key={`${sample.fromAt ?? ''}:${sample.toAt ?? ''}:${sample.from}:${sample.to}`}
                sample={sample} maxCost={maxCost} />)}
            </ul> : <p className="quota-meta">{cycle ? '暂无额度消耗分段' : '暂无上个窗口读数'}</p>}
          </section>
        );
      })}
    </>
  );
}

function EvidenceBody({ valuation, unit, shared, children }: {
  valuation: QuotaValuation;
  unit?: string;
  shared?: boolean;
  children: ReactNode;
}) {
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
  const stepLabel = unit ? `${formatCreditAmount(step)} ${unit}` : `${step} 个百分点`;

  return (
    <>
      <div className="quota-evidence" key={page}>
        {children}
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
              <EvidenceSample key={`${sample.fromAt ?? ''}:${sample.from}:${first + index}`} sample={sample}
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

function EvidenceSample({ sample, maxCost, unit }: {
  sample: MeterSample;
  maxCost: number;
  unit?: string;
}) {
  const start = sample.fromAt ? parseUtcTimestamp(sample.fromAt) : NaN;
  const end = sample.toAt ? parseUtcTimestamp(sample.toAt) : NaN;
  const dates = Number.isFinite(end)
    ? (start < end ? timestampFormat.formatRange(start, end) : timestampFormat.format(end))
    : null;
  const range = unit
    ? `${formatCreditAmount(sample.from)} → ${formatCreditAmount(sample.to)} ${unit}`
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
