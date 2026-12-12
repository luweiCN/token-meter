import type { UsageFilter } from './shared/usageFilter.js';
import { contextBridge, ipcRenderer } from 'electron';
import type { PairEvent, PairRequest } from './shared/pairing.js';
import type { CodexResetAPI } from './shared/codexReset.js';
import type { CodexAutoAPI } from './shared/codexAuto.js';
import type { ActiveTokenPlan, ModelsFilter, SessionsFilter, SessionStateEvent, SettingsPatch, TokenPlanPreview, WindowPreferencePatch, WindowReportFilter } from './renderer/api.js';


contextBridge.exposeInMainWorld('tokenMeter', {
  codexAuto: {
    read: () => ipcRenderer.invoke('codexAuto:read'),
    set: (revision, change) => ipcRenderer.invoke('codexAuto:set', revision, change)
  } satisfies CodexAutoAPI,
  codexReset: {
    read: () => ipcRenderer.invoke('codexReset:read'),
    refresh: (scope) => ipcRenderer.invoke('codexReset:refresh', scope),
    prepare: (scope) => ipcRenderer.invoke('codexReset:prepare', scope),
    cancel: () => ipcRenderer.invoke('codexReset:cancel'),
    submit: (scope, id, confirmed) => ipcRenderer.invoke('codexReset:submit', scope, id, confirmed),
    check: (scope, id, refresh) => ipcRenderer.invoke('codexReset:check', scope, id, refresh),
    acknowledge: (scope, id) => ipcRenderer.invoke('codexReset:acknowledge', scope, id)
  } satisfies CodexResetAPI,
  devices: { query: (host: string, from: string, to?: string) => ipcRenderer.invoke('devices:usage', host, from, to) },
  pairing: {
    start: (id: string, request: PairRequest) => ipcRenderer.invoke('pair:start', id, request),
    decide: (id: string, approve: boolean) => ipcRenderer.invoke('pair:decide', id, approve),
    cancel: (id: string) => ipcRenderer.invoke('pair:cancel', id),
    copy: (id: string, field: 'code' | 'url') => ipcRenderer.invoke('pair:copy', id, field),
    list: () => ipcRenderer.invoke('pair:list'),
    remove: (id: string) => ipcRenderer.invoke('pair:remove', id),
    takeInvitation: () => ipcRenderer.invoke('pair:pending'),
    onUpdate: (callback: (id: string, update: PairEvent) => void) => {
      const listener = (_event: unknown, id: string, update: PairEvent) => callback(id, update);
      ipcRenderer.on('pair:update', listener);
      return () => ipcRenderer.removeListener('pair:update', listener);
    },
    onInvitation: (callback: () => void) => {
      const listener = () => callback();
      ipcRenderer.on('pair:link', listener);
      return () => ipcRenderer.removeListener('pair:link', listener);
    }
  },
  settings: {
    takeOpenRequest: () => ipcRenderer.invoke('settings:takeOpenRequest'),
    onOpenRequested: (callback: () => void) => {
      const listener = () => callback();
      ipcRenderer.on('settings:openRequested', listener);
      return () => ipcRenderer.removeListener('settings:openRequested', listener);
    },
    onChanged: (callback: () => void) => {
      const listener = () => callback();
      ipcRenderer.on('settings:changed', listener);
      return () => ipcRenderer.removeListener('settings:changed', listener);
    },
    get: () => ipcRenderer.invoke('settings:get'),
    update: (patch: SettingsPatch, expectedVersion: number) => ipcRenderer.invoke('settings:update', patch, expectedVersion)
  },
  dashboard: {
    queryOverview: () => ipcRenderer.invoke('dashboard:overview')
  },
  overview: {
    query: () => ipcRenderer.invoke('overview:query'),
    subagentBreakdown: (sessionId: number) => ipcRenderer.invoke('overview:subagentBreakdown', sessionId),
    dayModelBreakdown: (date: string) => ipcRenderer.invoke('overview:dayModelBreakdown', date),
    dayProjectBreakdown: (date: string) => ipcRenderer.invoke('overview:dayProjectBreakdown', date),
    // 事件驱动刷新：Swift 扫描完成 → 主进程发 dashboard:invalidate。renderer 收到后
    // 走单飞守卫重取，不会与轮询堆并发。返回取消订阅函数，供组件卸载时清理。
    onInvalidate: (callback: () => void) => {
      const listener = () => callback();
      ipcRenderer.on('dashboard:invalidate', listener);
      return () => ipcRenderer.removeListener('dashboard:invalidate', listener);
    },
    // hooks 事件的细节转发：renderer 据此就地翻转对应会话卡的状态，不等全量重取。
    onSessionEvent: (callback: (event: SessionStateEvent) => void) => {
      const listener = (_event: unknown, payload: SessionStateEvent) => callback(payload);
      ipcRenderer.on('session:stateChanged', listener);
      return () => ipcRenderer.removeListener('session:stateChanged', listener);
    }
  },
  sessions: {
    query: (filter: SessionsFilter) => ipcRenderer.invoke('sessions:query', filter),
    trend: (filter: SessionsFilter) => ipcRenderer.invoke('sessions:trend', filter),
    projects: () => ipcRenderer.invoke('sessions:projects')
  },
  models: {
    query: (filter: ModelsFilter) => ipcRenderer.invoke('models:query', filter),
    trend: (filter: ModelsFilter) => ipcRenderer.invoke('models:trend', filter),
    devices: (filter: WindowReportFilter) => ipcRenderer.invoke('models:devices', filter)
  },
  windows: {
    report: (filter: WindowReportFilter) => ipcRenderer.invoke('windows:report', filter),
    refresh: (provider?: string) => ipcRenderer.invoke('windows:refresh', provider),
    preferences: () => ipcRenderer.invoke('windows:preferences'),
    savePreferences: (patch: WindowPreferencePatch) => ipcRenderer.invoke('windows:savePreferences', patch),
    previewTokenPlans: (requests: TokenPlanPreview[]) => ipcRenderer.invoke('windows:previewTokenPlans', requests),
    saveActiveTokenPlan: (provider: string, plan: ActiveTokenPlan | null) => ipcRenderer.invoke('windows:saveActiveTokenPlan', provider, plan)
  },
  projects: {
    list: (filter?: UsageFilter) => filter ? ipcRenderer.invoke('projects:list', filter) : ipcRenderer.invoke('projects:list'),
    detail: (projectId: number, filter?: UsageFilter, members?: number[]) => filter || members
      ? ipcRenderer.invoke('projects:detail', projectId, filter, members) : ipcRenderer.invoke('projects:detail', projectId)
  },
  index: {
    scanNow: () => ipcRenderer.invoke('index:scanNow'),
    status: () => ipcRenderer.invoke('index:status'),
    isScanning: () => ipcRenderer.invoke('index:isScanning'),
    setRootEnabled: (id: number, enabled: boolean) => ipcRenderer.invoke('index:setRootEnabled', id, enabled),
    startFullReindex: (rootId?: string) => ipcRenderer.invoke('index:fullReindex', rootId),
    onScanProgress: (callback: (progress: unknown) => void) => {
      const listener = (_event: unknown, progress: unknown) => callback(progress);
      ipcRenderer.on('index:scanProgress', listener);
      return () => ipcRenderer.removeListener('index:scanProgress', listener);
    }
  },
  agents: {
    detect: () => ipcRenderer.invoke('agents:detect')
  },
  opencodeGo: {
    login: () => ipcRenderer.invoke('opencodeGo:login'),
    status: () => ipcRenderer.invoke('opencodeGo:status'),
    logout: () => ipcRenderer.invoke('opencodeGo:logout')
  },
  credentials: {
    set: (providerId: string, token: string) => ipcRenderer.invoke('credentials:set', providerId, token),
    state: (providerId: string) => ipcRenderer.invoke('credentials:state', providerId)
  },
  notifications: {
    state: () => ipcRenderer.invoke('notifications:state'),
    requestAuthorization: () => ipcRenderer.invoke('notifications:requestAuthorization')
  },
  windowControls: {
    setButtonsVisible: (visible: boolean) => ipcRenderer.invoke('window:setButtonsVisible', visible)
  }
});
