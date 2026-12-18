import { ChevronDown } from 'lucide-react';
import { useId, useState } from 'react';
import type { MenubarWindowOrder, MeterSample, QuotaWindowBasis, TokenPlanEstimate, WindowAccount, WindowModelUsage, WindowView } from '../api.js';
import { QuotaTrendChart } from '../charts/QuotaTrendChart.js';
import { Button } from '../components/ui/button.js';
import { Choice } from '../components/ui/choice.js';
import { Sheet } from '../components/ui/sheet.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { parseUtcTimestamp } from '../format.js';
import { useI18n } from '../i18n/index.js';
import type { MessageKey } from '../i18n/messages.js';
import { CreditQuota, EstimateWarnings, PlanBreakdown, QuotaBalance, useQuotaNow } from './ProviderQuotaCard.js';
import { historicalReferenceSegments, isCompleteQuotaSegment, QUOTA_SEGMENT_PERCENT, sampleRange } from './quotaComparison.js';
import { creditSpending, isShort, orderedQuotaWindows, quotaBalances, remainingPercent, windowName } from './quotaData.js';
import { estimateDates, quotaDate, quotaEvidence, quotaIssueMessages, quotaSampleBasis, windowForecast } from './quotaForecast.js';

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
  const { expired, conflict, historical, first, recordedUsage, samples, segmentComparison, separateSources } = forecast;
  const showHistory = !expired || showExpiredHistory;
  const reading = showHistory ? forecast.reading : undefined;
  const basis = quotaSampleBasis(historical ? undefined : forecast.valuation);
  const costBasis = basis.cost && isCompleteQuotaSegment(basis.cost) ? basis.cost : undefined;
  const remaining = remainingPercent(selected);
  const hasHistoricalSamples = Boolean(selected.basis?.previous?.samples?.length) ||
    selected.basis?.earlier?.some(cycle => cycle.samples?.length);
  const dates = estimateDates(forecast, i18n.locale, isShort(selected));
  const description = expired ? i18n.t('noReset')
    : conflict ? i18n.t('conflict') :
    historical ? dates ? i18n.t('estimateBasis', { date: dates }) : i18n.t('historicalEstimate') :
    segmentComparison ? i18n.t('segmentComparison') :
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
        {segmentComparison ? <div className="tm-detail-metrics tm-segment-comparison">
          <div className="tm-panel">
            <span className="tm-muted">{i18n.t('currentSegmentFull')}</span>
            <strong className="tm-mono tm-cost">{i18n.t('estimate', { amount: i18n.money(segmentComparison.currentFullCostMicros, true) })}</strong>
          </div>
          <div className="tm-panel">
            <span className="tm-muted">{i18n.t('previousSegmentFull')}</span>
            <strong className="tm-mono">{i18n.t('estimate', { amount: i18n.money(segmentComparison.previousFullCostMicros, true) })}</strong>
          </div>
          <div className="tm-panel">
            <span className="tm-muted">{i18n.t('segmentChangeLabel')}</span>
            <strong className={segmentComparison.deltaPercent < 0 ? 'tm-mono tm-warn' : segmentComparison.deltaPercent > 0 ? 'tm-mono tm-ok' : 'tm-mono'}>
              {i18n.segmentChange(segmentComparison.deltaPercent)}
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
        {forecast.showPartialBadge && <span className="tm-badge" data-tone="warn">{i18n.t('partial')}</span>}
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
          {selected.basis && <QuotaTrendChart basis={selected.basis} previous={selected.estimateContext?.previous}
            expired={expired} conflict={conflict} costBasis={costBasis} />}
          {(!expired ? (!reading || !!models?.length || recordedUsage?.partial) : (!!models?.length || recordedUsage?.partial)) && <WindowModels usage={recordedUsage} />}
          {(hasHistoricalSamples || samples.length > 0 || (!expired && !reading)) && <WindowSamples current={samples}
            devices={account.devices} ongoing={!expired && !conflict && (remaining ?? 0) > 0} basis={basis} history={selected.basis} />}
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
    <colgroup><col /><col className="w-[64px]" /><col className="w-[96px]" /><col className="w-[58px]" /></colgroup>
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

function WindowSamples({ current, devices, ongoing, basis, history }: {
  current: MeterSample[]; devices: WindowAccount['devices']; ongoing: boolean; basis: ReturnType<typeof quotaSampleBasis>;
  history?: QuotaWindowBasis;
}) {
  const { t, percent, locale } = useI18n();
  const [selection, setSelection] = useState('current');
  const previous = history?.previous;
  const historical = [{ through: previous?.readings?.at(-1)?.at, samples: previous?.samples }, ...(history?.earlier ?? [])]
    .flatMap(({ through, samples }, index) => samples?.length ? [{
      value: JSON.stringify([index, through]),
      label: through && Number.isFinite(parseUtcTimestamp(through)) ? quotaDate(through, locale, true) : t('quotaPastSampleRound', { count: index + 1 }),
      samples,
    }] : []);
  const selected = historical.find(cycle => cycle.value === selection);
  const samples = selected?.samples ?? current;
  const references = selected ? historicalReferenceSegments(samples) : [];
  const device = devices.length > 1 ? t('mergedDevices') : devices[0]?.name ?? t('dash');
  const deviceNames = devices.map(({ name }) => name).join(' · ');
  const basisLabels = basis.cost && basis.cost === basis.tokens
    ? [t('quotaBasisRange', { range: sampleRange(basis.cost, percent) })]
    : [basis.cost && t('quotaCostBasisRange', { range: sampleRange(basis.cost, percent) }),
      basis.tokens && t('quotaTokenBasisRange', { range: sampleRange(basis.tokens, percent) })].filter(Boolean);
  return <section className="tm-detail-section">
    <h3>{t(selected ? 'quotaPastSamples' : 'samples')}
      <small>{samples.length ? t('readings', { count: samples.length }) : t('noSegments')}</small>
    </h3>
    {historical.length > 0 && <Choice label={t('quotaSampleWindow')} value={selected?.value ?? 'current'}
      options={[{ value: 'current', label: t('samples') }, ...historical]} onChange={setSelection} />}
    {!selected && basisLabels.length > 0 && <p className="tm-muted">{basisLabels.join(' · ')}</p>}
    {samples.length ? <ol className="tm-quota-samples" role="list">
      {samples.slice().reverse().map((sample, index) => <QuotaSample key={JSON.stringify([selected?.value, sample.from, sample.to, sample.fromAt, sample.toAt])}
        sample={sample} device={selected ? undefined : device} deviceNames={selected ? undefined : deviceNames}
        ongoing={!selected && ongoing && index === 0} reference={references.some(item => item === sample)} />)}
    </ol> : null}
  </section>;
}

const sampleNoteMessages = new Set<MessageKey>(['quotaBucketBoundary', 'quotaMultiStep', 'quotaDayBoundary']);

function QuotaSample({ sample, device, deviceNames, ongoing, reference }: {
  sample: MeterSample; device?: string; deviceNames?: string; ongoing: boolean; reference: boolean;
}) {
  const { t, locale, percent, tokens, money } = useI18n();
  const id = useId();
  const [expanded, setExpanded] = useState(false);
  const models = sample.models ?? [];
  const lead = models[0];
  const range = sampleRange(sample, percent);
  const partialSegment = sample.to - sample.from < QUOTA_SEGMENT_PERCENT && !isCompleteQuotaSegment(sample);
  const issues = quotaIssueMessages(sample.issues ?? []);
  const unpriced = models.some(model => model.unknownCost) || issues.includes('apiUnknown');
  if (unpriced && !issues.includes('apiUnknown')) issues.push('apiUnknown');
  if (!issues.length && (sample.costExcluded || sample.tokenExcluded || sample.costMicros === undefined || sample.tokens === undefined)) {
    issues.push('quotaNeedsReview');
  }
  const warnings = issues.filter(issue => !sampleNoteMessages.has(issue));
  const notes = issues.filter(issue => sampleNoteMessages.has(issue) &&
    (issue !== 'quotaDayBoundary' || sample.costExcluded || sample.tokenExcluded));
  const recordedCost = sample.costExcluded || unpriced || issues.includes('quotaNeedsReview') || issues.includes('quotaBucketBoundary');
  return <li className="tm-quota-sample">
    <div className="tm-quota-sample-heading">
      <strong id={id + '-range'}><span className="sr-only">{t('usedQuota')} </span>
        {partialSegment ? t(ongoing ? 'quotaSampleInProgress' : 'quotaSamplePartial', { range }) : range}</strong>
      <div className="tm-quota-sample-meta tm-muted">
        {device && <span><span className="sr-only">{t('sampleDevice')} </span><span title={deviceNames || undefined}>{device}</span></span>}
        <span><span className="sr-only">{t('sampleTime')} </span>
          <time dateTime={sample.toAt}>{sample.toAt && Number.isFinite(parseUtcTimestamp(sample.toAt)) ? quotaDate(sample.toAt, locale, true) : t('dash')}</time>
        </span>
      </div>
    </div>
    {warnings.length > 0 && <p className="tm-warn text-xs">{warnings.map(issue => t(issue)).join(' · ')}</p>}
    {notes.length > 0 && <p className="tm-muted text-xs">
      {notes.map(issue => t(reference && issue === 'quotaMultiStep' ? 'quotaReferencePoint' : issue)).join(' · ')}
    </p>}
    <dl className="tm-quota-sample-metrics">
      <div><dt className="tm-muted">{t(recordedCost ? 'quotaRecordedCost' : 'apiEquivalent')}</dt><dd className="tm-cost">{money(sample.costMicros)}</dd></div>
      <div><dt className="tm-muted">{t(sample.tokenExcluded ? 'quotaRecordedTokens' : 'tokens')}</dt>
        <dd className="tm-token">{sample.tokens === undefined ? t('dash') : tokens(sample.tokens)}</dd></div>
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
