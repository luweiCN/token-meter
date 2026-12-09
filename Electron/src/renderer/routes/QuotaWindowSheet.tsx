import { ChevronDown } from 'lucide-react';
import { useId, useState } from 'react';
import type { MenubarWindowOrder, MeterSample, TokenPlanEstimate, WindowAccount, WindowModelUsage, WindowView } from '../api.js';
import { QuotaTrendChart } from '../charts/QuotaTrendChart.js';
import { Button } from '../components/ui/button.js';
import { Sheet } from '../components/ui/sheet.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { parseUtcTimestamp } from '../format.js';
import { useI18n } from '../i18n/index.js';
import { CreditQuota, PlanBreakdown, QuotaBalance } from './ProviderQuotaCard.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { creditSpending, displayedBalances, orderedQuotaWindows, remainingPercent, windowName } from './quotaData.js';
import { windowForecast } from './quotaForecast.js';

export function QuotaWindowSheet({ account, title, selected, estimate, windowOrder, open, onSelect, onClose }: {
  account: WindowAccount; title: string; selected: WindowView; estimate?: TokenPlanEstimate;
  windowOrder: MenubarWindowOrder; open: boolean; onSelect: (id: string) => void; onClose: () => void;
}) {
  const i18n = useI18n();
  const compared = compareQuotaRounds(selected.basis);
  const forecast = windowForecast(selected, estimate);
  const headline = [
    [i18n.t('currentWindow'), i18n.money(compared.currentFullMicros ?? forecast.full), 'cost'],
    [i18n.t('historicalAverage', { count: compared.referenceRounds || 4 }), i18n.money(compared.referenceFullMicros ?? undefined), ''],
    [i18n.t('deviation'), compared.deltaPercent === null ? i18n.t('pending') : i18n.signedPercent(compared.deltaPercent / 100),
      compared.status === 'shrink' ? 'warn' : compared.status === 'pending' ? '' : 'ok'],
  ];
  const samples = selected.basis?.current.samples ?? selected.valuation?.samples ?? [];
  const now = Date.now();
  const spending = creditSpending(account, selected, now);

  return <Sheet open={open} title={title + ' · ' + i18n.t('windowDetail')} onClose={onClose}>
    <Tabs.Root value={selected.id} onValueChange={onSelect}>
      <TabList label={i18n.t('windowDetail')} options={orderedQuotaWindows(account, windowOrder).map((item) => {
        const remaining = remainingPercent(item);
        return { value: item.id, label: windowName(account, item) +
          (remaining === undefined ? '' : ' (' + i18n.percent(remaining / 100) + ')') };
      })} />
      <Tabs.Content value={selected.id} key={selected.id} className="tm-sheet-body tm-enter">
        {spending && <CreditQuota provider={account.provider} window={selected} balance={spending} now={now} />}
        {displayedBalances(account).filter((balance) => balance !== spending).map((balance, index) =>
          <QuotaBalance key={index} provider={account.provider} balance={balance} />)}
        <div className="tm-detail-metrics">
          {headline.map(([label, value, tone]) => <div className="tm-panel" key={label}>
            <span className="tm-muted">{label}</span>
            <strong className={'tm-mono tm-' + tone}>{value}</strong>
          </div>)}
        </div>
        <PlanBreakdown forecast={forecast} view="detail" />
        {selected.basis && <QuotaTrendChart basis={selected.basis} />}
        <WindowModels selected={selected} />
        <RecentSamples samples={samples} devices={account.devices} />
      </Tabs.Content>
    </Tabs.Root>
  </Sheet>;
}

function WindowModels({ selected }: { selected: WindowView }) {
  const { t } = useI18n();
  const usage = selected.recordedUsage;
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
    <colgroup><col /><col className="w-[15%]" /><col className="w-[23%]" /><col className="w-[18%]" /></colgroup>
    <thead><tr><th scope="col">{t('model')}</th><th scope="col">{t('tokens')}</th>
      <th scope="col">{t('apiEquivalent')}</th><th scope="col">{t('cacheHit')}</th></tr></thead>
    <tbody>{models.map(({ model, tokens: count, costMicros, unknownCost = 0, cacheHitRate }) => <tr key={model}>
      <td className="tm-mono truncate" title={model}>{model}</td>
      <td className="tm-token">{tokens(count)}</td>
      <td className="tm-cost" title={unknownCost > 0 ? t('unknownPrice', { count: unknownCost }) : undefined}>
        {costMicros === 0 && unknownCost > 0 ? t('dash') : money(costMicros)}{unknownCost > 0 ? ' †' : ''}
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
    <h3>{t('samples')} <small>{t('readings', { count: samples.length })}</small></h3>
    {samples.length ? <ol className="tm-quota-samples" role="list">
      {samples.slice(-8).reverse().map((sample) => <QuotaSample key={JSON.stringify([sample.from, sample.to, sample.fromAt, sample.toAt])}
        sample={sample} device={device} deviceNames={deviceNames} />)}
    </ol> : <p className="tm-muted">{t('pending')}</p>}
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
        <strong className="tm-token">{tokens(lead.tokens)}</strong>
        {models.length > 1 && <span className="tm-badge">+{models.length - 1}</span>}
        <ChevronDown className="ml-auto" aria-hidden="true" />
      </Button>
      <div id={id} hidden={!expanded}>{expanded ? <ModelUsageTable models={models} /> : null}</div>
    </> : <div className="tm-quota-sample-empty tm-muted"><span>{t('sampleModelUsage')}</span><span>{t('dash')}</span></div>}
  </li>;
}
