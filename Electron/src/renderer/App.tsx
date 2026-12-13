import { lazy, Suspense, useCallback, useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';

import type { IndexStatusResult, WindowReport } from './api.js';
import { Layout, type RouteName } from './components/Layout.js';
import { parseUtcTimestamp } from './format.js';
import type { AnalyticsView } from './routes/Analytics.js';
import { Devices } from './routes/Devices.js';
import { Overview } from './routes/Overview.js';
import { Providers } from './routes/Providers.js';
import type { SettingsSection } from './routes/Settings.js';
import { useAutoRefresh } from './hooks/useAutoRefresh.js';
import { useI18n } from './i18n/index.js';
import { groupQuotas, nextQuotaResetAt, quotaAlert, scheduleQuotaReset } from './routes/quotaData.js';
import { useDeviceInventory } from './routes/overviewScopes.js';
import { settingsStore, useSettings } from './stores/settingsStore.js';
import './design-tokens.css';
import './components/desktop-surfaces.css';
import './tailwind.css';
import './desktop.css';

const Analytics = lazy(async () => ({ default: (await import('./routes/Analytics.js')).Analytics }));
const Settings = lazy(async () => ({ default: (await import('./routes/Settings.js')).Settings }));

export type IndexStatusState =
  | { kind: 'loading' }
  | { kind: 'loaded'; status: IndexStatusResult }
  | { kind: 'failed'; message: string };

function errorMessage(unknownError: unknown, fallback: string) {
  return unknownError instanceof Error ? unknownError.message : fallback;
}

function indexStatusErrorMessage(unknownError: unknown) {
  return errorMessage(unknownError, '索引状态加载失败');
}

export function AppShell() {
  const i18n = useI18n();
  const settings = useSettings();
  const [route, setRoute] = useState<RouteName>('dashboard');
  const [settingsNav, setSettingsNav] = useState<{ section: SettingsSection; providerId?: string; key: number }>({
    section: 'window',
    key: 0
  });
  const [quotaReport, setQuotaReport] = useState<WindowReport | null>(null);
  const [quotaFailed, setQuotaFailed] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [scanError, setScanError] = useState(false);
  const { inventory, pending: inventoryPending } = useDeviceInventory();
  const applyQuotaReport = useCallback((report: WindowReport) => {
    setQuotaReport(report);
    setQuotaFailed(false);
  }, []);
  const loadQuota = useCallback(async () => {
    try {
      applyQuotaReport(await window.tokenMeter.windows.report({}));
    } catch {
      setQuotaFailed(true);
    }
  }, [applyQuotaReport]);
  const reloadQuota = useAutoRefresh(loadQuota, { intervalMs: 60_000 });
  const [quotaTick, setQuotaTick] = useState(0);
  const quotaNow = Math.max(Date.now(), quotaTick);
  const nextResetAt = nextQuotaResetAt(quotaReport, quotaNow);
  useEffect(() => {
    if (nextResetAt === undefined) return;
    return scheduleQuotaReset(nextResetAt, (current) => {
      setQuotaTick(current);
      if (document.visibilityState !== 'hidden') void reloadQuota();
    });
  }, [nextResetAt, reloadQuota]);
  const providerNames = Object.fromEntries(settings.providerOverrides.flatMap((item) =>
    item.displayName ? [[item.providerId, item.displayName]] : []));
  const quotas = groupQuotas(quotaReport, providerNames, quotaNow);
  const hasQuotaAlert = quotas.some((quota) =>
    [...quota.primary, ...quota.other].some((account) => account.windows.some((window) => quotaAlert(window, quotaNow))));
  const [indexStatusState, setIndexStatusState] = useState<IndexStatusState>({ kind: 'loading' });
  const [isScanning, setIsScanning] = useState(false);
  const [pairInvitation, setPairInvitation] = useState<string | null>(null);
  const handledInvitation = useCallback(() => setPairInvitation(null), []);
  const openProviderSettings = useCallback((providerId?: string) => {
    setSettingsNav((prev) => ({ section: 'providers', providerId, key: prev.key + 1 }));
    setRoute('settings');
  }, []);
  useEffect(() => {
    let mounted = true;
    const pairing = window.tokenMeter.pairing;
    async function take() {
      const invitation = await pairing.takeInvitation().catch(() => null);
      if (mounted && invitation) {
        setPairInvitation(invitation);
        setRoute('devices');
      }
    }
    const unsubscribe = pairing.onInvitation(() => void take());
    void take();
    return () => { mounted = false; unsubscribe(); };
  }, []);

  useEffect(() => {
    let mounted = true;
    const settings = window.tokenMeter.settings;
    async function take() {
      const requested = await settings.takeOpenRequest().catch(() => false);
      if (mounted && requested) {
        setSettingsNav((prev) => ({ section: 'window', key: prev.key + 1 }));
        setRoute('settings');
      }
    }
    const unsubscribe = settings.onOpenRequested(() => void take());
    void take();
    return () => { mounted = false; unsubscribe(); };
  }, []);

  // 启动即加载设置：金额显示币种/汇率要在首屏前就位，不能等用户逛到设置页。
  useEffect(() => {
    const refresh = () => { void settingsStore.load().catch(() => {}); };
    const unsubscribe = window.tokenMeter.settings.onChanged?.(refresh);
    window.addEventListener('focus', refresh);
    refresh();
    return () => {
      unsubscribe?.();
      window.removeEventListener('focus', refresh);
    };
  }, []);

  // 概览页（Overview）自持数据与自动刷新；App 只维护索引状态摘要，
  // 供侧栏底部的「上次扫描」显示。扫描目录明细在对应 Agent 的设置中。
  const refreshIndexStatus = useCallback(async () => {
    try {
      setIndexStatusState({ kind: 'loaded', status: await window.tokenMeter.index.status() });
    } catch (unknownError: unknown) {
      const message = indexStatusErrorMessage(unknownError);
      setIndexStatusState({ kind: 'failed', message });
      throw new Error(message);
    }
  }, []);

  useEffect(() => {
    let cancelled = false;
    void window.tokenMeter.index
      .status()
      .then((status) => {
        if (!cancelled) setIndexStatusState({ kind: 'loaded', status });
      })
      .catch((unknownError: unknown) => {
        if (!cancelled) setIndexStatusState({ kind: 'failed', message: indexStatusErrorMessage(unknownError) });
      });

    return () => {
      cancelled = true;
    };
  }, []);

  // 完整 index:status 会聚合文件/事件数，不适合高频轮询；扫描灯只查最新
  // scan_run 的轻量布尔值。短扫描来不及显示也无需闪烁，持续扫描会在 1s 内点亮。
  useEffect(() => {
    let cancelled = false;
    // 固定住当前 preload bridge。测试卸载和窗口销毁都可能先移除全局属性，
    // 已进入任务队列的最后一次 timer callback 仍应安静收尾。
    const indexApi = window.tokenMeter.index;
    const refreshScanState = () => {
      void indexApi
        .isScanning()
        .then((active) => {
          if (!cancelled) setIsScanning(active);
        })
        .catch(() => {});
    };
    refreshScanState();
    const timer = window.setInterval(refreshScanState, 1_000);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, []);

  // 自动扫描完成时 Swift 会发 data.changed；沿用 Overview 的失效事件刷新侧栏时间。
  useEffect(
    () => window.tokenMeter.overview.onInvalidate(() => {
      void refreshIndexStatus().catch(() => {});
    }),
    [refreshIndexStatus]
  );

  useEffect(() => {
    const handleFocus = () => {
      void refreshIndexStatus().catch(() => {});
    };
    window.addEventListener('focus', handleFocus);
    return () => {
      window.removeEventListener('focus', handleFocus);
    };
  }, [refreshIndexStatus]);

  const lastScanEpochMs =
    indexStatusState.kind === 'loaded'
      ? indexStatusState.status.roots.reduce<number | null>((latest, root) => {
          if (root.lastScanFinishedAt === null) return latest;
          const ms = parseUtcTimestamp(root.lastScanFinishedAt);
          if (Number.isNaN(ms)) return latest;
          return latest === null || ms > latest ? ms : latest;
        }, null)
      : null;

  async function refresh() {
    setRefreshing(true);
    setScanError(false);
    try {
      await window.tokenMeter.index.scanNow?.();
      await Promise.all([refreshIndexStatus(), reloadQuota()]);
    } catch {
      setScanError(true);
    } finally {
      setRefreshing(false);
    }
  }

  function navigate(next: RouteName) {
    if (next === 'settings' && route !== 'settings') setSettingsNav({ section: 'window', key: 0 });
    setRoute(next);
  }

  const analytics = route === 'analysis' || route === 'models' || route === 'projects' || route === 'sessions';

  return (
    <Layout route={route} onRoute={navigate} lastScanEpochMs={lastScanEpochMs} isScanning={isScanning}
      refresh={() => void refresh()} refreshing={refreshing} deviceCount={inventory?.report.devices.length ?? 0}
      quotaAlert={hasQuotaAlert}>
      {scanError && <p className="tm-state tm-warn" role="status">{i18n.t('loadFailed')}</p>}
      {route === 'dashboard' && <Overview quotas={quotas} inventory={inventory} inventoryPending={inventoryPending}
        windowOrder={settings.menubarAppearance.windowOrder}
        onOpenQuota={() => navigate('providers')}
        onOpenSessions={() => navigate('sessions')} onOpenAnalytics={() => navigate('analysis')} />}
      {analytics && <Suspense fallback={<p className="tm-state" role="status">{i18n.t('loading')}</p>}>
        <Analytics route={route as AnalyticsView} onRoute={navigate} inventory={inventory} />
      </Suspense>}
      {route === 'devices' && <Devices invitation={pairInvitation} onInvitationHandled={handledInvitation} />}
      {route === 'providers' && <Providers quotas={quotas} now={quotaNow}
        windowOrder={settings.menubarAppearance.windowOrder}
        loading={!quotaReport && !quotaFailed} failed={quotaFailed}
        onReload={reloadQuota} onManageProviders={openProviderSettings} />}
      {route === 'settings' && <Suspense fallback={<p className="tm-state" role="status">{i18n.t('loading')}</p>}>
        <Settings initialSection={settingsNav.section} initialProviderId={settingsNav.providerId} sectionRequestKey={settingsNav.key}
          onQuotaReport={applyQuotaReport} />
      </Suspense>}
    </Layout>
  );
}

const root = document.getElementById('root');
if (root !== null && window.tokenMeter) {
  createRoot(root).render(<AppShell />);
}
