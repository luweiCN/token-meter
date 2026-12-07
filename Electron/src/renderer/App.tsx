import { useCallback, useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';

import type { IndexStatusResult } from './api.js';
import { Layout, type RouteName } from './components/Layout.js';
import { parseUtcTimestamp } from './format.js';
import { Devices } from './routes/Devices.js';
import { Models } from './routes/Models.js';
import { Overview } from './routes/Overview.js';
import { Projects } from './routes/Projects.js';
import { Providers } from './routes/Providers.js';
import { Sessions } from './routes/Sessions.js';
import { Settings, type SettingsSection } from './routes/Settings.js';
import { settingsStore } from './stores/settingsStore.js';
import './styles.css';
// tailwind.css 在 styles.css 之后:utilities 未分层,与 styles.css 平级按
// specificity 竞争(shadcn 组件类稳赢元素级全局样式,详见 tailwind.css 头注)。
import './tailwind.css';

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
  const [route, setRoute] = useState<RouteName>('dashboard');
  const [settingsNav, setSettingsNav] = useState<{ section: SettingsSection; providerId?: string; key: number }>({
    section: 'providers',
    key: 0
  });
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
    void settingsStore.load().catch(() => {});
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

  const libraryViews = (
    <div className="seg" role="group" aria-label="会话和项目视图">
      <button type="button" className={route === 'sessions' ? 'on' : ''} aria-pressed={route === 'sessions'} onClick={() => setRoute('sessions')}>会话</button>
      <button type="button" className={route === 'projects' ? 'on' : ''} aria-pressed={route === 'projects'} onClick={() => setRoute('projects')}>项目</button>
    </div>
  );

  return (
    <Layout route={route} onRoute={setRoute} lastScanEpochMs={lastScanEpochMs} isScanning={isScanning}>
      {route === 'dashboard' && <Overview />}
      {route === 'projects' && <Projects headerActions={libraryViews} />}
      {route === 'sessions' && <Sessions headerActions={libraryViews} />}
      {route === 'devices' && <Devices invitation={pairInvitation} onInvitationHandled={handledInvitation} />}
      {route === 'models' && <Models />}
      {route === 'providers' && <Providers onManageProviders={openProviderSettings} />}
      {route === 'settings' && (
        <Settings
          initialSection={settingsNav.section}
          initialProviderId={settingsNav.providerId}
          sectionRequestKey={settingsNav.key}
        />
      )}
    </Layout>
  );
}

const root = document.getElementById('root');
if (root !== null) {
  createRoot(root).render(<AppShell />);
}
