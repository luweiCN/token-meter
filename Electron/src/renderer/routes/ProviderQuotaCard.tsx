import { ChevronRight } from 'lucide-react';
import type { TokenPlanEstimate, WindowAccount, WindowAmount, WindowView } from '../api.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { useI18n } from '../i18n/index.js';
import { formatCreditAmount, parseUtcTimestamp } from '../format.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { creditSpending, displayedBalances, isCreditAmount, remainingPercent, windowName } from './quotaData.js';
import { windowForecast } from './quotaForecast.js';

export function ProviderDot({ provider }: { provider: string }) {
  return <i className="tm-provider-dot" data-provider={provider} aria-hidden="true" />;
}

export function ResetTime({ window, now }: { window: WindowView; now: number }) {
  const i18n = useI18n();
  const reset = window.resetAt ? parseUtcTimestamp(window.resetAt) : NaN;
  if (!Number.isFinite(reset)) return null;
  return <span className="tm-muted whitespace-nowrap" title={i18n.time(reset)}>
    {reset > now ? i18n.t('resetIn', { time: i18n.duration(reset - now) }) : i18n.t('noReset')}
  </span>;
}

export function QuotaBadge({ window, fullEstimate }: { window: WindowView; fullEstimate?: number }) {
  const { t, signedPercent } = useI18n();
  const { status, deltaPercent, referenceRounds } = compareQuotaRounds(window.basis);
  if (deltaPercent === null && fullEstimate !== undefined) return null;
  const tone = status === 'shrink' ? 'warn' : status === 'pending' ? 'muted' : 'ok';
  const label = deltaPercent === null ? t('pending') : t(status === 'stable' ? 'stable' : 'quotaRoundChange', {
    count: referenceRounds, value: signedPercent(deltaPercent / 100),
  });
  return <span className="tm-badge" data-tone={tone}>{label}</span>;
}

export function QuotaBalance({ provider, balance }: { provider: string; balance: WindowAmount }) {
  const { t, money } = useI18n();
  const isCredit = isCreditAmount(provider, balance);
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
      {estimate !== undefined && Math.round(estimate) > 0 && <span className="tm-muted">{i18n.t('expectedTokens', { value: i18n.tokens(estimate) })}</span>}
    </div>
    {reset > now && <small className="tm-muted" title={i18n.time(reset)}>{i18n.t('baseQuotaReset', { time: i18n.duration(reset - now) })}</small>}
  </div>;
}

export function PlanBreakdown({ forecast, view }: { forecast: ReturnType<typeof windowForecast>; view: 'quick' | 'monitor' | 'detail' }) {
  const i18n = useI18n();
  const limit = view === 'quick' ? 2 : view === 'monitor' ? 3 : Infinity;
  const allocations = forecast.allocations;
  if (allocations.length === 0 || (view === 'monitor' && allocations.length === 1)) return null;

  return <div className={'tm-plan-breakdown tm-plan-' + view}>
    {view !== 'monitor' && <strong className="whitespace-nowrap">{i18n.t(view === 'detail' ? 'planRemainder' : 'defaultPlan')}</strong>}
    <div className="tm-split-items">
      {allocations.slice(0, limit).map((row) => (
        <span key={row.modelId} className="tm-split-item">
          <i aria-hidden="true" /><span className="truncate" title={row.label}>{row.label}</span>
          <AnimatedMetric className="tm-mono" value={row.remaining} format={i18n.tokens} />
          {view === 'monitor' && row.share !== undefined && <small>({i18n.percent(row.share)})</small>}
          {view === 'detail' && row.promptCache && <small>
            {i18n.t('cacheHit')} {i18n.percent(row.promptCache.medianHitRate)}
          </small>}
        </span>
      ))}
      {allocations.length > limit && view === 'monitor' && <span className="whitespace-nowrap"
        title={allocations.slice(limit).map((row) => row.label + ' ' + i18n.tokens(row.remaining)).join(' · ')}>
        {i18n.t('moreModels', { count: allocations.length - limit })}
      </span>}
    </div>
    {view === 'monitor' && allocations.length === 2 && <small>{i18n.t('estimatedFromCache')}</small>}
  </div>;
}

export function ProviderQuotaCard({ account, window, title, plan, now, quick = false, selected, onOpen }: {
  account: WindowAccount; window: WindowView; title?: string; plan?: TokenPlanEstimate; now: number;
  quick?: boolean; selected?: boolean; onOpen: () => void;
}) {
  const i18n = useI18n();
  const forecast = windowForecast(window, plan, now);
  const spending = creditSpending(account, window, now);
  const remaining = remainingPercent(window);
  const tone = remaining !== undefined && remaining <= 20 ? 'danger' : remaining !== undefined && remaining < 45 ? 'warn' : 'ok';
  const name = windowName(account, window);
  const single = !quick && forecast.allocations.length === 1 ? forecast.allocations[0].label : undefined;
  const available = <span className="tm-quota-available" title={single}>
    {i18n.t('available')} <AnimatedMetric value={forecast.available} format={(value) => i18n.t('estimate', { amount: i18n.money(value) })} />
    {forecast.tokens !== undefined ? <>
      {' · '}<AnimatedMetric value={forecast.tokens} format={(value) => i18n.t('expectedTokens', { value: i18n.tokens(value) })} />
    </> : null}
    {single ? ' (' + single + ')' : null}
  </span>;

  return <article className={'tm-quota-window ' + (quick ? 'tm-quota-quick' : '')} data-selected={selected} onClick={onOpen}>
    <div className="tm-quota-window-heading">
      {title && <div className="tm-inline min-w-0"><ProviderDot provider={account.provider} />
        <strong className="truncate" title={title}>{title}</strong>
      </div>}
      <span className={quick ? 'tm-badge' : 'tm-window-name'} title={name}>{name}</span>
      {!quick && !spending && <AnimatedMetric className="tm-quota-percent tm-mono" value={remaining}
        format={(value) => i18n.percent(value / 100)} />}
      {!spending && single && available}
      <div className="grow" />
      {!spending && <ResetTime window={window} now={now} />}
    </div>
    {spending && <CreditQuota provider={account.provider} window={window} balance={spending} now={now} />}
    {!spending && !single && <div className="tm-quota-amount">
      {quick && <AnimatedMetric className="tm-quota-percent tm-mono" value={remaining}
        format={(value) => i18n.percent(value / 100)} />}
      {available}
    </div>}
    {!spending && remaining !== undefined ? <div className="tm-quota-meter" data-tone={tone} role="progressbar"
      aria-label={i18n.t('remaining', { value: i18n.percent(remaining / 100) })} aria-valuenow={remaining}>
      <span style={{ transform: 'scaleX(' + remaining / 100 + ')' }} />
    </div> : null}
    {!spending && !quick && <PlanBreakdown forecast={forecast} view="monitor" />}
    <div className="tm-quota-window-foot">
      <span className="tm-cost">{i18n.t('fullWindow')} <AnimatedMetric value={forecast.full}
        format={(value) => i18n.t('estimate', { amount: i18n.money(value) })} /></span>
      <QuotaBadge window={window} fullEstimate={forecast.full} />
      {window.conflict && <span className="tm-badge" data-tone="warn">{i18n.t('conflict')}</span>}
      {window.incomplete && <span className="tm-badge" data-tone="warn">{i18n.t('partial')}</span>}
      <Button type="button" className="tm-card-hit" size="xs" variant="ghost"
        aria-label={i18n.t('windowDetail') + ' · ' + (title ? title + ' · ' : '') + name}>
        {!quick && <>{i18n.t('details')} <ChevronRight /></>}
      </Button>
    </div>
    {!spending && quick && <PlanBreakdown forecast={forecast} view="quick" />}
    {quick && displayedBalances(account).filter((balance) => balance !== spending).map((balance, index) =>
      <QuotaBalance key={index} provider={account.provider} balance={balance} />)}
  </article>;
}
