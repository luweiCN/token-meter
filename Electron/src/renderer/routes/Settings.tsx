import { Bell, Database, Gauge, Monitor, PanelTop, Terminal } from 'lucide-react';
import { Dialog, Slider } from 'radix-ui';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';

import type { IndexStatusResult, ScanProgress, WindowAccount, WindowPreferencePatch, WindowReport } from '../api.js';
import { isAppLanguage, APP_LANGUAGES } from '../../shared/appLanguage.js';
import { Button } from '../components/ui/button.js';
import { Switch } from '../components/ui/switch.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import type { MessageKey } from '../i18n/messages.js';
import { useI18n } from '../i18n/index.js';
import { AgentSettings, ScanSources, unassignedScanRoots } from '../components/AgentSettings.js';
import { DetailDialog } from '../components/DetailDialog.js';
import { parseUtcTimestamp } from '../format.js';
import { MenubarAppearance } from '../components/MenubarAppearance.js';
import { QuotaProviderManager } from '../components/QuotaProviders.js';
import { settingsStore, useSettings } from '../stores/settingsStore.js';
import { useSettingsSave } from '../stores/useSettingsSave.js';
import { applyThemePref, storedThemePref, type ThemePref } from '../theme.js';
import '../components/settings-panels.css';

export type SettingsSection = 'providers' | 'agents' | 'database' | 'menubar' | 'window' | 'notifications';

const SCAN_INTERVALS = [30, 60, 120, 300];
const THEMES: { value: ThemePref; key: MessageKey }[] = [
  { value: 'dark', key: 'themeDark' }, { value: 'light', key: 'themeLight' }, { value: 'system', key: 'system' },
];
const SECTIONS = [
  { id: 'window', key: 'windowLanguage', Icon: Monitor },
  { id: 'agents', key: 'codingAgent', Icon: Terminal },
  { id: 'providers', key: 'quotaProviders', Icon: Gauge },
  { id: 'menubar', key: 'menuAppearance', Icon: PanelTop },
  { id: 'database', key: 'sessionDatabase', Icon: Database },
  { id: 'notifications', key: 'quotaNotifications', Icon: Bell },
] as const;

export function Settings({
  initialSection = 'window',
  initialProviderId,
  onQuotaReport,
  sectionRequestKey = 0
}: {
  initialSection?: SettingsSection;
  initialProviderId?: string;
  onQuotaReport?: (report: WindowReport) => void;
  sectionRequestKey?: number;
} = {}) {
  const { t, time } = useI18n();
  const [section, setSection] = useState<SettingsSection>(initialSection);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [indexStatus, setIndexStatus] = useState<IndexStatusResult | null>(null);
  const [indexError, setIndexError] = useState<string | null>(null);
  const [progress, setProgress] = useState<ScanProgress | null>(null);
  const [rebuilding, setRebuilding] = useState(false);
  const [rebuildError, setRebuildError] = useState<string | null>(null);
  const [quotaReport, setQuotaReport] = useState<WindowReport | null>(null);
  const [quotaRefreshing, setQuotaRefreshing] = useState(false);
  const [quotaError, setQuotaError] = useState<{ providerId?: string; message: string } | null>(null);
  const quotaRequestRef = useRef(0);
  const [theme, setTheme] = useState(storedThemePref);
  useEffect(() => {
    if (sectionRequestKey > 0) {
      setSection(initialSection);
    }
  }, [initialSection, sectionRequestKey]);

  useEffect(() => {
    let cancelled = false;
    const load = async () => {
      try {
        await settingsStore.load();
        if (!cancelled) setLoadError(null);
      } catch (error) {
        if (!cancelled) setLoadError(error instanceof Error ? error.message : '未知错误');
      }
    };
    void load();
    window.addEventListener('focus', load);
    return () => {
      cancelled = true;
      window.removeEventListener('focus', load);
    };
  }, []);

  const loadQuotaReport = useCallback(async (opts?: { clearError?: boolean; reportError?: boolean; publish?: boolean }) => {
    const api = window.tokenMeter?.windows?.report;
    if (!api) return;
    const requestId = ++quotaRequestRef.current;
    try {
      const next = await api({});
      if (requestId !== quotaRequestRef.current) return;
      setQuotaReport(next);
      if (opts?.publish) onQuotaReport?.(next);
      if (opts?.clearError) setQuotaError(null);
    } catch (failure: unknown) {
      if (requestId !== quotaRequestRef.current) return;
      if (opts?.reportError) {
        setQuotaError({ message: failure instanceof Error ? failure.message : '读取失败' });
      }
    }
  }, [onQuotaReport]);

  const refreshQuota = useCallback(async (providerId?: string) => {
    const windowsApi = window.tokenMeter?.windows;
    if (!windowsApi) return;
    setQuotaRefreshing(true);
    setQuotaError(null);
    let refreshFailure: string | null = null;
    try {
      if (typeof windowsApi.refresh === 'function') {
        try {
          await windowsApi.refresh(providerId);
        } catch (failure: unknown) {
          refreshFailure = failure instanceof Error ? failure.message : '额度刷新失败';
        }
      }
      if (typeof windowsApi.report === 'function') {
        await loadQuotaReport({ clearError: !refreshFailure, reportError: !refreshFailure });
      }
      if (refreshFailure) {
        setQuotaError({ providerId, message: refreshFailure });
      }
    } finally {
      setQuotaRefreshing(false);
    }
  }, [loadQuotaReport]);

  useEffect(() => {
    void loadQuotaReport();
  }, [loadQuotaReport]);

  const saveQuotaPreferences = useCallback(async (patch: WindowPreferencePatch) => {
    await window.tokenMeter.windows.savePreferences(patch);
    await loadQuotaReport();
  }, [loadQuotaReport]);

  const refreshIndex = useCallback(async () => {
    try {
      setIndexStatus(await window.tokenMeter.index.status());
      setIndexError(null);
    } catch (error) {
      setIndexError(error instanceof Error ? error.message : '未知错误');
      throw error;
    }
  }, []);

  useEffect(() => {
    const refresh = () => { void refreshIndex().catch(() => {}); };
    refresh();
    return window.tokenMeter.overview.onInvalidate(refresh);
  }, [refreshIndex]);

  useEffect(() => window.tokenMeter.index.onScanProgress(setProgress), []);

  async function rebuild() {
    setRebuilding(true);
    setRebuildError(null);
    setProgress(null);
    try {
      await window.tokenMeter.index.startFullReindex();
      await refreshIndex().catch(() => {});
    } catch (error) {
      setRebuildError(error instanceof Error ? error.message : '未知错误');
    } finally {
      setProgress(null);
      setRebuilding(false);
    }
  }

  const quotaAccounts: WindowAccount[] = useMemo(() => {
    const source = Array.isArray(quotaReport?.groups) ? quotaReport.groups : quotaReport?.accounts ?? [];
    return [...source];
  }, [quotaReport]);

  return (
    <section className="tm-view">
      <header className="tm-topbar"><h1>{t('settings')}</h1></header>
      {loadError && <p className="tm-state tm-warn" role="status">{t('loadFailed')}</p>}
      <div className="tm-content settings-shell">
        <nav className="settings-nav" aria-label={t('settingsSections')}>
          {SECTIONS.map(({ id, key, Icon }) => (
            <Button type="button" key={id} variant="ghost"
              className="settings-nav-btn" data-section={id} aria-current={section === id ? 'page' : undefined}
              onClick={() => setSection(id)}>
              <Icon size={16} aria-hidden="true" />{t(key)}
            </Button>
          ))}
        </nav>

        <div className="settings-content">
          {section === 'providers' ? (
            <QuotaProviderManager
              accounts={quotaAccounts}
              initialProviderId={initialProviderId}
              refreshing={quotaRefreshing}
              refreshError={quotaError}
              onRefresh={refreshQuota}
              onReadingsChanged={() => loadQuotaReport({ clearError: true, reportError: true, publish: true })}
              onSaveAccount={saveQuotaPreferences}
              onOpenMenubar={() => setSection('menubar')}
            />
          ) : null}

          {section === 'agents' ? (
            <div className="settings-stack">
              <section className="tm-panel">
                <div className="tm-inline justify-between">
                  <h3>{t('localMonitoring')}</h3><span className="tm-badge" data-tone={indexStatus?.roots.some((root) => root.enabled) ? 'ok' : 'muted'}>
                    {t(!indexStatus ? 'monitoringPending' : indexStatus.roots.some((root) => root.enabled) ? 'monitoringActive' : 'monitoringOff')}
                  </span>
                </div>
                <div className="tm-muted mt-2">{t('hooksStatus')}</div>
                {([{ agent: 'claudeCode', label: 'Claude Code' }, { agent: 'codex', label: 'Codex CLI' }] as const).map(({ agent, label }) => {
                  const timestamp = indexStatus?.liveReports?.find((report) => report.agent === agent)?.lastSeenAt;
                  const date = timestamp && parseUtcTimestamp(timestamp);
                  return <div className="tm-inline justify-between" key={agent}>
                    <span>{label}</span>
                    <span className="tm-muted">{date ? t('hooksLastReport', { time: time(date) })
                      : t(indexStatus?.liveReports ? 'hooksWaiting' : 'hooksUnavailable')}</span>
                  </div>;
                })}
              </section>
              <AgentSettings
              status={indexStatus}
              indexError={indexError}
              progress={progress}
              refresh={refreshIndex}
              />
            </div>
          ) : null}

          {section === 'database' ? (
            <DatabaseSettings
              status={indexStatus}
              indexError={indexError}
              refresh={refreshIndex}
              progress={progress}
              rebuilding={rebuilding}
              error={rebuildError}
              onRebuild={rebuild}
            />
          ) : null}

          {section === 'menubar' ? (
            <div className="settings-panel settings-menubar-panel">
              <MenubarAppearance />
            </div>
          ) : null}

          {section === 'window' ? (
            <WindowSettings
              theme={theme}
              onTheme={(value) => { setTheme(value); applyThemePref(value); }}
            />
          ) : null}

          {section === 'notifications' ? <NotificationSettings /> : null}
        </div>
      </div>
    </section>
  );
}

function WindowSettings({ theme, onTheme }: { theme: ThemePref; onTheme: (theme: ThemePref) => void }) {
  const settings = useSettings();
  const { t } = useI18n();
  const { save, saving, saveError } = useSettingsSave();
  return <div className="settings-stack">
    <section className="tm-panel tm-window-settings" aria-label={t('windowLanguage')}>
      <h2>{t('windowLanguage')}</h2>
      <h3>{t('theme')}</h3>
      <div className="tm-theme-options" role="group" aria-label={t('theme')}>
        {THEMES.map(({ value, key }) => <Button key={value} className="tm-theme-card" variant="outline"
          aria-pressed={theme === value} onClick={() => onTheme(value)}>
          <span className="tm-theme-preview" data-preview={value} aria-hidden="true">
            <i /><b><i /><i /><i /></b>
          </span>
          <span>{t(key)}</span>
        </Button>)}
      </div>
      <div className="detail-row"><span>{t('language')}</span>
        <Tabs.Root value={settings.appLanguage ?? 'system'} onValueChange={(value) => {
          if (!saving && isAppLanguage(value)) void save({ appLanguage: value });
        }}>
          <TabList label={t('language')} options={APP_LANGUAGES.map((value) => ({
            value, label: t(value === 'zh-CN' ? 'chineseEndonym' : value === 'en' ? 'englishEndonym' : 'system'),
          }))} />
        </Tabs.Root>
      </div>
      <div className="detail-row"><div><span>{t('displayCurrency')}</span>
        <p className="detail-note">{t('currencyExchange')}</p></div>
        <Tabs.Root value={settings.displayCurrency} onValueChange={(value) => {
          if (!saving && (value === 'usd' || value === 'cny')) void save({ displayCurrency: value });
        }}>
          <TabList label={t('displayCurrency')} options={[{ value: 'usd', label: 'USD $' }, { value: 'cny', label: 'CNY ¥' }]} />
        </Tabs.Root>
      </div>
      {saveError && <p className="tm-warn" role="status">{t('saveFailed')}</p>}
    </section>
  </div>;
}

function NotificationSettings() {
  const settings = useSettings();
  const { t, percent } = useI18n();
  const { save, saving, saveError } = useSettingsSave();
  const [auth, setAuth] = useState('unknown');
  const [draft, setDraft] = useState<number | null>(null);
  const on = settings.quotaUsedThresholdPercent > 0;
  const threshold = draft ?? (on ? settings.quotaUsedThresholdPercent : 85);
  useEffect(() => { void window.tokenMeter.notifications.state().then(setAuth).catch(() => {}); }, []);

  async function toggle(next: boolean) {
    if (await save({ quotaUsedThresholdPercent: next ? threshold : 0 })) {
      setDraft(null);
      if (next) requestPermission();
    }
  }

  function requestPermission() {
    void window.tokenMeter.notifications.requestAuthorization().then(setAuth).catch(() => {});
  }

  return <section className="tm-panel" aria-label={t('quotaNotifications')}>
    <h2>{t('quotaNotifications')}</h2>
    <div className="detail-row">
      <div><span>{t('quotaNotificationsSwitch')}</span><p className="detail-note">{t('quotaNotificationsHelp')}</p></div>
      <Switch checked={on} disabled={saving} aria-label={t('quotaNotificationsSwitch')} onCheckedChange={(next) => void toggle(next)} />
    </div>
    {on && <div className="detail-row">
      <span>{t('usageThreshold')}</span>
      <div className="tm-inline">
        <Slider.Root className="tm-slider" min={50} max={100} step={5} disabled={saving}
          value={[threshold]} onValueChange={([value]) => setDraft(value)} onValueCommit={([value]) => {
            void save({ quotaUsedThresholdPercent: value }).then((ok) => { if (ok) setDraft(null); });
          }}><Slider.Track className="tm-slider-track"><Slider.Range /></Slider.Track>
          <Slider.Thumb aria-label={t('usageThreshold')} className="tm-slider-thumb" />
        </Slider.Root>
        <span>{percent(threshold / 100)}</span>
      </div>
    </div>}
    <div className="detail-row"><span>{t('notificationPermission')}</span>
      <span className="tm-badge" data-tone={auth === 'authorized' ? 'ok' : 'muted'}>
        {t(auth === 'authorized' ? 'permissionGranted' : auth === 'denied' ? 'permissionDenied' : 'permissionPending')}
      </span>
      {auth !== 'authorized' && auth !== 'denied' && <Button variant="outline" size="sm" onClick={requestPermission}>{t('enableNotifications')}</Button>}
    </div>
    {auth === 'denied' && <p className="detail-note" role="note">{t('notificationSettingsHelp')}</p>}
    {saveError && <p className="tm-warn" role="status">{t('saveFailed')}</p>}
  </section>;
}

function DatabaseSettings({ status, indexError, refresh, progress, rebuilding, error, onRebuild }: {
  status: IndexStatusResult | null;
  indexError: string | null;
  refresh: () => Promise<void>;
  progress: ScanProgress | null;
  rebuilding: boolean;
  error: string | null;
  onRebuild: () => Promise<void>;
}) {
  const settings = useSettings();
  const { t, locale, duration, percent: formatPercent } = useI18n();
  const { save, saving, saveError } = useSettingsSave();
  const [confirm, setConfirm] = useState(false);
  const rebuildButton = useRef<HTMLButtonElement>(null);
  const eventCount = status?.roots.reduce((sum, root) => sum + root.eventsCount, 0);
  const other = unassignedScanRoots(status?.roots ?? []);
  const percent = progress && progress.bytesTotal > 0 ? Math.min(100, Math.round(progress.bytesDone / progress.bytesTotal * 100)) : null;

  return (
    <div className="settings-stack">
      <section className="qp-card" aria-label={t('sessionDatabase')}>
        <div className="qp-card-head">
          <h3>{t('sessionDatabase')}</h3>
        </div>
        <div className="detail-row">
          <div>
            <span>{t('scanFrequency')}</span>

          </div>
          <Tabs.Root value={String(settings.autoRefreshSeconds)} onValueChange={(seconds) => {
            if (!saving) void save({ autoRefreshSeconds: Number(seconds) });
          }}>
            <TabList label={t('scanFrequency')} options={SCAN_INTERVALS.map((seconds) => ({
              value: String(seconds), label: seconds < 60
                ? new Intl.NumberFormat(locale, { style: 'unit', unit: 'second' }).format(seconds)
                : duration(seconds * 1000),
            }))} />
          </Tabs.Root>
        </div>
        <div className="detail-row">
          <div>
            <span>{t('databaseLocal')}</span>
            <p className="detail-note source-path">~/.token-meter/tokenmeter.sqlite</p>
          </div>
          {eventCount !== undefined ? <span className="entry-meta num">{t('indexedEvents', { count: eventCount })}</span> : null}
        </div>
        {indexError ? <p className="status-error" role="status">{t('loadFailed')}</p> : null}
        {saveError ? <p className="status-error" role="status">{t('saveFailed')}</p> : null}
      </section>

      {other.length > 0 ? (
        <section className="qp-card" aria-label={t('otherFolders')}>
          <div className="qp-card-head">
            <h3>{t('otherFolders')}</h3>
          </div>
          <ScanSources roots={other} failures={status?.failedFiles ?? []} progress={progress} refresh={refresh} />
        </section>
      ) : null}

      <section className="qp-card" aria-label={t('maintenance')}>
        <div className="qp-card-head">
          <h3>{t('maintenance')}</h3>
        </div>
        <div className="detail-row">
          <div>
            <span>{t('rebuildIndex')}</span>
            <p className="detail-note">{t('rebuildNotice')}</p>
          </div>
          <Button
            variant="destructive"
            ref={rebuildButton}
            disabled={rebuilding}
            onClick={() => setConfirm(true)}
          >
            {rebuilding ? t('rebuilding') : t('rebuildButton')}
          </Button>
        </div>
        {rebuilding ? (
          <div className="database-progress" role="status">
            <p className="detail-note">{progress?.currentRoot || t('loading')}{percent !== null ? ` · ${formatPercent(percent / 100)}` : ''}</p>
            <progress aria-label={t('rebuildProgress')} max={100} value={percent ?? undefined} />
          </div>
        ) : null}
        {error ? <p className="status-error" role="status">{t('loadFailed')}</p> : null}
      </section>

      <Dialog.Root open={confirm} onOpenChange={setConfirm}>
        {confirm ? (
          <DetailDialog title={t('rebuildIndex')} preventOutsideClose returnFocus={rebuildButton}>
            <p className="detail-note">{t('rebuildConfirmNotice')}</p>
            <div className="database-actions">
              <Button type="button" variant="outline" onClick={() => setConfirm(false)}>{t('cancel')}</Button>
              <Button
                variant="destructive"
                onClick={() => {
                  setConfirm(false);
                  void onRebuild();
                }}
              >
                {t('rebuildConfirm')}
              </Button>
            </div>
          </DetailDialog>
        ) : null}
      </Dialog.Root>
    </div>
  );
}
