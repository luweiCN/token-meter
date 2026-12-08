import { ArrowLeftRight, Laptop, Link2, ShieldCheck, Smartphone } from 'lucide-react';
import { useCallback, useEffect, useState } from 'react';
import type { TrustedDevice } from '../../shared/pairing.js';
import type { DeviceReport } from '../api.js';
import { AddDevice, pairRoleKeys } from '../components/AddDevice.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { useI18n } from '../i18n/index.js';
import { useAutoRefresh } from '../hooks/useAutoRefresh.js';
import { localDay } from './overviewScopes.js';

const operatingSystems = new Map([['darwin', 'macOS'], ['linux', 'Linux'], ['windows', 'Windows'], ['ios', 'iOS'], ['ipados', 'iPadOS']]);
const periods = [{ value: 'today', key: 'todayShort' }, { value: 'month', key: 'deviceThisMonth' }, { value: 'all', key: 'deviceAllTime' }] as const;
type Period = typeof periods[number]['value'];
type DeviceCard = Pick<DeviceReport['devices'][number], 'id' | 'name' | 'local'> &
  Partial<Omit<DeviceReport['devices'][number], 'id' | 'name' | 'local'>>;
const STALE_SNAPSHOT_SECONDS = 10 * 60;

function DeviceTime({ seconds }: { seconds?: number }) {
  const { t, time, relative } = useI18n();
  if (!seconds || !Number.isFinite(seconds)) return <span className="tm-muted">{t('deviceNoReading')}</span>;
  const date = new Date(seconds * 1000);
  return <time dateTime={date.toISOString()} title={time(date)}>{relative(date.getTime() - Date.now())}</time>;
}

export function Devices({ invitation = null, onInvitationHandled }: { invitation?: string | null; onInvitationHandled?: () => void } = {}) {
  const { t, n, tokens, percent, money } = useI18n();
  const [period, setPeriod] = useState<Period>('today');
  const [report, setReport] = useState<DeviceReport>();
  const [peers, setPeers] = useState<TrustedDevice[]>();
  const [error, setError] = useState(false);
  const [pairingError, setPairingError] = useState(false);
  const [manage, setManage] = useState<{ id?: string }>();
  const load = useCallback(async () => {
    const now = new Date();
    if (period === 'month') now.setDate(1);
    const [usage, pairings] = await Promise.allSettled([
      window.tokenMeter.devices.query('', period === 'all' ? '' : localDay(now)),
      window.tokenMeter.pairing.list(),
    ]);
    setError(usage.status === 'rejected');
    setPairingError(pairings.status === 'rejected');
    setReport(usage.status === 'fulfilled' ? usage.value : undefined);
    setPeers(pairings.status === 'fulfilled' ? pairings.value : undefined);
  }, [period]);
  const refresh = useAutoRefresh(load, { intervalMs: 30_000 });
  useEffect(() => { void refresh(); }, [period, refresh]);
  const paired = new Map(peers?.map((peer) => [peer.id, peer]));
  const inventory = new Map<string, DeviceCard>(report?.devices.map((device) => [device.id, device]));
  for (const peer of peers ?? []) {
    if (!inventory.has(peer.id)) inventory.set(peer.id, { id: peer.id, name: peer.name, local: false });
  }
  const cards = [...inventory.values()].sort((a, b) => Number(b.local) - Number(a.local));
  const readOnly = cards.filter((device) => !device.local && paired.get(device.id)?.role === 'viewer'
    && !device.events && !device.tokens && !device.unknownTokens && !device.costMicros && !device.unknownCost);
  const readOnlyIds = new Set(readOnly.map(({ id }) => id));
  const usageDevices = cards.filter(({ id }) => !readOnlyIds.has(id));
  return <section className="tm-view">
    <header className="tm-topbar">
      <h1>{t('devices')}</h1>
      <div className="tm-spacer" />
      <Tabs.Root value={period} onValueChange={(value) => setPeriod(value as Period)}>
        <TabList label={t('dateRange')} options={periods.map(({ value, key }) => ({ value, label: t(key) }))} />
      </Tabs.Root>
      <AddDevice invitation={invitation} onInvitationHandled={onInvitationHandled} onPaired={refresh} manage={manage} />
    </header>
    <div className="tm-content tm-device-content">
      <div className="tm-device-kpis">
        <section className="tm-panel">
          <div className="tm-inline tm-muted"><Laptop size={15} />{t('pairedDevices')}</div>
          <strong className="tm-analysis-metric">{peers ? n(peers.length) : t('dash')}</strong>
          {peers && <small className="tm-muted">{peers.length ? t('deviceTypeCounts', {
            usage: n(peers.length - readOnly.length), readOnly: n(readOnly.length),
          }) : t('noPairing')}</small>}
        </section>
        <section className="tm-panel">
          <div className="tm-inline tm-muted"><ArrowLeftRight size={15} />{t('deviceCombined')}</div>
          <AnimatedMetric className="tm-analysis-metric tm-accent" value={report && (report.tokens || !report.unknownTokens ? report.tokens : undefined)}
            format={(number) => tokens(number, period === 'today')} />
          <small>{report && (report.costMicros || !report.unknownCost ? money(report.costMicros) : t('dash'))}</small>
          {!!report?.unknownCost && <small className="tm-warn">{t('unknownPrice', { count: report.unknownCost })}</small>}
          {!!report?.unknownTokens && <small className="tm-warn">{t('unknownTokens', { count: report.unknownTokens })}</small>}
        </section>
        <section className="tm-panel">
          <div className="tm-inline tm-muted"><ShieldCheck size={15} />{t('encryptedSync')}</div>
          <strong className={peers?.length ? 'tm-ok' : ''}>{peers ? (peers.length ? t('pairedCount', { count: peers.length }) : t('noPairing')) : t('deviceUnknown')}</strong>
        </section>
      </div>
      {error && <p role="status" className="tm-warn">{t('loadFailed')}</p>}
      {!report && !error && <p role="status">{t('loading')}</p>}
      <Tabs.Root defaultValue="usage" className="grid gap-3 min-w-0">
        <div className="tm-section-head">
          <TabList label={t('deviceTopology')} options={[
            { value: 'usage', label: t('usageDevices', { count: n(usageDevices.length) }) },
            { value: 'read-only', label: t('readOnlyDevices', { count: n(readOnly.length) }) }
          ]} />
          <Button variant="outline" size="sm" onClick={() => setManage({})}><Link2 aria-hidden="true" />{t('managePairing')}</Button>
        </div>
        <Tabs.Content value="usage">
          <ol className="tm-device-list">
            {usageDevices.map((device) => {
              const peer = paired.get(device.id);
              const stale = !device.local && !!device.observed && Date.now() / 1000 - device.observed > STALE_SNAPSHOT_SECONDS;
              const share = report?.tokens && device.tokens != null ? Math.min(1, device.tokens / report.tokens) : undefined;
              return <li className="tm-panel tm-device-card" key={device.id}>
                <div className="tm-device-title">
                  <span className="tm-device-icon"><Laptop size={18} /></span>
                  <div className="min-w-0">
                    <div className="tm-inline flex-wrap"><h3 className="truncate" title={device.name}>{device.name}</h3>
                      {device.local && <span className="tm-badge">{t('localDevice')}</span>}
                      <span className="tm-badge" data-tone={stale || !device.observed ? 'warn' : 'ok'}>
                        <span className="tm-status-dot" data-state={stale || !device.observed ? 'blocked' : 'working'} />
                        {t(stale ? 'deviceStale' : device.observed ? 'deviceFresh' : 'deviceUnknown')}
                      </span>
                    </div>
                    <small className="tm-muted">{[device.os && (operatingSystems.get(device.os) ?? device.os),
                      t(device.local ? 'localCollection' : peer ? pairRoleKeys[peer.role] : 'formerlyPairedData')].filter(Boolean).join(' · ')}</small>
                  </div>
                  {peer && <Button className="ml-auto" variant="outline" size="sm" onClick={() => setManage({ id: device.id })}>{t('managePairing')}</Button>}
                </div>
                <div className="tm-device-times">
                  <span className="tm-inline"><small className="tm-muted">{t('lastContact')}</small>{device.local ? t('localCollection') : peer ?
                    <DeviceTime seconds={peer.lastSync} /> : t(peers ? 'notDirectlyPaired' : 'deviceUnknown')}</span>
                  <span className="tm-inline"><small className="tm-muted">{t('deviceSnapshot')}</small><DeviceTime seconds={device.observed} /></span>
                </div>
                <div className="tm-device-contribution">
                  <span className="tm-muted">{t('contribution')}</span>
                  <span className="tm-share"><span style={{ transform: 'scaleX(' + (share ?? 0) + ')' }} /></span>
                  <strong title={device.unknownTokens ? t('unknownTokens', { count: device.unknownTokens }) : undefined}>
                    {device.tokens == null || (!device.tokens && device.unknownTokens) ? t('dash') : tokens(device.tokens, period === 'today')}{device.unknownTokens ? ' †' : ''}
                  </strong>
                  <small className="tm-muted">{share === undefined || (device.unknownTokens && !device.tokens) ? t('dash') : percent(share)}</small>
                </div>
                <div className="tm-inline tm-muted"><small>{t('spend')}</small>
                  <span title={device.unknownCost ? t('unknownPrice', { count: device.unknownCost }) : undefined}>
                    {device.costMicros == null || (!device.costMicros && device.unknownCost) ? t('dash') : money(device.costMicros)}
                    {!!device.unknownCost && ' †'}
                  </span>
                </div>
                {!!device.partialSources && <p className="tm-device-warning">{t('staleSources', { count: device.partialSources })}</p>}
              </li>;
            })}
          </ol>
          {report && !usageDevices.length && <p className="tm-state">{t('noDeviceUsage')}</p>}
        </Tabs.Content>
        <Tabs.Content value="read-only">
          <ol className="tm-device-list">
            {readOnly.map((device) => <li className="tm-panel tm-device-card" key={device.id}>
              <div className="tm-device-title">
                <span className="tm-device-icon"><Smartphone size={18} aria-hidden="true" /></span>
                <div className="min-w-0">
                  <div className="tm-inline flex-wrap">
                    <h3 className="truncate" title={device.name}>{device.name}</h3>
                    <span className="tm-badge">{t('readOnlyDevice')}</span>
                  </div>
                  {device.os && <small className="tm-muted">{operatingSystems.get(device.os) ?? device.os}</small>}
                </div>
                <Button className="ml-auto" variant="outline" size="sm" onClick={() => setManage({ id: device.id })}>{t('managePairing')}</Button>
              </div>
              <div className="tm-inline"><small className="tm-muted">{t('lastContact')}</small>
                <DeviceTime seconds={paired.get(device.id)?.lastSync} />
              </div>
            </li>)}
          </ol>
          {!readOnly.length && <p className="tm-state" role="status">
            {t(pairingError ? 'pairingUnavailable' : peers ? 'noReadOnlyDevices' : 'loading')}
          </p>}
        </Tabs.Content>
      </Tabs.Root>
    </div>
  </section>;
}
