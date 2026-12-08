import { liveSources, sessionEventState, type SessionAction } from '../shared/liveSession.js';
import { BrowserWindow, ipcMain, session } from 'electron';
import { queryDeviceUsage } from './deviceUsage.js';
import {
  previewTokenPlans, queryModelDevices, queryWindowReport, readWindowPreferences, refreshWindowQuota,
  saveActiveTokenPlan, saveWindowPreferences,
} from './windowUsage.js';
import { registerPairing } from './devicePairing.js';
import { DashboardRepository } from './dashboardRepository.js';
import { IndexStatusRepository } from './indexStatusRepository.js';
import { ModelsRepository } from './modelsRepository.js';
import { OverviewRepository } from './overviewRepository.js';
import { SessionsRepository } from './sessionsRepository.js';

import { openTokenMeterDatabase } from './database.js';
import {
  clearCredentials,
  openLoginWindow,
  readCredentials
} from './opencodeGoLogin.js';
import { readUsdToCnyRate } from './exchangeRate.js';
import { ProjectsRepository } from './projectsRepository.js';
import { takeSettingsOpen } from './settingsNavigation.js';
import { SettingsRepository } from './settingsRepository.js';
import { notifySwift, requestFullRescan, subscribeEvents } from './tokenMeterSocketClient.js';

export function registerIpcHandlers() {
  const db = openTokenMeterDatabase();
  const settings = new SettingsRepository(db);
  const dashboard = new DashboardRepository(db);
  const overview = new OverviewRepository(db);
  const sessions = new SessionsRepository(db);
  const projects = new ProjectsRepository(db);
  const indexStatus = new IndexStatusRepository(db);
  const models = new ModelsRepository(db);
  ipcMain.handle('settings:takeOpenRequest', () => takeSettingsOpen());
  ipcMain.handle('settings:get', async () => {
    const snapshot = settings.get();
    const status = snapshot.codexResetAutoRedeemEnabled
      ? await notifySwift('codex.resetCredits.status').catch(() => null)
      : null;
    return {
      ...snapshot,
      codexResetAutoRedeemStatus: snapshot.codexResetAutoRedeemEnabled
        ? status?.result?.message ?? '菜单栏应用未运行，暂时无法自动使用'
        : '自动使用已关闭',
      exchangeRateUsdToCny: readUsdToCnyRate()
    };
  });
  ipcMain.handle('settings:update', async (_event, patch, expectedVersion) => {
    try {
      const result = settings.update(patch, expectedVersion);
      if (patch.appLanguage !== undefined) {
        for (const window of BrowserWindow.getAllWindows()) window.webContents.send('settings:changed');
      }
      try {
        const response = await notifySwift('settingsChanged', { version: String(result.requestedVersion) });
        if (!response.ok) {
          throw new Error(response.error ?? 'TokenMeter Swift IPC returned an error');
        }
        return { ...result, status: 'applied' };
      } catch (error) {
        const message = error instanceof Error ? error.message : 'Unknown Swift IPC failure';
        return {
          ...result,
          status: 'failed',
          error: { requestedVersion: result.requestedVersion, message }
        };
      }
    } catch (error) {
      const message = error instanceof Error ? error.message : 'Unknown settings update failure';
      const requestedVersion = typeof expectedVersion === 'number' && Number.isFinite(expectedVersion) ? expectedVersion : 0;
      return {
        requestedVersion,
        status: 'failed',
        error: { requestedVersion, message }
      };
    }
  });
  registerPairing();
  ipcMain.handle('devices:usage', (_event, host: string, from: string, to?: string) => queryDeviceUsage(host, from, to));
  ipcMain.handle('dashboard:overview', async () => dashboard.overview());
  ipcMain.handle('overview:query', async () => overview.buildOverview());
  ipcMain.handle('overview:subagentBreakdown', async (_event, sessionId: number) => overview.subagentBreakdown(sessionId));
  ipcMain.handle('overview:dayModelBreakdown', async (_event, date: string) => overview.dayModelBreakdown(date));
  ipcMain.handle('overview:dayProjectBreakdown', async (_event, date: string) => overview.dayProjectBreakdown(date));
  ipcMain.handle('sessions:query', async (_event, filter) => sessions.query(filter));
  ipcMain.handle('sessions:trend', async (_event, filter) => sessions.trend(filter));
  ipcMain.handle('models:query', async (_event, filter) => models.query(filter));
  ipcMain.handle('models:trend', async (_event, filter) => models.trend(filter));
  ipcMain.handle('models:devices', async (_event, filter) => queryModelDevices(filter ?? {}));
  ipcMain.handle('windows:report', async (_event, filter) => {
    const result = await queryWindowReport(filter ?? {});
    const from = filter?.fromEpochMs;
    const to = filter?.toEpochMs;
    const provider = filter?.provider;
    if (typeof provider !== 'string' || !Number.isFinite(from) || !Number.isFinite(to) ||
      to <= from || to - from > 32 * 86_400_000 || !result.models?.some((row) => row.deviceId === result.localDevice)) {
      return result;
    }
    const evidence = new Map(overview.windowModelCache(provider, from, to).map((item) => [item.model, item]));
    return { ...result, models: result.models.map((row) => {
      const matching = row.deviceId === result.localDevice && !row.daily ? evidence.get(row.model) : undefined;
      if (!matching || matching.tokens !== row.tokens) return row;
      return { ...row, cacheHit: matching.input > 0 ? matching.cacheRead / matching.input : undefined,
        costUnknownEvents: matching.unknownCost };
    }) };
  });
  ipcMain.handle('windows:refresh', async (_event, provider?: string) => refreshWindowQuota(provider));
  ipcMain.handle('windows:preferences', async () => readWindowPreferences());
  ipcMain.handle('windows:savePreferences', async (_event, patch) => saveWindowPreferences(patch ?? {}));
  ipcMain.handle('windows:previewTokenPlans', async (_event, requests) => previewTokenPlans(requests));
  ipcMain.handle('windows:saveActiveTokenPlan', async (_event, provider, plan) => {
    const changed = await saveActiveTokenPlan(provider, plan);
    if (changed) {
      void Promise.resolve()
        .then(() => notifySwift('settingsChanged', { version: String(settings.get().version) }))
        .catch(() => {});
    }
    return changed;
  });
  ipcMain.handle('sessions:projects', async () => sessions.projects());
  ipcMain.handle('projects:list', async (_event, filter) => projects.list(filter));
  ipcMain.handle('projects:detail', async (_event, projectId: number, filter, members) => projects.detail(Number(projectId), filter, members));
  ipcMain.handle('index:status', async () => indexStatus.status());
  ipcMain.handle('index:isScanning', async () => indexStatus.isScanning());
  ipcMain.handle('index:setRootEnabled', async (_event, id: number, enabled: boolean) => {
    indexStatus.setRootEnabled(Number(id), enabled === true);
  });
  ipcMain.handle('index:scanNow', async () => {
    const result = await notifySwift('scanNow', {}, { timeoutMs: 30_000 });
    if (!result.ok) throw new Error('Scan failed');
    for (const window of BrowserWindow.getAllWindows()) window.webContents.send('dashboard:invalidate');
  });
  // 全量重扫用流式进度维持连接，避免等待长达数分钟的单次响应。
  ipcMain.handle('index:fullReindex', async (event) => {
    await requestFullRescan((progress) => {
      event.sender.send('index:scanProgress', progress);
    });
    event.sender.send('dashboard:invalidate');
  });
  // 应用内 API Key 存 macOS 钥匙串，读写都在 Swift 侧——Electron 只转发、不落明文。
  ipcMain.handle('credentials:set', async (_event, providerId: string, token: string) => {
    const response = await notifySwift('credentials.set', { providerId: String(providerId), token: String(token ?? '') });
    if (response.ok) {
      // 钥匙串写入已经完成；刷新另起请求，保存按钮无需等待所有 provider 的网络轮询。
      void notifySwift('quota.refresh').catch(() => {});
    }
    return response.result?.hasToken === 'true';
  });
  ipcMain.handle('credentials:state', async (_event, providerId: string) => {
    try {
      const response = await notifySwift('credentials.state', { providerId: String(providerId) });
      return response.result?.hasToken === 'true';
    } catch {
      return null;
    }
  });
  // OpenCode Go 登录：主进程开 WebView 登录 opencode.ai，捕获 auth cookie +
  // workspaceId 写入 ~/.config/opencode/opencode-quota/opencode-go.json，
  // 随后通知 Swift 绕过节流立即刷新额度（menu bar 秒级可见）。
  ipcMain.handle('opencodeGo:login', async () => {
    const result = await openLoginWindow();
    if (result.ok) {
      try {
        const response = await notifySwift('quota.refresh');
        if (!response.ok) {
          return { ...result, swiftRefresh: false };
        }
      } catch {
        return { ...result, swiftRefresh: false };
      }
    }
    return result;
  });
  ipcMain.handle('opencodeGo:status', async () => {
    const credentials = readCredentials();
    return credentials
      ? { configured: true, workspaceId: credentials.workspaceId }
      : { configured: false, workspaceId: null };
  });
  ipcMain.handle('opencodeGo:logout', async () => {
    clearCredentials();
    // 持久 WebView 里的登录 cookie 也要清，否则「退出后再登录」窗口仍带着旧账号
    // 直接进 dashboard，没有重新选择账号的机会。
    try {
      await session.fromPartition('persist:opencode-go').clearStorageData({ storages: ['cookies'] });
    } catch {
      // 清理失败不阻塞退出流程
    }
    try {
      await notifySwift('quota.refresh');
    } catch {
      // Swift 未运行时忽略，下次启动自然读到空配置
    }
  });
  // agent CLI 检测由 Swift 执行（登录 shell PATH + --version 探测），设置页 A 区消费。
  // Swift 未运行时返回 null，页面按「检测不可用」展示。
  ipcMain.handle('agents:detect', async () => {    try {
      // 4 个 CLI 串行 --version 最多几秒到 20s（node 启动慢），放宽超时。
      const response = await notifySwift('agents.detect', {}, { timeoutMs: 30_000 });
      return JSON.parse(response.result?.agents ?? '[]');
    } catch {
      return null;
    }
  });
  // macOS 通知授权只能由 Swift app 发起（UNUserNotificationCenter 归属 app bundle），
  // 设置页 D 区经此转发。Swift 未运行时回落 unknown，页面按「无法确认」展示。
  ipcMain.handle('notifications:state', async () => {
    try {
      const response = await notifySwift('notifications.state');
      return response.result?.state ?? 'unknown';
    } catch {
      return 'unknown';
    }
  });
  ipcMain.handle('notifications:requestAuthorization', async () => {
    try {
      // 系统授权弹窗要等用户点，2s 默认超时必误报——放宽到 60s。
      const response = await notifySwift('notifications.requestAuthorization', {}, { timeoutMs: 60_000 });
      return response.result?.state ?? 'unknown';
    } catch {
      return 'unknown';
    }
  });
  // 顶部栏（紧凑）布局把 logo 顶到左上角，原生红绿灯会压在上面。renderer 在
  // 紧凑布局下默认藏起按钮、悬停左上角热区才显示（setWindowButtonVisibility 仅 macOS）。
  ipcMain.handle('window:setButtonsVisible', async (event, visible) => {
    BrowserWindow.fromWebContents(event.sender)?.setWindowButtonVisibility(visible === true);
  });
  // Swift 事件推送 → 全窗口失效通知：hooks 上报（会话点亮/熄灭）与扫描完成
  // （data.changed）都触发 Overview 重取，实时性不再只依赖 60s 轮询兜底。
  // agent.sessionEvent 额外转发带细节的 session:stateChanged——renderer 先把
  // 匹配卡片的状态就地翻转（约百毫秒级），随后的全量重取只是校准。
  subscribeEvents((event) => {
    if (event.kind !== 'agent.sessionEvent' && event.kind !== 'data.changed') return;
    // heartbeat/blocked（PostToolUse 心跳，活跃对话约 2 秒一发）只做局部翻卡；
    // 整页重取留给低频事件：start（新会话占位卡要靠重新查询才出现）、stop、
    // 以及扫描完成的 data.changed——否则 renderer 每 2 秒整页重取。
    const isSessionEvent = event.kind === 'agent.sessionEvent';
    const shouldInvalidate = !isSessionEvent || event.event === 'start' || event.event === 'stop';
    for (const window of BrowserWindow.getAllWindows()) {
      if (isSessionEvent) {
        const sourceKind = Object.hasOwn(liveSources, event.agent)
          ? liveSources[event.agent as keyof typeof liveSources][0] : undefined;
        if (sourceKind && event.sessionId && Object.hasOwn(sessionEventState, event.event)) {
          window.webContents.send('session:stateChanged', {
            sourceKind,
            sessionKey: event.sessionId,
            event: event.event as SessionAction
          });
        }
      }
      if (shouldInvalidate) {
        window.webContents.send('dashboard:invalidate');
      }
    }
  });
}
