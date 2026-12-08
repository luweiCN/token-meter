import type { UsageFilter } from '../shared/usageFilter.js';
import type { AppLanguage } from '../shared/appLanguage.js';
import type { SessionAction } from '../shared/liveSession.js';
export type { AppLanguage } from '../shared/appLanguage.js';
import type { PairingAPI } from '../shared/pairing.js';
import type { DayModelRow, DayProjectRow, OverviewPayload, SubagentRow } from '../main/overviewRepository.js';

export type { OverviewPayload, OverviewReady, OverviewEmpty } from '../main/overviewRepository.js';
export type {
  OverviewKpis,
  TrendBucket,
  AgentTrendRow,
  AgentTrendSeries,
  HeatmapDay,
  ModelRank,
  ProviderCreditSummary,
  ActivityRow,
  SubagentRow,
  DayModelRow,
  DayProjectRow
} from '../main/overviewRepository.js';

/// Swift 全量重扫的流式进度（index:scanProgress）。字段与 ipc.test.ts 的 fixture 一致。
export interface ScanProgress {
  kind: string;
  filesTotal: number;
  filesDone: number;
  bytesTotal: number;
  bytesDone: number;
  currentRoot: string;
}

export interface ProviderConfigOverride {
  providerId: string;
  enabled?: boolean;
  displayName?: string;
  menuRank?: number;
  showInMenuBar?: boolean;
  showInCharts?: boolean;
  menubarGlyphWindow?: MenubarWindowChoice;
  menubarNumberWindow?: MenubarWindowChoice;
  menubarGlyphWindows?: string[];
  menubarNumberWindows?: string[];
}

/// 菜单栏样式族（与主进程 settingsRepository / Swift MenuBarStyleId 同名单；
/// renderer 不 import main 模块，此处独立导出一份常量供画廊等使用）。
export const MENUBAR_STYLE_IDS = [
  'rings', 'vbars', 'hbar', 'digits', 'dots', 'caps', 'ticks', 'ring1',
  'grid', 'sentinel', 'monogram', 'strip', 'tagnum', 'deck2', 'ringdeck', 'barsdeck'
] as const;
export type MenubarStyleId = (typeof MENUBAR_STYLE_IDS)[number];
export type MenubarWindowChoice = 'short' | 'long' | 'both' | 'all';
export type MenubarUsageTail = 'off' | 'tok' | 'cost';
export type MenubarWindowOrder = 'longFirst' | 'shortFirst';
export type PeakBadgeStyle = 'dotWord' | 'dot' | 'word' | 'pill';

export interface MenubarAppearance {
  style: MenubarStyleId;
  showName: boolean;
  showGlyph: boolean;
  showNumber: boolean;
  usage: MenubarUsageTail;
  windowOrder: MenubarWindowOrder;
  showPeakBadge: boolean;
  showPeakSection: boolean;
  peakBadgeStyle: PeakBadgeStyle;
  pinnedBalanceProviderId?: string;
}

export interface SettingsSnapshot {
  version: number;
  menuBarPrimaryProviderId?: string;
  autoRefreshSeconds: number;
  enabledAgentKinds: string[];
  providerOverrides: ProviderConfigOverride[];
  /// 额度用量告警阈值（usedPercent 达到即通知）。0 = 关闭，有效值 50~100。
  quotaUsedThresholdPercent: number;
  codexResetAutoRedeemEnabled: boolean;
  codexResetAutoRedeemStatus?: string;
  menubarAppearance: MenubarAppearance;
  /// 金额显示币种（美元存储，人民币只在显示层换算）。
  appLanguage: AppLanguage;
  displayCurrency: 'usd' | 'cny';
  /// 主进程注入的 USD→CNY 显示汇率（Swift 日更缓存；不可用时为兜底值）。
  exchangeRateUsdToCny: number;
}

export interface SettingsPatch {
  menuBarPrimaryProviderId?: string;
  autoRefreshSeconds?: number;
  enabledAgentKinds?: string[];
  /// providerId → 显示名；空串表示清除自定义、回落到默认名。
  providerDisplayNames?: Record<string, string>;
  /// 0 = 关闭告警，50~100 = 用量达该百分比时通知。
  quotaUsedThresholdPercent?: number;
  codexResetAutoRedeemEnabled?: boolean;
  /// providerId → 启停(设置页额度供应商行开关;主进程 settingsRepository 同名字段)。
  providerEnabled?: Record<string, boolean>;
  menubarStyle?: MenubarStyleId;
  menubarShowName?: boolean;
  menubarShowGlyph?: boolean;
  menubarShowNumber?: boolean;
  menubarUsage?: MenubarUsageTail;
  menubarWindowOrder?: MenubarWindowOrder;
  menubarShowPeakBadge?: boolean;
  menubarShowPeakSection?: boolean;
  menubarPeakBadgeStyle?: PeakBadgeStyle;
  appLanguage?: AppLanguage;
  displayCurrency?: 'usd' | 'cny';
  /// providerId → 菜单栏显示（show_in_menu_bar；独立于 enabled 的数据启停）。
  providerMenubarVisible?: Record<string, boolean>;
  providerGlyphWindow?: Record<string, MenubarWindowChoice>;
  providerNumberWindow?: Record<string, MenubarWindowChoice>;
  providerGlyphWindows?: Record<string, string[]>;
  providerNumberWindows?: Record<string, string[]>;
}

export const MENUBAR_APPEARANCE_DEFAULT: MenubarAppearance = {
  style: 'rings',
  showName: true,
  showGlyph: true,
  showNumber: true,
  usage: 'tok',
  windowOrder: 'longFirst',
  showPeakBadge: true,
  showPeakSection: true,
  peakBadgeStyle: 'dotWord'
};

/// macOS 通知授权状态（Swift UNUserNotificationCenter 经 IPC 转发）。
export type NotificationAuthState = 'authorized' | 'denied' | 'notDetermined' | 'unknown';

/// agent CLI 检测结果（Swift AgentBinaryDetector 经 IPC 转发）。
export interface AgentBinaryStatus {
  kind: string;
  found: boolean;
  path?: string | null;
  version?: string | null;
}

/// hooks 会话事件的细节转发（session:stateChanged）：renderer 据此局部翻转卡片状态。
export interface SessionStateEvent {
  sourceKind: string;
  sessionKey: string;
  event: SessionAction;
}

export interface SettingsApplyRequest {
  requestedVersion: number;
  status: 'pending' | 'applied' | 'failed';
  error?: {
    requestedVersion: number;
    message: string;
  };
}

export interface DashboardModelBreakdownRow {
  modelName: string;
  sessionsCount: number;
  tokensTotal: number;
  costUsdMicros: number;
}

export interface DashboardProviderBreakdownRow {
  providerId: string;
  sessionsCount: number;
  tokensTotal: number;
}

export interface DashboardDailyTrendRow {
  usageDate: string;
  tokensTotal: number;
  sessionsCount: number;
}

export interface DashboardOverview {
  sessionCount: number;
  totalTokens: number;
  activeModelCount: number;
  totalCostUsdMicros: number;
  costUnknownEvents: number;
  modelBreakdown: DashboardModelBreakdownRow[];
  providerBreakdown: DashboardProviderBreakdownRow[];
  dailyTrend: DashboardDailyTrendRow[];
}


export interface SessionsFilter extends UsageFilter {
  limit?: number;
  offset?: number;
  projectIds?: number[];
  sortBy?: 'tokens' | 'cost' | 'start';
  sortDir?: 'asc' | 'desc';
}

/// 模型维度筛选(与主进程 modelsRepository.ModelsFilter 同形)。
/// 时间点是毫秒精度的闭区间——「额度刷新时刻 → 周期结束」的统计场景。
export interface ModelsFilter extends UsageFilter {
  sortBy?: 'tokens' | 'cost' | 'events' | 'lastUsed';
  sortDir?: 'asc' | 'desc';
}

/// 模型维度一行(与主进程 modelsRepository.ModelItem 同形)。
export interface ModelUsageItem {
  model: string;
  displayName: string;
  tokensTotal: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokenUnreportedEvents: number;
  eventsCount: number;
  sessionsCount: number;
  agents: string[];
  credits: Array<{
    providerId: string;
    creditsPicos: string;
    creditEvents: number;
  }>;
  firstUsedEpochMs: number;
  lastUsedEpochMs: number;
  cacheRead?: number;
  cacheHit?: number;
}

export interface ModelsQueryResult {
  items: ModelUsageItem[];
}

/// 模型用量趋势（模型页直方图，与主进程 ModelTrendResult 同形）。
export interface ModelTrendRow {
  bucket: string;
  model: string;
  tokens: number;
}

export interface ModelTrendResult {
  buckets: string[];
  rows: ModelTrendRow[];
}

/// 其他设备的模型行。会话数不在这里：别的机器没有会话明细。
export interface WindowDeviceModel {
  model: string;
  deviceId: string;
  deviceName: string;
  tokens: number;
  costMicros: number;
  cacheHit?: number;
  costUnknownEvents?: number;
  daily?: boolean;
  provider?: string;
}

export interface ModelDevicesResult {
  localDevice: string;
  models: WindowDeviceModel[];
  note?: string;
  error?: string;
}

export interface WindowDevice {
  id: string;
  name: string;
  /// 用户给这台机器填的账号名称。空字符串表示还没单独指定。
  account?: string;
}

export interface MeterSample {
  from: number;
  to: number;
  fromAt?: string;
  toAt?: string;
  costMicros?: number;
  tokens?: number;
  costExcluded?: boolean;
  tokenExcluded?: boolean;
  historical?: boolean;
}

export interface QuotaValuation {
  step: number;
  stepCostMicros?: number;
  stepTokens?: number;
  costMicros?: number;
  tokens?: number;
  fullCostMicros?: number;
  fullTokens?: number;
  samples: MeterSample[];
}

export interface QuotaWindowCycle {
  readings: { at: string; remainingPercent: number }[];
  samples?: MeterSample[];
}

export interface QuotaWindowBasis {
  current: QuotaWindowCycle;
  previous?: QuotaWindowCycle;
  earlier?: { from: string; through: string; samples?: MeterSample[] }[];
}

export interface QuotaPlannerModel {
  id: string;
  label: string;
  usdPerMillion?: number;
  apiPrice?: WindowPrice;
  mix?: { input: number; output: number; cacheRead: number; cacheWrite: number };
  mixSource?: 'model' | 'history' | 'pool';
  promptCache?: PromptCacheHistory;
  cacheReadShare?: number;
  unavailable?: 'usage' | 'price';
}

export interface PromptCacheHistory {
  medianHitRate: number;
  days: number;
}

export interface TokenPlanInput {
  modelId: string;
  mode: 'share' | 'tokens';
  quantity?: number;
  pool?: '' | 'gemini' | '3p' | 'other';
}

export interface ActiveTokenPlan {
  id: string;
  name: string;
  entries: TokenPlanInput[];
}

export interface TokenPlanAllocation {
  modelId: string;
  label: string;
  mode: TokenPlanInput['mode'];
  tokens?: number;
  costMicros?: number;
  usdPerMillion?: number;
  apiPrice?: WindowPrice;
  cacheReadTokens?: number;
  promptCache?: PromptCacheHistory;
  issue?: string;
}

export interface TokenPlanEstimate {
  budgetMicros?: number;
  differenceMicros?: number;
  totalTokens?: number;
  totalCostMicros?: number;
  allocations: TokenPlanAllocation[];
  error?: string;
}

export interface TokenPlanResult extends TokenPlanEstimate {
  id: string;
  name: string;
}

export interface TokenPlanPreview {
  entries: TokenPlanInput[];
  scope: { budgetMicros?: number; models: readonly QuotaPlannerModel[] };
}

export interface WindowView {
  id: string;
  label: string;
  timeProgress?: number;
  officialUsed?: number;
  observedSpan?: number;
  partialStart?: boolean;
  tokens: number;
  costMicros: number;
  fullTokens?: number;
  fullCostMicros?: number;
  remainTokens?: number;
  remainCostMicros?: number;
  remainingPercent?: number;
  conflict?: boolean;
  incomplete?: boolean;
  readingAt?: string;
  resetAt?: string;
  valuation?: QuotaValuation;
  basis?: QuotaWindowBasis;
  plannerModels?: QuotaPlannerModel[];
  modelPlan?: TokenPlanResult;
  worthMedianMicros?: number;
  worthMeanMicros?: number;
  worthSlices?: number;
  /// 包含额度已经打满。金额是打满前记下的费用，不是 5% 外推。
  worthSpent?: boolean;
}

export interface WindowAmount {
  label: string;
  amount: string;
  unit?: string;
  isCredit?: boolean;
  readingAt?: string;
  valuation?: QuotaValuation;
  plannerModels?: QuotaPlannerModel[];
  modelPlan?: TokenPlanResult;
}

export interface WindowAccount {
  provider: string;
  label: string;
  hash?: string;
  devices: WindowDevice[];
  windows: WindowView[];
  balances?: WindowAmount[];
  tokens: number;
  costMicros: number;
  inputTokens?: number;
  outputTokens?: number;
  cacheReadTokens?: number;
  cacheWriteTokens?: number;
}

export interface WindowPrice {
  model: string;
  inputPerMTok?: number;
  outputPerMTok?: number;
  cacheReadPerMTok?: number;
  cacheWritePerMTok?: number;
}

export interface WindowReport {
  localDevice: string;
  accounts: WindowAccount[];
  /// 供应商页用的聚合。旧命令行没有这个字段时，页面退回 accounts。
  groups?: WindowAccount[];
  models: WindowDeviceModel[];
  prices?: WindowPrice[];
  providerPlans?: WindowProviderPlan[];
  note?: string;
}

export interface WindowProviderPlan {
  provider: string;
  models: QuotaPlannerModel[];
  modelPlan?: TokenPlanResult;
}

export interface WindowPreferences {
  deviceAccounts: Record<string, Record<string, string>>;
  creditUsdPerPoint: Record<string, Record<string, number>>;
}

export interface WindowPreferencePatch {
  deviceAccount?: { provider: string; device: string; account: string };
  creditUsdPerPoint?: { provider: string; account: string; usd: number | null };
}

export interface WindowReportFilter {
  fromEpochMs?: number;
  toEpochMs?: number;
  device?: string;
  model?: string;
  provider?: string;
}

/// 会话活跃趋势（会话页直方图，与主进程 SessionTrendResult 同形）：
/// 事件日口径（与菜单栏「今日」一致），sessions = 当天活跃主会话数。
export interface SessionTrendRow {
  costUnknownEvents?: number;
  bucket: string;
  providerId: string;
  tokens: number;
  tokenUnreportedEvents: number;
  costUsdMicros: number;
  creditsPicos: string;
  creditEvents: number;
  sessions: number;
}

export interface SessionTrendResult {
  buckets: string[];
  rows: SessionTrendRow[];
}

/// 会话列表一行：只列主会话，token/成本含子代理合计（与总览口径一致）。
export interface SessionItem {
  id: number;
  sessionKey: string;
  sourceKind: string;
  providerId: string | null;
  projectId: number | null;
  projectDisplayName: string | null;
  modelName: string | null;
  title: string | null;
  firstEventEpochMs: number;
  lastEventEpochMs: number;
  tokensTotal: number;
  tokenUnreportedEvents: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  creditsPicos: string;
  creditEvents: number;
  /// 主会话自己的 usage 事件数（不含子代理会话的）。
  eventsCount: number;
  subagentCount: number;
}

export interface SessionQueryResult {
  items: SessionItem[];
  total: number;
}

export interface SessionProjectOption {
  id: number;
  displayName: string;
  sessionsCount: number;
}

/// 项目卡片（view-projects）。成本/token 从 daily_rollup 按项目聚合。
export interface ProjectCard {
  id: number;
  displayName: string;
  pathLabel: string;
  sessionsCount: number;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokensTotal: number;
  tokenUnreportedEvents: number;
  /// 近 14 天每日花费（USD micros），日对齐补零。
  spark: number[];
  lastActiveDate: string | null;
}

export interface ProjectDetail {
  id: number;
  displayName: string;
  pathLabel: string;
  sessionsCount: number;
  activeDays: number;
  lastActiveDate: string | null;
  costUsdMicros: number;
  costUnknownEvents: number;
  tokensTotal: number;
  tokenUnreportedEvents: number;
  dailyCost: Array<{ date: string; costUsdMicros: number }>;
  models: Array<{ model: string; tokens: number; tokenUnreportedEvents: number; costUsdMicros: number }>;
  agents: Array<{
    providerId: string;
    tokens: number;
    tokenUnreportedEvents: number;
    costUsdMicros: number;
    creditsPicos: string;
    creditEvents: number;
  }>;
}

export interface ScanRootSummary {
  id: number;
  kind: string;
  rootPathLabel: string;
  displayName: string;
  enabled: boolean;
  scanMode: string;
  lastScanStartedAt: string | null;
  lastScanFinishedAt: string | null;
  lastSuccessfulCursor: string | null;
  lastError: string | null;
  /// 与主进程 indexStatusRepository.ScanRoot 同形:三个计数都是非空(coalesce 0)。
  fileCount: number;
  totalSizeBytes: number;
  eventsCount: number;
}

export interface ScanRunSummary {
  id: number;
  scanRootId: number | null;
  runKind: string;
  startedAt: string;
  finishedAt: string | null;
  status: string;
  filesSeen: number;
  filesChanged: number;
  filesDeleted: number;
  sessionsAdded: number;
  sessionsUpdated: number;
  sessionsDeleted: number;
  usageRowsAdded: number;
  bytesRead: number;
  cursorBefore: string | null;
  cursorAfter: string | null;
  errorSummary: string | null;
}

export interface FailedFileSummary {
  id: number;
  scanRootId: number;
  relativePath: string;
  fileType: string;
  parseError: string | null;
  updatedAt: string;
}

export interface IndexStatusResult {
  runs: ScanRunSummary[];
  roots: ScanRootSummary[];
  failedFiles: FailedFileSummary[];
  liveReports?: { agent: 'claudeCode' | 'codex'; lastSeenAt: string }[];
}

export interface DeviceQuotaWindow {
  label: string;
  remainingPercent?: number;
  remainingAmount?: string;
  usedAmount?: string;
  totalAmount?: string;
  unit?: string;
}

export interface DeviceReport {
  devices: Array<{
    id: string; name: string; local: boolean; os: string; tokens: number; unknownTokens: number;
    unknownCost?: number; costMicros?: number; observed: number; partialSources?: number;
    input?: number; cacheRead?: number; cacheWrite?: number;
  }>;
  agents: Array<{ agent: string; model: string; input: number; output: number; cacheRead: number; cacheWrite: number; costMicros: number; unknownCost: number; unknownTokens: number; creditsPicos?: string }>;
  quotas: Array<{ provider: string; account: string; observedAt: string; balance?: string; balanceUnit?: string; windows?: DeviceQuotaWindow[] }>;
  tokens: number;
  unknownTokens: number;
  unknownCost: number;
  costMicros: number;
}

declare global {
  interface Window {
    tokenMeter: {
      devices: { query(host: string, from: string, to?: string): Promise<DeviceReport> };
      pairing: PairingAPI;
      settings: {
        takeOpenRequest(): Promise<boolean>;
        onChanged?(callback: () => void): () => void;
        onOpenRequested(callback: () => void): () => void;
        get(): Promise<SettingsSnapshot>;
        update(patch: SettingsPatch, expectedVersion: number): Promise<SettingsApplyRequest>;
      };
      dashboard: {
        queryOverview(): Promise<DashboardOverview>;
      };
      overview: {
        query(): Promise<OverviewPayload>;
        subagentBreakdown(sessionId: number): Promise<SubagentRow[]>;
        dayModelBreakdown(date: string): Promise<DayModelRow[]>;
        dayProjectBreakdown(date: string): Promise<DayProjectRow[]>;
        onInvalidate(callback: () => void): () => void;
        onSessionEvent(callback: (event: SessionStateEvent) => void): () => void;
      };
      sessions: {
        query(filter: SessionsFilter): Promise<SessionQueryResult>;
        trend(filter: SessionsFilter): Promise<SessionTrendResult>;
        projects(): Promise<SessionProjectOption[]>;
      };
      models: {
        query(filter: ModelsFilter): Promise<ModelsQueryResult>;
        trend(filter: ModelsFilter): Promise<ModelTrendResult>;
        devices(filter: WindowReportFilter): Promise<ModelDevicesResult>;
      };
      windows: {
        report(filter: WindowReportFilter): Promise<WindowReport>;
        refresh?(provider?: string): Promise<void>;
        preferences(): Promise<WindowPreferences>;
        savePreferences(patch: WindowPreferencePatch): Promise<WindowPreferences>;
        previewTokenPlans(requests: TokenPlanPreview[]): Promise<TokenPlanEstimate[]>;
        saveActiveTokenPlan(provider: string, plan: ActiveTokenPlan | null): Promise<boolean>;
      };
      projects: {
        list(filter?: UsageFilter): Promise<ProjectCard[]>;
        detail(projectId: number, filter?: UsageFilter, members?: number[]): Promise<ProjectDetail | null>;
      };
      index: {
        scanNow?(): Promise<void>;
        status(): Promise<IndexStatusResult>;
        isScanning(): Promise<boolean>;
        setRootEnabled(id: number, enabled: boolean): Promise<void>;
        startFullReindex(rootId?: string): Promise<unknown>;
        onScanProgress(callback: (progress: ScanProgress) => void): () => void;
      };
      agents: {
        /// null = 检测不可用（菜单栏应用未运行）。
        detect(): Promise<AgentBinaryStatus[] | null>;
      };
      opencodeGo: {
        /// 打开 WebView 登录窗，成功时凭证已写盘并触发额度刷新。
        login(): Promise<{ ok: boolean; reason: 'captured' | 'cancelled' | 'missing-cookie' | 'no-workspace'; swiftRefresh?: boolean }>;
        status(): Promise<{ configured: boolean; workspaceId: string | null }>;
        logout(): Promise<void>;
      };
      credentials: {
        /// 存/清应用内 API Key（token 空串 = 清除）。返回操作后是否已配置。
        set(providerId: string, token: string): Promise<boolean>;
        /// null = 状态不可查（菜单栏应用未运行）。
        state(providerId: string): Promise<boolean | null>;
      };
      notifications: {
        state(): Promise<NotificationAuthState>;
        requestAuthorization(): Promise<NotificationAuthState>;
      };
      windowControls: {
        setButtonsVisible(visible: boolean): Promise<void>;
      };
    };
  }
}
