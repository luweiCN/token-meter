import { Bell, Database, Monitor, PanelTop, Plug, Terminal } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';

import type { IndexStatusResult, ScanProgress, WindowAccount, WindowPreferencePatch, WindowReport } from '../api.js';
import { isAppLanguage, APP_LANGUAGES } from '../../shared/appLanguage.js';
import { Choice } from '../components/ui/choice.js';
import { useI18n } from '../i18n/index.js';
import { AgentSettings, ScanSources, unassignedScanRoots } from '../components/AgentSettings.js';
import { DetailDialog } from '../components/DetailDialog.js';
import { MenubarAppearance, currentStyleName } from '../components/MenubarAppearance.js';
import { QuotaProviderManager } from '../components/QuotaProviders.js';
import { formatCount, formatDuration } from '../format.js';
import { QUOTA_PROVIDERS } from '../providers.js';
import { settingsStore, useSettings } from '../stores/settingsStore.js';
import { useSettingsSave } from '../stores/useSettingsSave.js';
import { applyThemePref, storedThemePref, type ThemePref } from '../theme.js';
import './settings.css';

export type SettingsSection = 'providers' | 'agents' | 'database' | 'menubar' | 'window' | 'notifications';

const SCAN_INTERVALS = [
  { seconds: 30, label: '30 秒' },
  { seconds: 60, label: '60 秒' },
  { seconds: 120, label: '2 分钟' },
  { seconds: 300, label: '5 分钟' }
];

const THEMES: Array<{ value: ThemePref; label: string }> = [
  { value: 'system', label: '跟随系统' },
  { value: 'light', label: '浅色' },
  { value: 'dark', label: '深色' }
];

const CURRENCIES = [
  { value: 'usd', label: '美元' },
  { value: 'cny', label: '人民币' }
] as const;

interface SettingsNavItem {
  id: SettingsSection;
  label: string;
  summary: string;
  icon: ReactNode;
}

export function Settings({
  initialSection = 'providers',
  initialProviderId,
  sectionRequestKey = 0
}: {
  initialSection?: SettingsSection;
  initialProviderId?: string;
  sectionRequestKey?: number;
} = {}) {
  const settings = useSettings();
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
  const themeName = THEMES.find((item) => item.value === theme)?.label ?? '跟随系统';
  const currencyName = CURRENCIES.find((item) => item.value === settings.displayCurrency)?.label ?? '美元';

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

  const loadQuotaReport = useCallback(async (opts?: { clearError?: boolean; reportError?: boolean }) => {
    const api = window.tokenMeter?.windows?.report;
    if (!api) return;
    const requestId = ++quotaRequestRef.current;
    try {
      const next = await api({});
      if (requestId !== quotaRequestRef.current) return;
      setQuotaReport(next);
      if (opts?.clearError) setQuotaError(null);
    } catch (failure: unknown) {
      if (requestId !== quotaRequestRef.current) return;
      if (opts?.reportError) {
        setQuotaError({ message: failure instanceof Error ? failure.message : '读取失败' });
      }
    }
  }, []);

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

  const interval = SCAN_INTERVALS.find((item) => item.seconds === settings.autoRefreshSeconds)?.label ??
    formatDuration(settings.autoRefreshSeconds * 1000);

  const enabledProvidersCount = useMemo(() => (
    QUOTA_PROVIDERS.filter((provider) => {
      const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
      return override?.enabled ?? provider.id !== 'antigravity';
    }).length
  ), [settings.providerOverrides]);

  const quotaAccounts: WindowAccount[] = useMemo(() => {
    const source = Array.isArray(quotaReport?.groups) ? quotaReport.groups : quotaReport?.accounts ?? [];
    return [...source];
  }, [quotaReport]);

  const navGroups: Array<{ id: string; title: string; items: SettingsNavItem[] }> = [
    {
      id: 'settings-data-title',
      title: '接入与数据',
      items: [
        {
          id: 'providers',
          label: '额度供应商',
          summary: `${enabledProvidersCount}/${QUOTA_PROVIDERS.length}`,
          icon: <Plug size={16} aria-hidden="true" />
        },
        {
          id: 'agents',
          label: 'Coding Agent',
          summary: `${settings.enabledAgentKinds.length} 项`,
          icon: <Terminal size={16} aria-hidden="true" />
        },
        {
          id: 'database',
          label: '会话数据库',
          summary: rebuilding ? '重建中' : interval,
          icon: <Database size={16} aria-hidden="true" />
        }
      ]
    },
    {
      id: 'settings-display-title',
      title: '显示与提醒',
      items: [
        {
          id: 'menubar',
          label: '菜单栏外观',
          summary: currentStyleName(settings),
          icon: <PanelTop size={16} aria-hidden="true" />
        },
        {
          id: 'window',
          label: '主窗口',
          summary: `${themeName} · ${currencyName}`,
          icon: <Monitor size={16} aria-hidden="true" />
        },
        {
          id: 'notifications',
          label: '额度通知',
          summary: settings.quotaUsedThresholdPercent > 0 ? `${settings.quotaUsedThresholdPercent}%` : '已关闭',
          icon: <Bell size={16} aria-hidden="true" />
        }
      ]
    }
  ];

  return (
    <section className="view settings-view">
      <header className="vhead"><h1>设置</h1></header>
      {loadError ? <p className="status-error settings-load-error" role="status">设置加载失败：{loadError}</p> : null}

      <div className="settings-shell">
        <nav className="settings-nav" aria-label="设置分类">
          {navGroups.map((group) => (
            <div className="settings-nav-group" key={group.id}>
              <h2 id={group.id}>{group.title}</h2>
              <ul className="settings-nav-list" aria-labelledby={group.id}>
                {group.items.map((item) => {
                  const active = section === item.id;
                  return (
                    <li key={item.id}>
                      <button
                        type="button"
                        className={active ? 'settings-nav-btn active' : 'settings-nav-btn'}
                        aria-label={item.label}
                        aria-current={active ? 'page' : undefined}
                        onClick={() => setSection(item.id)}
                      >
                        <span className="settings-icon">{item.icon}</span>
                        <span className="settings-nav-label">{item.label}</span>
                        <span className="settings-nav-meta">{item.summary}</span>
                      </button>
                    </li>
                  );
                })}
              </ul>
            </div>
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
              onSaveAccount={saveQuotaPreferences}
              onOpenMenubar={() => setSection('menubar')}
            />
          ) : null}

          {section === 'agents' ? (
            <AgentSettings
              status={indexStatus}
              indexError={indexError}
              progress={progress}
              refresh={refreshIndex}
            />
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
  return (
    <div className="settings-stack">
      <section className="qp-card" aria-label="主窗口外观">
        <div className="qp-card-head">
          <h3>主窗口</h3>
        </div>
        <div className="detail-row">
          <div>
            <span>配色</span>
            <p className="detail-note">切换主窗口浅色或深色主题，或跟随 macOS 外观。</p>
          </div>
          <div className="seg" role="group" aria-label="主窗口配色">
            {THEMES.map(({ value, label }) => (
              <button
                key={value}
                type="button"
                className={theme === value ? 'on' : ''}
                aria-pressed={theme === value}
                onClick={() => onTheme(value)}
              >
                {label}
              </button>
            ))}
          </div>
        </div>
        <div className="detail-row">
          <span>{t('language')}</span>
          <Choice label={t('language')} value={settings.appLanguage ?? 'system'} disabled={saving}
            options={APP_LANGUAGES.map((value) => ({ value, label: t(value === 'zh-CN' ? 'chinese' : value === 'en' ? 'english' : 'system') }))}
            onChange={(value) => { if (isAppLanguage(value)) void save({ appLanguage: value }); }} />
        </div>
        <div className="detail-row">
          <div>
            <span>显示币种</span>
            <p className="detail-note">人民币金额按每日汇率换算。</p>
          </div>
          <div className="seg" role="group" aria-label="显示币种">
            {CURRENCIES.map(({ value, label }) => (
              <button
                key={value}
                type="button"
                className={settings.displayCurrency === value ? 'on' : ''}
                aria-pressed={settings.displayCurrency === value}
                disabled={saving}
                onClick={() => void save({ displayCurrency: value })}
              >
                {label}
              </button>
            ))}
          </div>
        </div>
        {saveError ? <p className="status-error" role="status">设置保存失败：{saveError}</p> : null}
      </section>
    </div>
  );
}

function NotificationSettings() {
  const settings = useSettings();
  const { save, saving, saveError } = useSettingsSave();
  const [auth, setAuth] = useState('unknown');
  const [draft, setDraft] = useState<number | null>(null);
  const on = settings.quotaUsedThresholdPercent > 0;
  const threshold = draft ?? (on ? settings.quotaUsedThresholdPercent : 85);

  useEffect(() => { void window.tokenMeter.notifications.state().then(setAuth).catch(() => {}); }, []);

  async function toggle() {
    const turningOn = !on;
    if (await save((current) => ({ quotaUsedThresholdPercent: current.quotaUsedThresholdPercent > 0 ? 0 : threshold }))) {
      setDraft(null);
      if (turningOn) void window.tokenMeter.notifications.requestAuthorization().then(setAuth).catch(() => {});
    }
  }

  function commitThreshold() {
    if (draft !== null && draft !== settings.quotaUsedThresholdPercent) {
      void save({ quotaUsedThresholdPercent: draft }).then((ok) => { if (ok) setDraft(null); });
    }
  }

  return (
    <div className="settings-stack">
      <section className="qp-card" aria-label="额度通知">
        <div className="qp-card-head">
          <h3>额度通知</h3>
        </div>
        <div className="detail-row">
          <div>
            <span>额度用量提醒</span>
            <p className="detail-note">当任一额度窗口已用比例达到设定阈值时发送系统通知。</p>
          </div>
          <button
            type="button"
            className={on ? 'sw on' : 'sw'}
            aria-label="额度告警开关"
            aria-pressed={on}
            disabled={saving}
            onClick={() => void toggle()}
          />
        </div>
        {on ? (
          <div className="detail-row">
            <span>用量阈值</span>
            <div className="threshold">
              <input
                type="range"
                min="50"
                max="100"
                step="5"
                aria-label="告警阈值"
                disabled={saving}
                value={threshold}
                onChange={(event) => setDraft(Number(event.target.value))}
                onPointerUp={commitThreshold}
                onKeyUp={commitThreshold}
                onBlur={commitThreshold}
              />
              <span className="num">{threshold}%</span>
            </div>
          </div>
        ) : null}
        {on && auth === 'denied' ? <p className="detail-note" role="note">请在系统设置的「通知」中允许 TokenMeter 发送通知。</p> : null}
        {saveError ? <p className="status-error" role="status">设置保存失败：{saveError}</p> : null}
      </section>
    </div>
  );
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
  const { save, saving, saveError } = useSettingsSave();
  const [confirm, setConfirm] = useState(false);
  const rebuildButton = useRef<HTMLButtonElement>(null);
  const eventCount = status?.roots.reduce((sum, root) => sum + root.eventsCount, 0);
  const other = unassignedScanRoots(status?.roots ?? []);
  const percent = progress && progress.bytesTotal > 0 ? Math.min(100, Math.round(progress.bytesDone / progress.bytesTotal * 100)) : null;

  return (
    <div className="settings-stack">
      <section className="qp-card" aria-label="数据库与扫描">
        <div className="qp-card-head">
          <h3>会话数据库</h3>
        </div>
        <div className="detail-row">
          <div>
            <span>会话扫描间隔</span>
            <p className="detail-note">定期增量扫描已启用的本地 Agent 会话日志。</p>
          </div>
          <div className="seg" role="group" aria-label="扫描间隔">
            {SCAN_INTERVALS.map(({ seconds, label }) => (
              <button
                key={seconds}
                type="button"
                className={settings.autoRefreshSeconds === seconds ? 'on' : ''}
                aria-pressed={settings.autoRefreshSeconds === seconds}
                disabled={saving}
                onClick={() => void save({ autoRefreshSeconds: seconds })}
              >
                {label}
              </button>
            ))}
          </div>
        </div>
        <div className="detail-row">
          <div>
            <span>本机数据库</span>
            <p className="detail-note source-path">~/.token-meter/tokenmeter.sqlite</p>
          </div>
          {eventCount !== undefined ? <span className="entry-meta num">{formatCount(eventCount)} 条事件</span> : null}
        </div>
        {indexError ? <p className="status-error" role="status">索引状态读取失败：{indexError}</p> : null}
        {saveError ? <p className="status-error" role="status">设置保存失败：{saveError}</p> : null}
      </section>

      {other.length > 0 ? (
        <section className="qp-card" aria-label="其他扫描目录">
          <div className="qp-card-head">
            <h3>其他扫描目录</h3>
          </div>
          <ScanSources roots={other} failures={status?.failedFiles ?? []} progress={progress} refresh={refresh} />
        </section>
      ) : null}

      <section className="qp-card" aria-label="维护">
        <div className="qp-card-head">
          <h3>维护</h3>
        </div>
        <div className="detail-row">
          <div>
            <span>重建会话索引</span>
            <p className="detail-note">清空现有索引并重新扫描已启用目录，不影响设置和原始日志。</p>
          </div>
          <button
            type="button"
            className="btn danger"
            ref={rebuildButton}
            disabled={rebuilding}
            onClick={() => setConfirm(true)}
          >
            {rebuilding ? '正在重建…' : '重建数据库…'}
          </button>
        </div>
        {rebuilding ? (
          <div className="database-progress" role="status">
            <p className="detail-note">{progress?.currentRoot || '正在准备扫描'}{percent !== null ? ` · ${percent}%` : ''}</p>
            <progress aria-label="重建进度" max={100} value={percent ?? undefined} />
          </div>
        ) : null}
        {error ? <p className="status-error" role="status">数据库重建失败：{error}</p> : null}
      </section>

      <Dialog.Root open={confirm} onOpenChange={setConfirm}>
        {confirm ? (
          <DetailDialog title="重建会话数据库" preventOutsideClose returnFocus={rebuildButton}>
            <p className="detail-note">清空现有索引并扫描已启用的目录。所有设置和 Agent 原始日志会保留，重建期间统计可能不完整。</p>
            <div className="database-actions">
              <button type="button" className="btn" onClick={() => setConfirm(false)}>取消</button>
              <button
                type="button"
                className="btn danger"
                onClick={() => {
                  setConfirm(false);
                  void onRebuild();
                }}
              >
                确认重建
              </button>
            </div>
          </DetailDialog>
        ) : null}
      </Dialog.Root>
    </div>
  );
}
