import { ChevronRight } from 'lucide-react';
import { useEffect, useState } from 'react';
import type { TokenPlanEstimate, WindowAccount, WindowAmount, WindowView } from '../api.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { useI18n } from '../i18n/index.js';
import { formatCreditAmount, parseUtcTimestamp } from '../format.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { creditSpending, displayedBalances, isCreditAmount, remainingPercent, windowName } from './quotaData.js';
import { quotaDate, quotaEvidence, windowForecast } from './quotaForecast.js';

export function ProviderDot({ provider }: { provider: string }) {
  return <i className="tm-provider-dot" data-provider={provider} aria-hidden="true" />;
}

// A failed report refresh may leave the same reading on screen across its reset.
export function useQuotaNow(resetAt: string | undefined, reportedNow = Date.now()) {
  const [tick, setTick] = useState(0);
  const now = Math.max(reportedNow, tick);
  const reset = resetAt ? parseUtcTimestamp(resetAt) : NaN;
  useEffect(() => {
    if (!(reset > now)) return;
    const timer = window.setTimeout(() => setTick(Date.now()), Math.min(reset - Date.now(), 2_147_483_647));
    return () => window.clearTimeout(timer);
  }, [reset, now]);
  return now;
}

export function ResetTime({ window, now }: { window: WindowView; now: number }) {
  const i18n = useI18n();
  const reset = window.resetAt ? parseUtcTimestamp(window.resetAt) : NaN;
  if (!Number.isFinite(reset)) return null;
  return <span className="tm-quota-reset whitespace-nowrap" title={i18n.time(reset)}>
    {reset > now ? i18n.t('resetIn', { time: i18n.duration(reset - now) }) : i18n.t('noReset')}
  </span>;
}

type Forecast = ReturnType<typeof windowForecast>;

export function QuotaBadge({ window, forecast = quotaEvidence(window) }: {
  window: WindowView; forecast?: ReturnType<typeof quotaEvidence>;
}) {
  const { t, signedPercent } = useI18n();
  if (forecast.expired || window.conflict) return null;
  if (forecast.historical || forecast.first) {
    return <span className="tm-badge">{t(forecast.first ? 'pending' : 'historicalEstimate')}</span>;
  }
  const { status, deltaPercent, referenceRounds } = compareQuotaRounds(forecast.comparisonBasis);
  if (deltaPercent === null) return null;
  return <span className="tm-badge" data-tone={status === 'shrink' ? 'warn' : 'ok'}>
    {t(status === 'stable' ? 'stable' : 'quotaRoundChange', {
      count: referenceRounds, value: signedPercent(deltaPercent / 100),
    })}
  </span>;
}

export function QuotaBalance({ provider, balance, compact }: {
  provider: string; balance: WindowAmount; compact?: 'badge' | 'inline';
}) {
  const { t, money } = useI18n();
  const isCredit = isCreditAmount(provider, balance);
  if (compact && isCredit) {
    const amount = formatCreditAmount(balance.amount, true);
    return <span className={compact === 'badge' ? 'tm-credit-badge tm-mono' : undefined} title={balance.amount}>
      {t('creditAmount', { value: amount })}
    </span>;
  }
  const amount = isCredit ? formatCreditAmount(balance.amount) : balance.amount;
  return <div className="tm-inline tm-wallet">
    <span>{t(isCredit ? 'credits' : 'wallet')}</span>
    <strong title={balance.amount}>{amount}{!isCredit && balance.unit ? ' ' + balance.unit : ''}</strong>
    {balance.valuation?.costMicros !== undefined && <span className="tm-cost">
      {t('estimate', { amount: money(balance.valuation.costMicros) })} {t('apiEquivalent')}
    </span>}
  </div>;
}

export function CreditQuota({ provider, window, balance, now }: { provider: string; window: WindowView; balance: WindowAmount; now: number }) {
  const i18n = useI18n();
  const reset = window.resetAt ? parseUtcTimestamp(window.resetAt) : NaN;
  const available = balance.valuation?.costMicros;
  const plan = balance.modelPlan;
  const plannedSpend = plan?.totalCostMicros;
  const estimate = available !== undefined && plannedSpend && !plan?.error && plan?.totalTokens !== undefined
    ? plan.totalTokens * available / plannedSpend : balance.valuation?.tokens;
  return <div className="tm-credit-spending">
    <div className="tm-inline flex-wrap">
      <span className="tm-badge" data-tone="cost">{i18n.t('usingCredits')}</span>
      <QuotaBalance provider={provider} balance={balance} />
      {estimate !== undefined && <span className="tm-muted">{i18n.t('expectedTokens', { value: i18n.tokens(estimate) })}</span>}
    </div>
    {reset > now && <small className="tm-muted" title={i18n.time(reset)}>{i18n.t('baseQuotaReset', { time: i18n.duration(reset - now) })}</small>}
  </div>;
}

export function PlanBreakdown({ forecast, view }: { forecast: Forecast; view: 'quick' | 'monitor' | 'detail' | 'pool' | 'inline' }) {
  const i18n = useI18n();
  const limit = view === 'quick' ? 2 : view === 'detail' ? Infinity : 3;
  const allocations = forecast.allocations;
  if (!allocations.length || (view === 'monitor' && allocations.length === 1)) return null;
  const shortLabels = view === 'inline' && allocations.map(({ label }) => {
    const family = label.match(/^claude[ -]([a-z]+)\b/i)?.[1];
    return family ? family[0].toUpperCase() + family.slice(1) : label;
  });
  const items = (amount: 'remaining' | 'full') => (
    <div className="tm-split-items">
      {view === 'inline' && (i18n.locale === 'zh-CN' ? '（' : '(')}
      {allocations.slice(0, limit).map((row, index) => (
        <span key={row.modelId} className="tm-split-item">
          {view === 'monitor' && <i aria-hidden="true" />}
          <span className="truncate" title={row.label}>
            {shortLabels && shortLabels[0] !== shortLabels[1] ? shortLabels[index] : row.label}
          </span>
          <AnimatedMetric value={row[amount]} format={i18n.tokens} />
          {view === 'monitor' && row.share !== undefined && <small>({i18n.percent(row.share)})</small>}
        </span>
      ))}
      {view === 'inline' && (i18n.locale === 'zh-CN' ? '）' : ')')}
      {allocations.length > limit && <span className="whitespace-nowrap"
        title={allocations.slice(limit).map((row) => row.label + ' ' + i18n.tokens(row[amount])).join(' · ')}>
        {i18n.t('moreModels', { count: allocations.length - limit })}
      </span>}
    </div>
  );
  if (view === 'detail') return <div className="tm-plan-breakdown tm-plan-detail">
    <div className="tm-plan-row"><strong>{i18n.t('planRemainder')}</strong>{items('remaining')}</div>
    {forecast.full !== undefined && forecast.full > 0 && <>
      <div className="tm-plan-divider" />
      <div className="tm-plan-row"><strong>{i18n.t('planFullWindow')}</strong>{items('full')}</div>
    </>}
  </div>;
  return <div className={'tm-plan-breakdown tm-plan-' + view}>
    {items('remaining')}
    {view === 'monitor' && allocations.length === 2 && <small>{i18n.t('estimatedFromCache')}</small>}
  </div>;
}

function EstimateLine({ tokens, cost, full = false, separateSources }: {
  tokens?: number; cost?: number; full?: boolean; separateSources: boolean;
}) {
  const i18n = useI18n();
  if (tokens === undefined && cost === undefined) return null;
  const label = full ? separateSources ? 'segmentFullTokens' : 'fullTokens'
    : separateSources ? 'planAvailableTokens' : 'availableTokens';
  return <span className={full ? 'tm-quota-full tm-cost' : 'tm-quota-available'}>
    {tokens !== undefined && <AnimatedMetric value={tokens}
      format={value => i18n.t(label, { value: i18n.tokens(value) })} />}
    {cost !== undefined && <AnimatedMetric value={cost} format={value => {
      const amount = i18n.money(value, full);
      if (tokens === undefined) return i18n.t(full ? 'fullCost' : 'availableCost', { value: amount });
      return full ? amount : i18n.t('equivalentCost', { value: amount });
    }} />}
  </span>;
}

export function EstimateWarnings({ forecast }: { forecast: Forecast }) {
  const { t } = useI18n();
  return <>
    {forecast.missingPrice && <span className="tm-warn">{t(forecast.onlyCurrentUnpriced ? 'currentApiUnknown' : 'apiUnknown')}</span>}
    {forecast.missingTokens && <span className="tm-warn">{t('tokensMissing')}</span>}
  </>;
}

export function ProviderQuotaCard({ account, window, title, plan, now: reportedNow, quick = false, secondary, selected, onOpen }: {
  account: WindowAccount; window: WindowView; title?: string; plan?: TokenPlanEstimate; now: number;
  quick?: boolean; secondary?: boolean; selected?: boolean; onOpen: () => void;
}) {
  const i18n = useI18n();
  const now = useQuotaNow(window.resetAt, reportedNow);
  const forecast = windowForecast(window, plan, now);
  const spending = creditSpending(account, window, now);
  const pool = account.provider === 'antigravity';
  const remaining = forecast.expired ? undefined : remainingPercent(window);
  const tone = remaining !== undefined && remaining <= 20 ? 'danger' : remaining !== undefined && remaining < 45 ? 'warn' : 'ok';
  const name = windowName(account, window, i18n.locale);
  const single = !pool && forecast.allocations.length === 1 ? forecast.allocations[0].label : undefined;
  const inlinePair = secondary && !pool && forecast.allocations.length === 2;
  const percent = remaining !== undefined && <AnimatedMetric className="tm-quota-percent tm-mono" value={remaining}
    format={value => i18n.percent(value / 100)} />;
  const available = <EstimateLine tokens={forecast.tokens} cost={forecast.available} separateSources={forecast.separateSources} />;
  const reading = quick && forecast.expired ? undefined : forecast.reading;
  const balances = quick ? displayedBalances(account).filter(balance => balance !== spending) : [];

  return <article className={'tm-quota-window ' + (quick ? 'tm-quota-quick' : pool ? 'tm-quota-pool' : 'tm-quota-main')}
    data-selected={selected} data-secondary={secondary && !pool} onClick={onOpen}>
    <div className="tm-quota-window-heading">
      {title && <div className="tm-inline min-w-0"><ProviderDot provider={account.provider} />
        <strong className="truncate" title={title}>{title}</strong>
      </div>}
      <span className={quick ? 'tm-badge' : 'tm-window-name'} title={name}>{name}</span>
      {!quick && !spending && <>{percent}
        <div className="tm-quota-projection">
          {available}
          {single && <span className="tm-muted truncate" title={single}>({single})</span>}
          {inlinePair && <PlanBreakdown forecast={forecast} view="inline" />}
        </div>
      </>}
      {!spending && <ResetTime window={window} now={now} />}
    </div>
    {spending && <CreditQuota provider={account.provider} window={window} balance={spending} now={now} />}
    {quick && !spending && <div className="tm-quota-amount">{percent}{available}</div>}
    {!spending && remaining !== undefined && <div className="tm-quota-meter" data-tone={tone} role="progressbar"
      aria-label={i18n.t('remaining', { value: i18n.percent(remaining / 100) })} aria-valuenow={remaining}>
      <span style={{ transform: 'scaleX(' + remaining / 100 + ')' }} />
    </div>}
    {!spending && !quick && !pool && !inlinePair && <PlanBreakdown forecast={forecast} view="monitor" />}
    <div className="tm-quota-window-foot">
      <EstimateLine full tokens={forecast.fullTokens} cost={forecast.full} separateSources={forecast.separateSources} />
      <QuotaBadge window={window} forecast={forecast} />
      {reading && <span className="tm-quota-reading">
        <span>{i18n.t(reading.adjacent ? 'adjacentReading' : 'pastReading')}
          {reading.remainingPercent !== undefined && <>
            <span aria-hidden="true"> {i18n.percent(reading.remainingPercent / 100)}</span>
            <span className="sr-only"> {i18n.t('remainingThen', { value: i18n.percent(reading.remainingPercent / 100) })}</span>
          </>}</span>
        <time dateTime={reading.at}>{quotaDate(reading.at, i18n.locale)}</time>
      </span>}
      {!forecast.expired && window.conflict && <span className="tm-badge" data-tone="warn">{i18n.t('conflict')}</span>}
      {window.incomplete && <span className="tm-badge" data-tone="warn">{i18n.t('partial')}</span>}
      {!spending && !quick && pool && <PlanBreakdown forecast={forecast} view="pool" />}
      {!quick && !pool && <Button type="button" className="tm-card-hit" size="xs" variant="ghost" aria-label={i18n.t('windowDetail') + ' · ' + name}>
        {i18n.t(selected ? 'expanded' : 'details')} {!selected && <ChevronRight />}
      </Button>}
    </div>
    <EstimateWarnings forecast={forecast} />
    {quick && <div className="tm-quota-extras">
      {!spending && !pool && forecast.allocations.length > 0 && <span>{i18n.t('defaultPlan')}</span>}
      {!spending && <PlanBreakdown forecast={forecast} view="quick" />}
      {balances.map((balance, index) =>
        <QuotaBalance key={index} provider={account.provider} balance={balance} compact={pool ? 'inline' : undefined} />)}
    </div>}
    {(quick || pool) && <Button type="button" className="tm-card-hit sr-only" size="xs" variant="ghost"
      aria-label={i18n.t('windowDetail') + ' · ' + (title ? title + ' · ' : '') + name} />}
  </article>;
}
