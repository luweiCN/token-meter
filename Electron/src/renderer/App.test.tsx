// @vitest-environment jsdom

import { cleanup, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import type { Mock } from 'vitest';

import { AppShell } from './App.js';
import { dismissToast } from './components/toast.js';
import type { SettingsSnapshot } from './stores/settingsStore.js';

interface SettingsPatch {
  menuBarPrimaryProviderId?: string;
  autoRefreshSeconds?: number;
  enabledAgentKinds?: string[];
}

interface SettingsApplyRequest {
  requestedVersion: number;
  status: 'pending' | 'applied' | 'failed';
}

interface IndexStatusResult {
  roots: Array<{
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
    fileCount: number;
    totalSizeBytes: number;
    eventsCount: number;
  }>;
  runs: Array<{
    id: number;
    scanRootId: number;
    startedAt: string;
    finishedAt: string | null;
    runKind: string;
    status: string;
    filesSeen: number;
    filesChanged: number;
    usageRowsAdded: number;
    bytesRead: number;
    errorSummary: string | null;
  }>;
  failedFiles: Array<{
    id: number;
    scanRootId: number;
    relativePath: string;
    fileType: string;
    parseError: string;
    updatedAt: string;
  }>;
}

interface DashboardOverview {
  sessionCount: number;
  totalTokens: number;
  activeModelCount: number;
  totalCostUsdMicros: number;
  modelBreakdown: Array<{
    modelName: string;
    sessionsCount: number;
    tokensTotal: number;
    costUsdMicros: number;
  }>;
  providerBreakdown: Array<{
    providerId: string;
    sessionsCount: number;
    tokensTotal: number;
  }>;
  dailyTrend: Array<{
    usageDate: string;
    tokensTotal: number;
    sessionsCount: number;
  }>;
}

interface TokenMeterApi {
  pairing: {
    takeInvitation: Mock<() => Promise<string | null>>;
    onInvitation: Mock<(callback: () => void) => () => void>;
  };
  settings: {
    takeOpenRequest: Mock<() => Promise<boolean>>;
    onOpenRequested: Mock<(callback: () => void) => () => void>;
    get: Mock<() => Promise<SettingsSnapshot>>;
    update: Mock<(patch: SettingsPatch, expectedVersion: number) => Promise<SettingsApplyRequest>>;
  };
  dashboard: {
    queryOverview: Mock<() => Promise<DashboardOverview>>;
  };
  overview: {
    query: Mock<() => Promise<{ dataState: string }>>;
    onInvalidate: Mock<(callback: () => void) => () => void>;
    onSessionEvent: Mock<(callback: (event: unknown) => void) => () => void>;
  };
  sessions: {
    query: Mock<() => Promise<{ items: unknown[]; total: number }>>;
    trend: Mock<() => Promise<{ buckets: string[]; rows: unknown[] }>>;
    projects: Mock<() => Promise<unknown[]>>;
  };
  models: Window['tokenMeter']['models'];
  windows: Window['tokenMeter']['windows'];
  projects: {
    list: Mock<() => Promise<unknown[]>>;
    detail: Mock<(projectId: number) => Promise<unknown>>;
  };
  index: {
    status: Mock<() => Promise<IndexStatusResult>>;
    isScanning: Mock<() => Promise<boolean>>;
    setRootEnabled: Mock<(id: number, enabled: boolean) => Promise<void>>;
    startFullReindex: Mock<() => Promise<unknown>>;
    onScanProgress: Mock<(callback: (progress: unknown) => void) => () => void>;
  };
  agents: {
    detect: Mock<() => Promise<Array<{ kind: string; found: boolean; path?: string | null; version?: string | null }> | null>>;
  };
  opencodeGo: {
    login: Mock<() => Promise<{ ok: boolean; reason: string; swiftRefresh?: boolean }>>;
    status: Mock<() => Promise<{ configured: boolean; workspaceId: string | null }>>;
    logout: Mock<() => Promise<void>>;
  };
  credentials: {
    set: Mock<(providerId: string, token: string) => Promise<boolean>>;
    state: Mock<(providerId: string) => Promise<boolean | null>>;
  };
  notifications: {
    state: Mock<() => Promise<string>>;
    requestAuthorization: Mock<() => Promise<string>>;
  };
  windowControls: {
    setButtonsVisible: Mock<(visible: boolean) => Promise<void>>;
  };
}

const settingsSnapshot: SettingsSnapshot = {
  version: 12,
  menuBarPrimaryProviderId: 'codex',
  autoRefreshSeconds: 300,
  quotaUsedThresholdPercent: 0,
  codexResetAutoRedeemEnabled: false,
  appLanguage: 'zh-CN',
  displayCurrency: 'cny',
  exchangeRateUsdToCny: 6.76,
  menubarAppearance: {
    style: 'rings',
    showName: true,
    showGlyph: true,
    showNumber: true,
    usage: 'tok',
    windowOrder: 'longFirst',
    showPeakBadge: true,
    showPeakSection: true,
    peakBadgeStyle: 'dotWord'
  },
  enabledAgentKinds: ['claudeCode', 'codex'],
  providerOverrides: [
    {
      providerId: 'codex',
      displayName: 'Codex',
      enabled: true,
      menuRank: 1,
      showInMenuBar: true,
      showInCharts: true,
      showPlanInPopover: null
    },
    {
      providerId: 'claude-code',
      displayName: 'Claude Code',
      enabled: true,
      menuRank: 2,
      showInMenuBar: true,
      showInCharts: true,
      showPlanInPopover: null
    }
  ]
};

const indexStatusResult: IndexStatusResult = {
  roots: [
    {
      id: 1,
      kind: 'codex_jsonl',
      rootPathLabel: '~/.codex/records',
      displayName: 'Codex',
      enabled: true,
      scanMode: 'incremental',
      lastScanStartedAt: '2026-07-03T10:10:00Z',
      lastScanFinishedAt: '2026-07-03T10:10:05Z',
      lastSuccessfulCursor: 'cursor-123',
      lastError: null,
      fileCount: 4921,
      totalSizeBytes: 2048_000,
      eventsCount: 38455
    },
    {
      id: 2,
      kind: 'opencode_sqlite',
      rootPathLabel: '~/.local/share/opencode',
      displayName: 'OpenCode',
      enabled: false,
      scanMode: 'disabled',
      lastScanStartedAt: '2026-07-03T09:00:00Z',
      lastScanFinishedAt: '2026-07-03T09:00:01Z',
      lastSuccessfulCursor: null,
      lastError: 'database operation failed',
      fileCount: 1584,
      totalSizeBytes: 512_000,
      eventsCount: 16447
    }
  ],
  runs: [
    {
      id: 42,
      scanRootId: 2,
      startedAt: '2026-07-03T10:15:00Z',
      finishedAt: '2026-07-03T10:15:06Z',
      runKind: 'full',
      status: 'partial',
      filesSeen: 8,
      filesChanged: 3,
      usageRowsAdded: 6,
      bytesRead: 4096,
      errorSummary: '1 file failed'
    }
  ],
  failedFiles: [
    {
      id: 100,
      scanRootId: 2,
      relativePath: 'bad/session.jsonl',
      fileType: 'jsonl_session',
      parseError: 'database operation failed',
      updatedAt: '2026-07-03T11:00:09Z'
    }
  ]
};

const healthyIndexStatusResult: IndexStatusResult = {
  ...indexStatusResult,
  roots: indexStatusResult.roots.map((root) => ({ ...root, lastError: null })),
  runs: [
    {
      ...indexStatusResult.runs[0],
      id: 43,
      status: 'ok',
      errorSummary: null
    }
  ],
  failedFiles: []
};

const dashboardOverview: DashboardOverview = {
  sessionCount: 2250,
  totalTokens: 41729280449,
  activeModelCount: 3,
  totalCostUsdMicros: 36000,
  modelBreakdown: [
    { modelName: 'claude-sonnet', sessionsCount: 1200, tokensTotal: 23000000000, costUsdMicros: 24000 },
    { modelName: 'gpt-5', sessionsCount: 900, tokensTotal: 18000000000, costUsdMicros: 12000 }
  ],
  providerBreakdown: [
    { providerId: 'claude-code', sessionsCount: 1200, tokensTotal: 23000000000 },
    { providerId: 'codex', sessionsCount: 900, tokensTotal: 18000000000 }
  ],
  dailyTrend: [
    { usageDate: '2026-07-01', tokensTotal: 1000, sessionsCount: 2 },
    { usageDate: '2026-07-02', tokensTotal: 2000, sessionsCount: 3 }
  ]
};

function expectNoEnglishScaffold() {
  for (const text of ['Task 14 will connect', 'Dashboard', 'Sessions', 'Index Status', 'Settings', 'Waiting for data']) {
    expect(screen.queryAllByText(text, { exact: false })).toHaveLength(0);
  }
}

async function openAgent(user: ReturnType<typeof userEvent.setup>, name: string) {
  await user.click(screen.getByRole('button', { name: 'Coding Agent' }));
  await user.click(await screen.findByRole('button', { name: `选择 ${name}` }));
  return screen.getByLabelText(name, { selector: '.qp-detail' });
}

async function openProvider(user: ReturnType<typeof userEvent.setup>, name: string) {
  await user.click(within(screen.getByRole('navigation', { name: '主导航' })).getByRole('button', { name: '额度' }));
  await user.click(screen.getByRole('button', { name: '管理供应商' }));
  await user.click(await screen.findByRole('button', { name: `选择 ${name}` }));
  return screen.getByLabelText(name, { selector: '.qp-detail' });
}

function installTokenMeterApi(): TokenMeterApi {
  const api: TokenMeterApi = {
    pairing: {
      takeInvitation: vi.fn(async () => null),
      onInvitation: vi.fn(() => () => {})
    },
    settings: {
      takeOpenRequest: vi.fn(async () => false),
      onOpenRequested: vi.fn(() => () => {}),
      get: vi.fn<() => Promise<SettingsSnapshot>>(),
      update: vi.fn<(patch: SettingsPatch, expectedVersion: number) => Promise<SettingsApplyRequest>>()
    },
    dashboard: {
      queryOverview: vi.fn<() => Promise<DashboardOverview>>()
    },
    overview: {
      query: vi.fn<() => Promise<{ dataState: string }>>(),
      onInvalidate: vi.fn<(callback: () => void) => () => void>(() => () => {}),
      onSessionEvent: vi.fn<(callback: (event: unknown) => void) => () => void>(() => () => {})
    },
    sessions: {
      query: vi.fn(async () => ({ items: [], total: 0 })),
      trend: vi.fn(async () => ({ buckets: [], rows: [] })),
      projects: vi.fn(async () => [])
    },
    models: {
      query: vi.fn(async () => ({ items: [] })),
      trend: vi.fn(async () => ({ buckets: [], rows: [] })),
      devices: vi.fn(async () => ({ localDevice: 'local', models: [] }))
    },
    windows: {
      report: vi.fn(async () => ({ localDevice: 'local', accounts: [], groups: [], models: [] })),
      preferences: vi.fn(async () => ({ deviceAccounts: {}, creditUsdPerPoint: {} })),
      savePreferences: vi.fn(async () => ({ deviceAccounts: {}, creditUsdPerPoint: {} })),
      previewTokenPlans: vi.fn(async () => []),
      saveActiveTokenPlan: vi.fn(async () => false)
    },
    projects: {
      list: vi.fn(async () => [
        {
          id: 1, displayName: 'token-meter', pathLabel: '~/code/ai/token-meter',
          isGitRepo: true,
          sessionsCount: 42, costUsdMicros: 1_300_000, costUnknownEvents: 0,
          tokensTotal: 999, spark: Array.from({ length: 14 }, () => 0), lastActiveDate: '2026-07-10'
        }
      ]),
      detail: vi.fn(async () => null)
    },
    index: {
      status: vi.fn<() => Promise<IndexStatusResult>>(),
      isScanning: vi.fn<() => Promise<boolean>>(async () => false),
      setRootEnabled: vi.fn<(id: number, enabled: boolean) => Promise<void>>(async () => {}),
      startFullReindex: vi.fn<() => Promise<unknown>>(),
      onScanProgress: vi.fn<(callback: (progress: unknown) => void) => () => void>(() => () => {})
    },
    agents: {
      detect: vi.fn(async () => [
        { kind: 'claudeCode', found: true, path: '/usr/local/bin/claude', version: '2.1.207 (Claude Code)' },
        { kind: 'codex', found: false, path: null, version: null },
        { kind: 'omp', found: true, path: '/opt/homebrew/bin/omp', version: 'omp/16.4.8' },
        { kind: 'opencode', found: true, path: '/opt/homebrew/bin/opencode', version: '1.17.18' }
      ])
    },
    opencodeGo: {
      login: vi.fn(async () => ({ ok: false, reason: 'cancelled' })),
      status: vi.fn(async () => ({ configured: false, workspaceId: null })),
      logout: vi.fn(async () => {})
    },
    credentials: {
      set: vi.fn<(providerId: string, token: string) => Promise<boolean>>(async (_id, token) => token !== ''),
      state: vi.fn<(providerId: string) => Promise<boolean | null>>(async () => false)
    },
    notifications: {
      state: vi.fn<() => Promise<string>>(async () => 'notDetermined'),
      requestAuthorization: vi.fn<() => Promise<string>>(async () => 'authorized')
    },
    windowControls: {
      setButtonsVisible: vi.fn<(visible: boolean) => Promise<void>>(async () => {})
    }
  };

  Object.defineProperty(window, 'tokenMeter', {
    configurable: true,
    value: api
  });

  return api;
}

describe('AppShell renderer routes', () => {
  let api: TokenMeterApi;

  beforeEach(() => {
    vi.spyOn(navigator, 'language', 'get').mockReturnValue('zh-CN');
    document.body.innerHTML = '<div id="root"></div>';
    vi.stubGlobal('ResizeObserver', class { observe() {} unobserve() {} disconnect() {} });
  api = installTokenMeterApi();
    api.settings.get.mockResolvedValue(settingsSnapshot);
    api.settings.update.mockResolvedValue({ requestedVersion: 13, status: 'pending' });
    api.index.status.mockResolvedValue(indexStatusResult);
    api.dashboard.queryOverview.mockResolvedValue(dashboardOverview);
    api.overview.query.mockResolvedValue({ dataState: 'needs-reindex' });
    api.index.startFullReindex.mockResolvedValue({ ok: true });
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    dismissToast();
    Reflect.deleteProperty(window, 'tokenMeter');
  });

  it('renders Chinese primary route buttons and marks the active route', async () => {
    render(<AppShell />);

    const nav = await screen.findByRole('navigation', { name: '主导航' });
    expect(within(nav).getByRole('button', { name: '总览' }).getAttribute('aria-current')).toBe('page');
    expect(within(nav).getByRole('button', { name: '用量分析' }).getAttribute('aria-current')).toBeNull();
    expect(within(nav).getByRole('button', { name: '设置' }).getAttribute('aria-current')).toBeNull();
    // 索引状态已并入设置页数据区，侧栏不再单列。
    expect(within(nav).queryByRole('button', { name: '索引状态' })).toBeNull();
    expect((within(nav).getByRole('button', { name: '用量分析' }) as HTMLButtonElement).disabled).toBe(false);
    expect(within(nav).getAllByRole('button').map((button) => button.textContent)).toEqual(
      ['总览', '额度', '用量分析', '设备', '设置']
    );
    // 「查询」已移除（用户裁定 2026-07-17：不需要该页）。
    expect(within(nav).queryByRole('button', { name: '查询' })).toBeNull();
    expect(document.querySelectorAll('a:not([href])')).toHaveLength(0);
    expectNoEnglishScaffold();
  });

  it('renders the overview page from its own query on the default route', async () => {
    // 概览页（Overview）自持数据，App 不再把索引摘要塞进首页；索引健康在「索引状态」页。
    render(<AppShell />);

    expect(await screen.findByText('扫描本机记录以开始统计用量')).toBeTruthy();
    await waitFor(() => {
      expect(api.overview.query).toHaveBeenCalledTimes(1);
    });
    expect(screen.queryByText('等待数据')).toBeNull();
    expectNoEnglishScaffold();
  });

  it('opens Settings when launched by the menu bar shortcut', async () => {
    api.settings.takeOpenRequest.mockResolvedValueOnce(true);
    render(<AppShell />);

    expect(await screen.findByRole('heading', { name: '设置', level: 1 })).toBeTruthy();
  });

  it('opens Settings in an existing window when the menu bar shortcut is clicked', async () => {
    render(<AppShell />);
    await screen.findByRole('heading', { name: '总览', level: 1 });

    api.settings.takeOpenRequest.mockResolvedValueOnce(true);
    const [[onOpenRequested]] = api.settings.onOpenRequested.mock.calls;
    onOpenRequested();

    expect(await screen.findByRole('heading', { name: '设置', level: 1 })).toBeTruthy();
  });

  it('refreshes the sidebar index summary when the window regains focus', async () => {
    api.index.status.mockResolvedValueOnce(indexStatusResult).mockResolvedValue(healthyIndexStatusResult);
    render(<AppShell />);

    await waitFor(() => {
      expect(api.index.status).toHaveBeenCalledTimes(1);
    });

    window.dispatchEvent(new Event('focus'));

    // App 只维护侧栏「上次扫描」摘要；聚焦时重拉一次。
    await waitFor(() => {
      expect(api.index.status.mock.calls.length).toBeGreaterThanOrEqual(2);
    });
  });

  it('updates the menu bar badge independently of the popover section from Settings', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    await user.click(await screen.findByRole('button', { name: '菜单栏外观' }));
    const section = screen.getByRole('switch', { name: '在菜单栏弹窗中显示峰谷时段' });
    const badge = screen.getByRole('switch', { name: '在顶部菜单栏显示峰/谷标识' });
    expect(section.getAttribute('aria-checked')).toBe('true');
    expect(badge.getAttribute('aria-checked')).toBe('true');

    const version = settingsSnapshot.version + 1;
    api.settings.update.mockImplementationOnce(async () => {
      api.settings.get.mockResolvedValue({
        ...settingsSnapshot,
        version,
        menubarAppearance: { ...settingsSnapshot.menubarAppearance, showPeakBadge: false }
      });
      return { requestedVersion: version, status: 'applied' };
    });
    await user.click(badge);

    expect(api.settings.update).toHaveBeenCalledWith({ menubarShowPeakBadge: false }, settingsSnapshot.version);
    await waitFor(() => expect(badge.getAttribute('aria-checked')).toBe('false'));
    expect(section.getAttribute('aria-checked')).toBe('true');
  });

  it('shows a loading indicator beside the last scan time while a scan is active', async () => {
    api.index.isScanning.mockResolvedValue(true);
    render(<AppShell />);

    expect(await screen.findByRole('status', { name: '正在同步' })).toBeTruthy();
    // 全量并行测试负载下可能已跨过 1s 轮询间隔；这里验证首次查询与指示灯，
    // 不把计时器恰好未触发当成产品契约。
    expect(api.index.isScanning.mock.calls.length).toBeGreaterThanOrEqual(1);
  });

  it('parses SQLite UTC scan timestamps without adding the local timezone offset', async () => {
    vi.spyOn(Date, 'now').mockReturnValue(Date.parse('2026-07-20T00:10:05Z'));
    api.index.status.mockResolvedValue({
      ...indexStatusResult,
      roots: [{
        ...indexStatusResult.roots[0],
        lastScanStartedAt: '2026-07-20 00:10:00',
        lastScanFinishedAt: '2026-07-20 00:10:00'
      }]
    });
    render(<AppShell />);

    expect(await screen.findByText('刚刚同步')).toBeTruthy();
  });

  it('changes the visible route content when sidebar controls are clicked', async () => {
    const user = userEvent.setup();
    render(<AppShell />);

    expect(screen.getByRole('heading', { level: 1, name: '总览' })).toBeTruthy();
    expectNoEnglishScaffold();

    await user.click(screen.getByRole('button', { name: '用量分析' }));
    await user.click(within(await screen.findByRole('tablist', { name: '用量分析' }, { timeout: 2500 })).getByRole('tab', { name: '会话' }));
    expect(screen.getByRole('heading', { level: 2, name: '会话记录' })).toBeTruthy();
    expect(await screen.findByRole('button', { name: '筛选项目' })).toBeTruthy();
    expect(screen.getByPlaceholderText('搜索用量…')).toBeTruthy();
    expectNoEnglishScaffold();

    await user.click(within(await screen.findByRole('tablist', { name: '用量分析' }, { timeout: 2500 })).getByRole('tab', { name: '项目' }));
    expect(screen.getByRole('heading', { level: 2, name: '项目' })).toBeTruthy();
    expect(screen.getByRole('button', { name: '用量分析' }).getAttribute('aria-current')).toBe('page');
    // 项目卡：名称 + 脱敏路径 + 会话数。
    expect(await screen.findByText('token-meter')).toBeTruthy();
    expect(screen.getByText('~/code/ai/token-meter')).toBeTruthy();
    expect(screen.getByRole('cell', { name: '42' })).toBeTruthy();
    expect(!!document.querySelector('.tm-sparkline i[style*=stagger]')).toBe(true);
    expectNoEnglishScaffold();

    await user.click(screen.getByRole('button', { name: '设置' }));
    expect(await screen.findByRole('heading', { level: 1, name: '设置' })).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Coding Agent' })).toBeTruthy();
    expectNoEnglishScaffold();
  });

  it('uses the shared chart motion on project sparklines, columns, and distribution bars', async () => {
    const user = userEvent.setup();
    api.projects.detail.mockResolvedValue({
      id: 1,
      displayName: 'token-meter',
      pathLabel: '~/code/ai/token-meter',
      sessionsCount: 42,
      activeDays: 2,
      lastActiveDate: '2026-07-20',
      costUsdMicros: 1_300_000,
      costUnknownEvents: 0,
      tokensTotal: 999,
      dailyCost: [
        { date: '2026-07-19', costUsdMicros: 300_000 },
        { date: '2026-07-20', costUsdMicros: 1_000_000 }
      ],
      models: [{ model: 'gpt-5', tokens: 999, costUsdMicros: 1_300_000 }],
      agents: [{ providerId: 'codex', tokens: 999, costUsdMicros: 1_300_000 }]
    });
    render(<AppShell />);

    await user.click(screen.getByRole('button', { name: '用量分析' }));
    await user.click(within(await screen.findByRole('tablist', { name: '用量分析' }, { timeout: 2500 })).getByRole('tab', { name: '项目' }));
    await screen.findByText('token-meter');
    expect(!!document.querySelector('.tm-sparkline i[style*=stagger]')).toBe(true);
    await user.click(screen.getByRole('button', { name: 'token-meter' }));

    await waitFor(() => expect(document.querySelectorAll('.tm-usage-bar')).toHaveLength(2));
    expect(screen.getByText('gpt-5')).toBeTruthy();
    expect((document.querySelectorAll<HTMLElement>('.tm-usage-bar')[1]).style.getPropertyValue('--bar-stagger')).toBe('9ms');
  });

  it('keeps all directories and index errors with their owning agent', async () => {
    const user = userEvent.setup();
    api.index.status.mockResolvedValue({
      ...indexStatusResult,
      roots: [
        ...indexStatusResult.roots,
        { ...indexStatusResult.roots[0], id: 3, displayName: 'Codex 归档', rootPathLabel: '~/.codex/archived_sessions' }
      ]
    });
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    expect(screen.queryByText('~/.codex/records')).toBeNull();

    const codex = await openAgent(user, 'Codex CLI');
    expect(await within(codex).findByText('~/.codex/records')).toBeTruthy();
    expect(within(codex).getByText('~/.codex/archived_sessions')).toBeTruthy();
    expect(within(codex).getAllByText('38,455 条已索引事件')).toHaveLength(2);
    expect(within(codex).queryByText('~/.local/share/opencode')).toBeNull();

    await user.click(screen.getByRole('button', { name: '选择 OpenCode' }));
    const openCode = screen.getByLabelText('OpenCode', { selector: '.qp-detail' });
    expect(within(openCode).getByText('已暂停')).toBeTruthy();
    expect(within(openCode).getByText(/1 个文件解析失败/)).toBeTruthy();
    expect(within(openCode).queryByText('~/.codex/records')).toBeNull();
    expectNoEnglishScaffold();
  });

  it('confirms and rebuilds the session database from the settings data section', async () => {
    const user = userEvent.setup();
    api.index.startFullReindex.mockImplementationOnce(async () => {
      api.index.status.mockResolvedValue({ ...indexStatusResult, failedFiles: [] });
    });
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    await user.click(await screen.findByRole('button', { name: '会话数据库' }));
    expect(await screen.findByText('54,902 条已索引事件')).toBeTruthy();
    await user.click(screen.getByRole('button', { name: '重建数据库…' }));
    const dialog = await screen.findByRole('dialog', { name: '重建会话索引' });
    expect(within(dialog).getByText(/设置和原始记录会保留/)).toBeTruthy();
    expect(api.index.startFullReindex).not.toHaveBeenCalled();
    await user.click(within(dialog).getByRole('button', { name: '确认重建' }));
    await waitFor(() => expect(api.index.startFullReindex).toHaveBeenCalledTimes(1));

    const openCode = await openAgent(user, 'OpenCode');
    expect(await within(openCode).findByText('~/.local/share/opencode')).toBeTruthy();
    expect(within(openCode).queryByText(/个文件解析失败/)).toBeNull();
  });

  it('toggles a coding agent kind through the whitelisted settings API', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    const agent = await openAgent(user, 'OMP');
    const toggle = within(agent).getByRole('switch', { name: '计入用量统计' });
    expect(toggle.getAttribute('aria-checked')).toBe('false');

    await user.click(toggle);
    await waitFor(() => {
      expect(api.settings.update).toHaveBeenCalledWith({ enabledAgentKinds: ['claudeCode', 'codex', 'omp'] }, 12);
    });
  });

  it('changes the scan interval through the whitelisted settings API', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    await user.click(await screen.findByRole('button', { name: '会话数据库' }));
    await user.click(await screen.findByRole('tab', { name: /30\s?秒/ }));

    await waitFor(() => {
      expect(api.settings.update).toHaveBeenCalledWith({ autoRefreshSeconds: 30 }, 12);
    });
  });

  it('shows a failed settings status in the agent details when the whitelisted update rejects', async () => {
    const user = userEvent.setup();
    api.settings.update.mockRejectedValueOnce(new Error('stale version'));
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    const agent = await openAgent(user, 'OMP');
    await user.click(within(agent).getByRole('switch', { name: '计入用量统计' }));

    const status = await within(agent).findByRole('status');
    expect(status.textContent).toMatch(/未能保存更改/);
    expectNoEnglishScaffold();
  });

  it('shows detected CLI versions in agent details and flags a missing enabled CLI in the list', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    expect(screen.queryByText(/2\.1\.207/)).toBeNull();
    const claude = await openAgent(user, 'Claude Code');
    expect(await within(claude).findByText(/2\.1\.207/)).toBeTruthy();
    expect(screen.getByText('未找到命令行')).toBeTruthy();
    await user.click(screen.getByRole('button', { name: '选择 OMP' }));
    expect(screen.getByText(/omp\/16\.4\.8/)).toBeTruthy();

    expect(api.agents.detect).toHaveBeenCalledTimes(1);
    await user.click(screen.getByRole('button', { name: '重新检测' }));
    await waitFor(() => expect(api.agents.detect).toHaveBeenCalledTimes(2));
    expectNoEnglishScaffold();
  });

  it('manages quota providers inline in Settings and jumps from Quota Report', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await openProvider(user, '智谱 GLM');
    expect(await screen.findByRole('heading', { level: 1, name: '设置' })).toBeTruthy();
    expect(screen.queryByRole('dialog')).toBeNull();

    await user.click(await screen.findByRole('switch', { name: '启用 智谱 GLM' }));
    await waitFor(() => {
      expect(api.settings.update).toHaveBeenCalledWith({ providerEnabled: { zhipu: false } }, 12);
    });

    await user.click(screen.getByRole('button', { name: /菜单栏窗口/ }));
    expect(screen.getByRole('group', { name: 'Codex 图形窗口' })).toBeTruthy();
  });

  it('enables Antigravity quota only after the user opts in', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await openProvider(user, 'AGY');
    const toggle = await screen.findByRole('switch', { name: '启用 Antigravity' });
    expect((screen.getByRole('textbox', { name: 'Antigravity 显示名' }) as HTMLInputElement).value).toBe('AGY');
    expect(toggle.getAttribute('aria-checked')).toBe('false');
    await user.click(toggle);
    await waitFor(() => expect(api.settings.update).toHaveBeenCalledWith({ providerEnabled: { antigravity: true } }, 12));
  });

  it('saves a Command Code API key to the keychain without requiring its CLI', async () => {
    const user = userEvent.setup();
    api.credentials.state.mockResolvedValue(true);
    render(<AppShell />);
    const provider = await openProvider(user, 'Command Code');

    const keyInput = within(provider).getByLabelText('Command Code API Key');
    expect(keyInput.getAttribute('type')).toBe('password');
    await user.type(keyInput, 'sk-test-123{Enter}');

    await within(provider).findByText('API Key 已存入钥匙串');
    expect(api.credentials.set).toHaveBeenCalledWith('command-code', 'sk-test-123');

    await user.click(within(provider).getByRole('button', { name: '清除' }));
    await within(provider).findByText('API Key 已清除');
    expect(api.credentials.set).toHaveBeenCalledWith('command-code', '');
    expectNoEnglishScaffold();
  });

  it('toggles a scan root off from its agent details and refreshes the directory list', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    const agent = await openAgent(user, 'Codex CLI');

    await user.click(await within(agent).findByRole('switch', { name: 'Codex 目录启用开关' }));
    await waitFor(() => expect(api.index.setRootEnabled).toHaveBeenCalledWith(1, false));
    expect(api.index.status.mock.calls.length).toBeGreaterThan(2);
    expectNoEnglishScaffold();
  });

  it('shows Codex reset auto-use disabled and only writes the setting after a click', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await openProvider(user, 'Codex');
    const toggle = await screen.findByRole('switch', { name: '重置卡到期前自动使用' });
    expect(toggle.getAttribute('aria-checked')).toBe('false');
    expect(api.settings.update).not.toHaveBeenCalled();
    await user.click(toggle);
    await waitFor(() => expect(api.settings.update).toHaveBeenCalledWith({ codexResetAutoRedeemEnabled: true }, 12));
  });

  it('explains that reset auto-use is paused while the Codex provider is disabled', async () => {
    api.settings.get.mockResolvedValue({ ...settingsSnapshot, codexResetAutoRedeemEnabled: true,
      providerOverrides: [{ providerId: 'codex', enabled: false, showPlanInPopover: null }] });
    const user = userEvent.setup();
    render(<AppShell />);
    await openProvider(user, 'Codex');
    expect(await screen.findByText('Codex 已停用，自动使用已暂停')).toBeTruthy();
    expect(api.settings.update).not.toHaveBeenCalled();
  });

  it('switches the appearance preference to follow-system', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));

    await screen.findByRole('region', { name: '主窗口与语言' });
    await user.click(await screen.findByRole('button', { name: '跟随系统' }));

    expect(localStorage.getItem('tm-theme')).toBe('system');
    // jsdom 的 matchMedia 由 setup 提供（prefers-color-scheme 不匹配 → light）。
    expect(document.documentElement.dataset.theme).toMatch(/dark|light/);
  });

  it('turns the quota alert on with the default threshold and requests notification authorization', async () => {
    const user = userEvent.setup();
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));

    await user.click(await screen.findByRole('button', { name: '额度通知' }));
    await user.click(await screen.findByRole('switch', { name: '额度用量提醒' }));

    await waitFor(() => {
      expect(api.settings.update).toHaveBeenCalledWith({ quotaUsedThresholdPercent: 85 }, 12);
    });
    await waitFor(() => expect(api.notifications.requestAuthorization).toHaveBeenCalled());
    expectNoEnglishScaffold();
  });

  it('turns the quota alert off by writing threshold 0 without touching authorization', async () => {
    const user = userEvent.setup();
    api.settings.get.mockResolvedValue({ ...settingsSnapshot, quotaUsedThresholdPercent: 85 });
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));

    await user.click(await screen.findByRole('button', { name: '额度通知' }));
    await user.click(await screen.findByRole('switch', { name: '额度用量提醒' }));

    await waitFor(() => {
      expect(api.settings.update).toHaveBeenCalledWith({ quotaUsedThresholdPercent: 0 }, 12);
    });
    expect(api.notifications.requestAuthorization).not.toHaveBeenCalled();
  });

  it('shows a failed settings status when initial settings load rejects', async () => {
    const user = userEvent.setup();
    // 持续拒绝：Overview 挂载时也会消耗一次 settings.get（别名映射），Once 会被它抢走。
    api.settings.get.mockRejectedValue(new Error('SQLite unavailable'));
    render(<AppShell />);

    await user.click(screen.getByRole('button', { name: '设置' }));

    await waitFor(() => {
      expect(screen.getByRole('status').textContent).toMatch(/暂时无法读取数据/);
    });
    expectNoEnglishScaffold();
  });

  it('passes providerId to windows.refresh in Settings, shows refresh errors in-panel, and preserves DeviceAccount saved feedback', async () => {
    const user = userEvent.setup();
    let currentAccount = '';
    const refreshQuota = vi.fn(async (providerId?: string) => {
      if (providerId === 'codex') throw new Error('上游额度接口超时');
    });
    const reportMock = vi.fn(async () => ({
      localDevice: 'local',
      models: [],
      accounts: [],
      groups: [{
        provider: 'codex',
        label: currentAccount || '未指定',
        devices: [{ id: 'dev-1', name: 'Mac Studio', account: currentAccount }],
        windows: [{ id: '5h', label: '5 小时', remainingPercent: 75, tokens: 0, costMicros: 0 }],
        tokens: 0,
        costMicros: 0
      }]
    }));
    const savePreferencesMock = vi.fn(async (patch: { deviceAccount?: { account: string } }) => {
      currentAccount = patch.deviceAccount?.account ?? '';
      return { deviceAccounts: { codex: { 'dev-1': currentAccount } }, creditUsdPerPoint: {} };
    });
    api.windows = {
      ...api.windows,
      report: reportMock,
      refresh: refreshQuota,
      savePreferences: savePreferencesMock
    };

    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));

    await user.click(await screen.findByRole('button', { name: '额度供应商' }));
    const devicesCard = await screen.findByRole('region', { name: '设备账号' });
    const input = within(devicesCard).getByRole('textbox', { name: 'Mac Studio 的登录账号' });
    await user.type(input, '家里');
    await user.click(within(devicesCard).getByRole('button', { name: '保存变更' }));

    await waitFor(() => expect(savePreferencesMock).toHaveBeenCalledWith({
      deviceAccount: { provider: 'codex', device: 'dev-1', account: '家里' }
    }));
    // Saving updated report.groups device.account from '' -> '家里'; "已保存" must NOT be swallowed by remount!
    expect(await screen.findByText('已保存')).toBeTruthy();

    await user.click(within(screen.getByRole('main')).getByRole('button', { name: '刷新' }));
    await waitFor(() => expect(refreshQuota).toHaveBeenCalledWith('codex'));
    expect(await screen.findByText(/暂时无法读取数据/)).toBeTruthy();
  });

  it('opens Window & Language, preserves six groups and applies the saved language across routes', async () => {
    const user = userEvent.setup();
    api.settings.update.mockImplementationOnce(async () => {
      api.settings.get.mockResolvedValue({ ...settingsSnapshot, appLanguage: 'en', version: 13 });
      return { status: 'applied', requestedVersion: 13 };
    });
    render(<AppShell />);
    await user.click(screen.getByRole('button', { name: '设置' }));
    const groups = await screen.findByRole('navigation', { name: '设置分类' });
    expect(within(groups).getAllByRole('button').map((button) => button.textContent)).toEqual([
      '主窗口与语言', 'Coding Agent', '额度供应商', '菜单栏外观', '会话数据库', '额度通知',
    ]);
    expect(screen.getByRole('region', { name: '主窗口与语言' })).toBeTruthy();
    await user.click(screen.getByRole('tab', { name: 'English' }));
    expect(api.settings.update).toHaveBeenCalledWith({ appLanguage: 'en' }, 12);
    expect(await screen.findByRole('heading', { name: 'Window & Language' })).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Analytics' })).toBeTruthy();
  });

});
