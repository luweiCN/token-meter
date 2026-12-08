import { useCallback, useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';

import type { IndexStatusResult, WindowReport } from './api.js';
import { Layout, type RouteName } from './components/Layout.js';
import { parseUtcTimestamp } from './format.js';
import { Devices } from './routes/Devices.js';
import { Models } from './routes/Models.js';
import { AnalyticsOverview } from './routes/AnalyticsOverview.js';
import { Overview } from './routes/Overview.js';
import { Projects } from './routes/Projects.js';
import { Providers } from './routes/Providers.js';
import { Sessions } from './routes/Sessions.js';
import { Settings, type SettingsSection } from './routes/Settings.js';
import { TabList, Tabs } from './components/ui/tabs.js';
import { useAutoRefresh } from './hooks/useAutoRefresh.js';
import { useI18n } from './i18n/index.js';
import { groupQuotas, quotaAlert } from './routes/quotaData.js';
import { useDeviceInventory } from './routes/overviewScopes.js';
import { settingsStore, useSettings } from './stores/settingsStore.js';
import './design-tokens.css';
import './styles.css';
// tailwind.css 在 styles.css 之后:utilities 未分层,与 styles.css 平级按
// specificity 竞争(shadcn 组件类稳赢元素级全局样式,详见 tailwind.css 头注)。
import './tailwind.css';
import './desktop.css';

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
    section: 'providers',
    key: 0
  });
  const [windowRequest, setWindowRequest] = useState<string>();
  const [quotaReport, setQuotaReport] = useState<WindowReport | null>(null);
  const [quotaFailed, setQuotaFailed] = useState(false);
  const [refreshing, setRefreshing] = useState(false);
  const [scanError, setScanError] = useState(false);
  const inventory = useDeviceInventory();
  const loadQuota = useCallback(async () => {
    try {
      setQuotaReport(await window.tokenMeter.windows.report({}));
      setQuotaFailed(false);
    } catch {
      setQuotaFailed(true);
    }
  }, []);
  const reloadQuota = useAutoRefresh(loadQuota, { intervalMs: 60_000 });
  const providerNames = Object.fromEntries(settings.providerOverrides.flatMap((item) =>
    item.displayName ? [[item.providerId, item.displayName]] : []));
  const quotas = groupQuotas(quotaReport, providerNames);
  const hasQuotaAlert = quotas.some((quota) =>
    [...quota.primary, ...quota.other].some((account) => account.windows.some(quotaAlert)));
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
      if (mounted && requested) setRoute('settings');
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
    setWindowRequest(undefined);
    setRoute(next);
  }

  const analytics = route === 'analysis' || route === 'models' || route === 'projects' || route === 'sessions';
  const analyticsTitle = i18n.t('analytics');

  return (
    <Layout route={route} onRoute={navigate} lastScanEpochMs={lastScanEpochMs} isScanning={isScanning}
      refresh={() => void refresh()} refreshing={refreshing} deviceCount={inventory?.report.devices.length ?? 0}
      quotaAlert={hasQuotaAlert}>
      {scanError && <p className="tm-state tm-warn" role="status">{i18n.t('loadFailed')}</p>}
      {route === 'dashboard' && <Overview quotas={quotas} inventory={inventory}
        onOpenQuota={(key) => { setWindowRequest(key); setRoute('providers'); }}
        onOpenSessions={() => navigate('sessions')} onOpenAnalytics={() => navigate('analysis')} />}
      {analytics && <Tabs.Root value={route} onValueChange={(value) => navigate(value as RouteName)}>
        <header className="tm-topbar">
          <h1>{analyticsTitle}</h1>
          <TabList label={analyticsTitle} options={[
            { value: 'analysis', label: i18n.t('overview') }, { value: 'models', label: i18n.t('models') },
            { value: 'projects', label: i18n.t('projects') }, { value: 'sessions', label: i18n.t('sessions') },
          ]} />
          {inventory && inventory.report.devices.length > 1 && (route === 'sessions' || route === 'projects') &&
            <span className="tm-badge">{i18n.t('localOnly')}</span>}
        </header>
        <Tabs.Content value={route} className="tm-legacy-content">
          {route === 'analysis' && <AnalyticsOverview />}
          {route === 'projects' && <Projects />}
          {route === 'sessions' && <Sessions />}
          {route === 'models' && <Models />}
        </Tabs.Content>
      </Tabs.Root>}
      {route === 'devices' && <div className="tm-legacy-content"><Devices invitation={pairInvitation} onInvitationHandled={handledInvitation} /></div>}
      {route === 'providers' && <Providers quotas={quotas} initialWindow={windowRequest}
        loading={!quotaReport && !quotaFailed} failed={quotaFailed}
        onReload={reloadQuota} onManageProviders={openProviderSettings} />}
      {route === 'settings' && <div className="tm-legacy-content">
        <Settings initialSection={settingsNav.section} initialProviderId={settingsNav.providerId} sectionRequestKey={settingsNav.key} />
      </div>}
    </Layout>
  );
}

const root = document.getElementById('root');
if (root !== null && window.tokenMeter) {
  createRoot(root).render(<AppShell />);
}
