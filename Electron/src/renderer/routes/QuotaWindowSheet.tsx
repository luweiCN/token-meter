import { ChevronDown } from 'lucide-react';
import { useId, useState } from 'react';
import type { MenubarWindowOrder, MeterSample, TokenPlanEstimate, WindowAccount, WindowModelUsage, WindowView } from '../api.js';
import { QuotaTrendChart } from '../charts/QuotaTrendChart.js';
import { Button } from '../components/ui/button.js';
import { Sheet } from '../components/ui/sheet.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { parseUtcTimestamp } from '../format.js';
import { useI18n } from '../i18n/index.js';
import { CreditQuota, EstimateWarnings, PlanBreakdown, QuotaBalance, useQuotaNow } from './ProviderQuotaCard.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { creditSpending, isShort, orderedQuotaWindows, quotaBalances, remainingPercent, windowName } from './quotaData.js';
import { estimateDates, quotaDate, quotaEvidence, windowForecast } from './quotaForecast.js';

export function QuotaWindowSheet({
  account, title, selected, estimate, windowOrder, open, now: reportedNow, showExpiredHistory = false, onSelect, onClose
}: {
  account: WindowAccount; title: string; selected: WindowView; estimate?: TokenPlanEstimate;
  windowOrder: MenubarWindowOrder; open: boolean; now?: number; showExpiredHistory?: boolean;
  onSelect: (id: string) => void; onClose: () => void;
}) {
  const i18n = useI18n();
  const now = useQuotaNow(selected.resetAt, reportedNow);
  const forecast = windowForecast(selected, estimate, now);
  const { expired, historical, first, recordedUsage, samples, separateSources } = forecast;
  const showHistory = !expired || showExpiredHistory;
  const reading = showHistory ? forecast.reading : undefined;
  const compared = compareQuotaRounds(forecast.comparisonBasis);
  const dates = estimateDates(forecast, i18n.locale, isShort(selected));
  const description = expired
    ? (showExpiredHistory && selected.conflict ? i18n.t('conflict') : i18n.t('noReset'))
    : selected.conflict ? i18n.t('conflict') :
    historical ? dates ? i18n.t('estimateBasis', { date: dates }) : i18n.t('historicalEstimate') :
    compared.deltaPercent !== null ? i18n.t('comparisonWindow', { count: compared.referenceRounds }) :
    first ? i18n.t('pending') : !forecast.estimated ? i18n.t('estimateUnavailable') : undefined;
  const spending = creditSpending(account, selected, now);
  const { credits, other } = quotaBalances(account, spending);
  const models = recordedUsage?.models;
  const recorded = models?.length && !models.some(model => !model.tokens && model.costMicros > 0)
    ? models.reduce((sum, model) => sum + model.tokens, 0) : undefined;
  const cost = models?.length && !models.some(model => model.unknownCost)
    ? models.reduce((sum, model) => sum + model.costMicros, 0) : undefined;
  const metrics = [
    { label: i18n.t(separateSources ? 'planAvailableLabel' : 'estimatedAvailable'), tokens: forecast.tokens, cost: forecast.available },
    { label: i18n.t(separateSources ? 'segmentFullLabel' : 'fullTokenLabel'), tokens: forecast.fullTokens, cost: forecast.full },
    { label: i18n.t('recordedTokenLabel'), tokens: recorded, cost },
  ];
  return <Sheet open={open} className="tm-quota-sheet" title={title + ' · ' + i18n.t('windowDetail')}
    description={description} onClose={onClose} accessory={credits.map((balance, index) =>
      <QuotaBalance key={index} provider={account.provider} balance={balance} compact="badge" />)}>
    <Tabs.Root value={selected.id} onValueChange={onSelect}>
      <TabList label={i18n.t('windowDetail')} options={orderedQuotaWindows(account, windowOrder).map((item) => {
        const remaining = remainingPercent(item);
        const percent = quotaEvidence(item, now).expired ? i18n.t('noReset') :
          remaining === undefined ? undefined : i18n.percent(remaining / 100);
        return { value: item.id, label: windowName(account, item, i18n.locale) + (percent ? i18n.locale === 'zh-CN' ? '（' + percent + '）' : ' (' + percent + ')' : '') };
      })} />
      <Tabs.Content value={selected.id} key={selected.id} className="tm-sheet-body tm-enter">
        {spending && <CreditQuota provider={account.provider} window={selected} balance={spending} now={now} />}
        {other.map((balance, index) =>
          <QuotaBalance key={index} provider={account.provider} balance={balance} />)}
        {compared.deltaPercent !== null ? <div className="tm-detail-metrics">
          <div className="tm-panel">
            <span className="tm-muted">{i18n.t('currentWindow')}</span>
            <strong className="tm-mono tm-cost">{i18n.t('estimate', { amount: i18n.money(compared.currentFullMicros!, true) })}</strong>
          </div>
          <div className="tm-panel">
            <span className="tm-muted">{i18n.t('historicalAverage', { count: compared.referenceRounds })}</span>
            <strong className="tm-mono">{i18n.t('estimate', { amount: i18n.money(compared.referenceFullMicros!, true) })}</strong>
          </div>
          <div className="tm-panel">
            <span className="tm-muted">{i18n.t('deviation')}</span>
            <strong className={compared.status === 'shrink' ? 'tm-mono tm-warn' : 'tm-mono tm-ok'}>
              {i18n.signedPercent(compared.deltaPercent / 100)}
            </strong>
          </div>
        </div> : forecast.estimated && !spending && <div className="tm-detail-metrics">
          {metrics.map((metric, index) => <div className="tm-panel" key={metric.label}>
            <span className="tm-muted">{metric.label}</span>
            <strong className={index === 0 ? 'tm-mono tm-token' : 'tm-mono'}>
              {metric.tokens === undefined ? i18n.t('dash') : index === 2 ? i18n.tokens(metric.tokens) :
                i18n.t('estimate', { amount: i18n.tokens(metric.tokens) })}
            </strong>
            {metric.cost !== undefined && <span className="tm-mono tm-cost">
              {i18n.t('equivalentCost', { value: i18n.money(metric.cost, index === 1) })}
            </span>}
          </div>)}
        </div>}
        <EstimateWarnings forecast={forecast} />
        {selected.incomplete && <span className="tm-badge" data-tone="warn">{i18n.t('partial')}</span>}
        {!spending && <PlanBreakdown forecast={forecast} view="detail" />}
        {reading && <section className="tm-detail-section">
          <h3>{i18n.t('pastReading')}</h3>
          <div className="tm-reading-row tm-inline tm-mono">
            <time className="tm-muted" dateTime={reading.at}>{quotaDate(reading.at, i18n.locale, true)}</time>
            {reading.remainingPercent !== undefined &&
              <strong>{i18n.t('remainingThen', { value: i18n.percent(reading.remainingPercent / 100) })}</strong>}
          </div>
        </section>}
        {showHistory && <>
          {selected.basis && !selected.conflict && <QuotaTrendChart basis={selected.basis} previous={selected.estimateContext?.previous} expired={expired} />}
          {(!expired ? (!reading || !!models?.length || recordedUsage?.partial) : (!!models?.length || recordedUsage?.partial)) && <WindowModels usage={recordedUsage} />}
          {(!expired ? (!reading || samples.length > 0) : samples.length > 0) && <RecentSamples samples={samples} devices={account.devices} />}
        </>}
      </Tabs.Content>
    </Tabs.Root>
  </Sheet>;
}

function WindowModels({ usage }: { usage: WindowView['recordedUsage'] }) {
  const { t } = useI18n();
  return <section className="tm-detail-section">
    <h3 className="tm-inline flex-wrap">{t('modelUsage')}
      {usage?.partial && <span className="tm-badge" data-tone="warn">{t('partial')}</span>}
    </h3>
    {usage?.models?.length ? <ModelUsageTable models={usage.models} /> : <p className="tm-muted">{t('detailsUnavailable')}</p>}
  </section>;
}

function ModelUsageTable({ models }: { models: WindowModelUsage[] }) {
  const { t, tokens, money, percent } = useI18n();
  return <div className="tm-table-frame tm-quota-model-table"><table>
    <colgroup><col /><col className="w-[72px]" /><col className="w-[68px]" /><col className="w-[62px]" /></colgroup>
    <thead><tr><th scope="col">{t('model')}</th><th scope="col">{t('tokens')}</th>
      <th scope="col">{t('apiEquivalent')}</th><th scope="col">{t('cacheHit')}</th></tr></thead>
    <tbody>{models.map(({ model, tokens: count, costMicros, unknownCost = 0, cacheHitRate }) => <tr key={model}>
      <td className="tm-mono truncate" title={model}>{model}</td>
      <td className="tm-token">{!count && costMicros > 0 ? t('dash') : tokens(count)}</td>
      <td className="tm-cost" title={unknownCost > 0 ? t('unknownPrice', { count: unknownCost }) : undefined}>
        {costMicros === 0 && unknownCost > 0 ? t('dash') : t('estimate', { amount: money(costMicros) })}{unknownCost > 0 ? ' †' : ''}
      </td>
      <td className="tm-ok">{cacheHitRate === undefined ? t('dash') : percent(cacheHitRate)}</td>
    </tr>)}</tbody>
  </table></div>;
}

function RecentSamples({ samples, devices }: { samples: MeterSample[]; devices: WindowAccount['devices'] }) {
  const { t } = useI18n();
  const device = devices.length > 1 ? t('mergedDevices') : devices[0]?.name ?? t('dash');
  const deviceNames = devices.map(({ name }) => name).join(' · ');
  return <section className="tm-detail-section">
    <h3>{t(samples.length ? 'recentWindowSamples' : 'samples')}
      <small>{samples.length ? t('readings', { count: samples.length }) : t('noSegments')}</small>
    </h3>
    {samples.length ? <ol className="tm-quota-samples" role="list">
      {samples.slice(-8).reverse().map((sample) => <QuotaSample key={JSON.stringify([sample.from, sample.to, sample.fromAt, sample.toAt])}
        sample={sample} device={device} deviceNames={deviceNames} />)}
    </ol> : null}
  </section>;
}

function QuotaSample({ sample, device, deviceNames }: { sample: MeterSample; device: string; deviceNames: string }) {
  const { t, time, percent, tokens, money } = useI18n();
  const id = useId();
  const [expanded, setExpanded] = useState(false);
  const models = sample.models ?? [];
  const lead = models[0];
  return <li className="tm-quota-sample">
    <div className="tm-quota-sample-heading">
      <strong id={id + '-range'}><span className="sr-only">{t('usedQuota')} </span>
        {percent(sample.from / 100)}–{percent(sample.to / 100)}</strong>
      <div className="tm-quota-sample-meta tm-muted">
        <span><span className="sr-only">{t('sampleDevice')} </span><span title={deviceNames || undefined}>{device}</span></span>
        <span><span className="sr-only">{t('sampleTime')} </span>
          <time dateTime={sample.toAt}>{sample.toAt ? time(parseUtcTimestamp(sample.toAt)) : t('dash')}</time>
        </span>
      </div>
    </div>
    <dl className="tm-quota-sample-metrics">
      <div><dt className="tm-muted">{t('apiEquivalent')}</dt><dd className="tm-cost">{sample.costExcluded ? t('dash') : money(sample.costMicros)}</dd></div>
      <div><dt className="tm-muted">{t('apiCacheHit')}</dt><dd className="tm-ok">{sample.cacheHitRate === undefined ? t('dash') : percent(sample.cacheHitRate)}</dd></div>
    </dl>
    {lead ? <>
      <Button type="button" variant="ghost" size="sm" className="tm-quota-sample-toggle"
        aria-describedby={id + '-range'} aria-expanded={expanded} aria-controls={id} onClick={() => setExpanded(!expanded)}>
        <span className="tm-muted">{t('sampleModelUsage')}</span>
        <span className="tm-mono truncate" title={lead.model}>{lead.model}</span>
        <strong className="tm-token">{!lead.tokens && lead.costMicros > 0 ? t('dash') : tokens(lead.tokens)}</strong>
        {models.length > 1 && <span className="tm-badge">+{models.length - 1}</span>}
        <ChevronDown className="ml-auto" aria-hidden="true" />
      </Button>
      <div id={id} hidden={!expanded}>{expanded ? <ModelUsageTable models={models} /> : null}</div>
    </> : <div className="tm-quota-sample-empty tm-muted"><span>{t('sampleModelUsage')}</span><span>{t('dash')}</span></div>}
  </li>;
}
