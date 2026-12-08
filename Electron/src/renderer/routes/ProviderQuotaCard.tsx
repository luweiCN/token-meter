import { ChevronRight } from 'lucide-react';
import type { TokenPlanEstimate, WindowAccount, WindowView } from '../api.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { useI18n } from '../i18n/index.js';
import { parseUtcTimestamp } from '../format.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { remainingPercent, windowName } from './quotaData.js';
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

export function QuotaBadge({ window }: { window: WindowView }) {
  const { t, signedPercent } = useI18n();
  const comparison = compareQuotaRounds(window.basis);
  const tone = comparison.status === 'shrink' ? 'warn' : comparison.status === 'stable' ? 'ok' : 'muted';
  return <span className="tm-badge" data-tone={tone}>
    {comparison.deltaPercent === null ? t('pending') : t(comparison.status, {
      count: comparison.referenceRounds, value: signedPercent(comparison.deltaPercent / 100),
    })}
  </span>;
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
          <AnimatedMetric className="tm-mono" value={row.remaining} format={i18n.compact} />
          {view === 'monitor' && row.share !== undefined && <small>({i18n.percent(row.share)})</small>}
          {view === 'detail' && row.promptCache && <small>
            {i18n.t('cacheHit')} {i18n.percent(row.promptCache.medianHitRate)}
          </small>}
        </span>
      ))}
      {allocations.length > limit && view === 'monitor' && <span className="whitespace-nowrap"
        title={allocations.slice(limit).map((row) => row.label + ' ' + i18n.compact(row.remaining)).join(' · ')}>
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
  const remaining = remainingPercent(window);
  const tone = remaining !== undefined && remaining <= 20 ? 'danger' : remaining !== undefined && remaining < 45 ? 'warn' : 'ok';
  const name = windowName(account, window);
  const single = !quick && forecast.allocations.length === 1 ? forecast.allocations[0].label : undefined;
  const available = <span className="tm-quota-available" title={single}>
    {i18n.t('available')} <AnimatedMetric value={forecast.available} format={(value) => i18n.t('estimate', { amount: i18n.money(value) })} />
    {forecast.tokens !== undefined ? <>
      {' · '}<AnimatedMetric value={forecast.tokens} format={(value) => i18n.t('expectedTokens', { value: i18n.compact(value) })} />
    </> : null}
    {single ? ' (' + single + ')' : null}
  </span>;

  return <article className={'tm-quota-window ' + (quick ? 'tm-quota-quick' : '')} data-selected={selected}>
    <div className="tm-quota-window-heading">
      {title && <div className="tm-inline min-w-0"><ProviderDot provider={account.provider} />
        <strong className="truncate" title={title}>{title}</strong>
      </div>}
      <span className={quick ? 'tm-badge' : 'tm-window-name'} title={name}>{name}</span>
      {!quick && <AnimatedMetric className="tm-quota-percent tm-mono" value={remaining}
        format={(value) => i18n.percent(value / 100)} />}
      {single && available}
      <div className="grow" />
      <ResetTime window={window} now={now} />
    </div>
    {!single && <div className="tm-quota-amount">
      {quick && <AnimatedMetric className="tm-quota-percent tm-mono" value={remaining}
        format={(value) => i18n.percent(value / 100)} />}
      {available}
    </div>}
    {remaining !== undefined ? <div className="tm-quota-meter" data-tone={tone} role="progressbar"
      aria-label={i18n.t('remaining', { value: i18n.percent(remaining / 100) })} aria-valuenow={remaining}>
      <span style={{ transform: 'scaleX(' + remaining / 100 + ')' }} />
    </div> : null}
    {!quick && <PlanBreakdown forecast={forecast} view="monitor" />}
    <div className="tm-quota-window-foot">
      <span className="tm-cost">{i18n.t('fullWindow')} <AnimatedMetric value={forecast.full}
        format={(value) => i18n.t('estimate', { amount: i18n.money(value) })} /></span>
      <QuotaBadge window={window} />
      {window.conflict && <span className="tm-badge" data-tone="warn">{i18n.t('conflict')}</span>}
      {window.incomplete && <span className="tm-badge" data-tone="warn">{i18n.t('partial')}</span>}
      <Button className="tm-card-hit" size="xs" variant="ghost" onClick={onOpen}
        aria-label={i18n.t('windowDetail') + ' · ' + (title ? title + ' · ' : '') + name}>
        {!quick && <>{i18n.t('details')} <ChevronRight /></>}
      </Button>
    </div>
    {quick && <PlanBreakdown forecast={forecast} view="quick" />}
    {quick && account.balances?.map((balance) => <span className="tm-muted" key={balance.label}>
      {balance.isCredit ? i18n.t('credits') : i18n.t('wallet')} {balance.amount}
    </span>)}
  </article>;
}
