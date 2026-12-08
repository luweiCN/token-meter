import { useEffect, useState } from 'react';
import type { MenubarWindowOrder, TokenPlanEstimate, WindowAccount, WindowDeviceModel, WindowView } from '../api.js';
import { QuotaTrendChart } from '../charts/QuotaTrendChart.js';
import { Sheet } from '../components/ui/sheet.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { parseUtcTimestamp } from '../format.js';
import { useI18n } from '../i18n/index.js';
import { CreditQuota, PlanBreakdown, QuotaBalance } from './ProviderQuotaCard.js';
import { compareQuotaRounds } from './quotaComparison.js';
import { creditSpending, displayedBalances, orderedQuotaWindows, remainingPercent, windowName } from './quotaData.js';
import { windowForecast } from './quotaForecast.js';
import { quotaPoolId } from './tokenEstimate.js';

function useWindowModels(account: WindowAccount, selected: WindowView, accountCount: number) {
  const reset = selected.resetAt ? parseUtcTimestamp(selected.resetAt) : NaN;
  const readAt = selected.readingAt ? parseUtcTimestamp(selected.readingAt) : NaN;
  const durationLabel = `${selected.id} ${selected.label}`;
  const hours = /(?:^|[^\d])(\d+)\s*(?:h(?:ours?)?\b|小时)/i.exec(durationLabel);
  const days = /(?:^|[^\d])(\d+)\s*(?:d(?:ays?)?\b|天|日)/i.exec(durationLabel);
  const duration = hours ? Number(hours[1]) * 3_600_000 : days ? Number(days[1]) * 86_400_000
    : /weekly\b|每周/.test(durationLabel) ? 604_800_000 : NaN;
  const start = reset - duration;
  const to = Math.min(readAt, reset);
  const devices = account.devices.map(({ id }) => id).filter(Boolean).sort().join(',');
  const pool = quotaPoolId(account.provider, selected.id);
  const modelIds = pool ? (selected.plannerModels ?? []).map(({ id }) => id).sort().join(',') : '';
  const [rows, setRows] = useState<WindowDeviceModel[] | null>(null);
  const provider = account.provider;
  const canQuery = accountCount === 1 && Number.isFinite(start) && start < to && (!pool || Boolean(modelIds));

  useEffect(() => {
    if (!canQuery) return;
    let stale = false;
    const deviceIds = devices.split(',');
    const allowedModels = modelIds.split(',');
    window.tokenMeter.windows.report({ fromEpochMs: start, toEpochMs: to, provider }).then((report) => {
      if (stale) return;
      setRows(report.models.filter((row) => !row.daily && (!devices || deviceIds.includes(row.deviceId)) &&
        (!pool || allowedModels.includes(row.model))));
    }).catch(() => { if (!stale) setRows([]); });
    return () => { stale = true; };
  }, [canQuery, devices, modelIds, pool, provider, start, to]);
  return canQuery ? rows : [];
}

export function QuotaWindowSheet({ account, title, selected, estimate, accountCount, windowOrder, open, onSelect, onClose }: {
  account: WindowAccount; title: string; selected: WindowView; estimate?: TokenPlanEstimate; accountCount: number;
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
        <WindowModels account={account} accountCount={accountCount} selected={selected} />
        <section className="tm-detail-section">
          <h3>{i18n.t('samples')} <small>{i18n.t('readings', { count: samples.length })}</small></h3>
          {samples.length ? <div className="tm-table-frame"><table>
            <thead><tr><th>{i18n.t('usedQuota')}</th><th>{i18n.t('sampleDevice')}</th><th>{i18n.t('sampleTime')}</th><th>{i18n.t('apiEquivalent')}</th></tr></thead>
            <tbody>{samples.slice(-8).reverse().map((sample, index) => (
              <tr key={index}>
                <td>{i18n.percent(sample.from / 100)}–{i18n.percent(sample.to / 100)}</td>
                <td title={account.devices.map(({ name }) => name).join(' · ')}>
                  {account.devices.length === 1 ? account.devices[0].name : account.devices.length > 1 ? i18n.t('mergedDevices') : i18n.t('dash')}
                </td>
                <td>{sample.toAt ? i18n.time(parseUtcTimestamp(sample.toAt)) : i18n.t('dash')}</td>
                <td className="tm-cost">{sample.costExcluded ? i18n.t('dash') : i18n.money(sample.costMicros)}</td>
              </tr>
            ))}</tbody>
          </table></div> : <p className="tm-muted">{i18n.t('pending')}</p>}
        </section>
      </Tabs.Content>
    </Tabs.Root>
  </Sheet>;
}

function WindowModels({ account, accountCount, selected }: {
  account: WindowAccount; accountCount: number; selected: WindowView;
}) {
  const i18n = useI18n();
  const rows = useWindowModels(account, selected, accountCount);
  const models = new Map<string, { tokens: number; cost: number; cacheHit?: number; costUnknown?: number }>();
  for (const row of rows ?? []) {
    const item = models.get(row.model);
    models.set(row.model, {
      tokens: (item?.tokens ?? 0) + row.tokens,
      cost: (item?.cost ?? 0) + row.costMicros,
      cacheHit: item ? undefined : row.cacheHit,
      costUnknown: item ? undefined : row.costUnknownEvents,
    });
  }
  return <section className="tm-detail-section">
    <h3>{i18n.t('modelUsage')}</h3>
    {models.size ? <div className="tm-table-frame"><table>
      <thead><tr><th>{i18n.t('model')}</th><th>{i18n.t('tokens')}</th><th>{i18n.t('apiEquivalent')}</th><th>{i18n.t('cacheHit')}</th></tr></thead>
      <tbody>{[...models].sort((a, b) => b[1].tokens - a[1].tokens).map(([name, row]) => (
        <tr key={name}>
          <td className="tm-mono truncate" title={name}>{name}</td>
          <td className="tm-token">{i18n.tokens(row.tokens)}</td>
          <td className="tm-cost" title={row.costUnknown ? i18n.t('unknownPrice', { count: row.costUnknown }) : undefined}>
            {row.cost > 0 || row.costUnknown === 0 ? i18n.money(row.cost) : i18n.t('dash')}{row.costUnknown ? ' †' : ''}
          </td>
          <td className="tm-ok">{row.cacheHit === undefined ? i18n.t('dash') : i18n.percent(row.cacheHit)}</td>
        </tr>
      ))}</tbody>
    </table></div> : <p className="tm-muted">{i18n.t(rows ? 'detailsUnavailable' : 'loading')}</p>}
  </section>;
}
