// @vitest-environment jsdom
import { act, cleanup, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { ActivityRow, DeviceReport, OverviewReady, SessionStateEvent, WindowAccount } from '../api.js';
import { TooltipProvider } from '../components/ui/tooltip.js';
import { Overview } from './Overview.js';
import { quotaProviderCard } from './quotaData.js';
import type { DeviceInventory } from './overviewScopes.js';

let sessionEvent: ((event: SessionStateEvent) => void) | undefined;
const session: ActivityRow = {
  sessionId: 1, sourceKind: 'dsh_jsonl', sourceSessionKey: 's1', providerId: 'dsh', projectName: 'project',
  primaryModel: 'model', models: ['model'], tokensTotal: 120, tokenUnreportedEvents: 0,
  firstEventEpochMs: Date.now() - 3_600_000, costUsdMicros: 100, costUnknownEvents: 0, creditsPicos: '0',
  creditEvents: 0, msSinceLastEvent: 50_000, subagentCount: 0, state: 'working',
};
const fixture: OverviewReady = {
  dataState: 'ready', today: '2026-12-09', todayCacheHit: 0.84, yesterdaySameTimeTokens: 100,
  kpis: {
    todayTokens: 120, todayTokenUnreportedEvents: 0, todaySessions: 2, todayCostUsdMicros: 0,
    todayCostUnknownEvents: 2, yesterdayTokens: 500, monthTokens: 200, weekTokens: 180,
    weekCostUsdMicros: 50_000, monthCostUsdMicros: 60_000, totalTokens: 300,
    weekCostUnknownEvents: 2, monthCostUnknownEvents: 2, totalCostUsdMicros: 70_000, totalCostUnknownEvents: 2,
    monthTokenUnreportedEvents: 0, weekTokenUnreportedEvents: 0, totalTokenUnreportedEvents: 0, totalEvents: 20,
    totalSessions: 10, firstDate: '2026-12-01',
  },
  trend: [], trendRange: { from: '2026-12-03', to: '2026-12-09', granularity: 'day' },
  agentTrend: {
    day: { granularity: 'day', from: '', to: '', buckets: [], rows: [] },
    week: { granularity: 'week', from: '', to: '', buckets: [], rows: [] },
    month: { granularity: 'month', from: '', to: '', buckets: [], rows: [] },
  },
  heatmap: [], heatmapLastDay: '2026-12-09', heatmapDays: 365,
  modelRanking: [], providerCredits: [], sessionRail: [session],
};
const observed = Math.floor(Date.now() / 1_000);
const report: DeviceReport = {
  devices: [
    { id: 'local', name: 'Mac', local: true, os: 'darwin', tokens: 120, unknownTokens: 0, observed, costMicros: 0, unknownCost: 2 },
    { id: 'remote', name: 'Linux', local: false, os: 'linux', tokens: 150, unknownTokens: 1, observed, costMicros: 200_000, unknownCost: 1 },
  ],
  agents: [], quotas: [], tokens: 270, costMicros: 200_000, unknownCost: 3, unknownTokens: 1,
};
const queryDevices = vi.fn(async (_scope: string, _from: string, _to: string) => report);

beforeEach(() => {
  HTMLElement.prototype.scrollIntoView ??= () => {};
  vi.stubGlobal('matchMedia', vi.fn(() => ({ matches: true })));
  vi.spyOn(navigator, 'language', 'get').mockReturnValue('en');
  queryDevices.mockReset().mockResolvedValue(report);
  vi.stubGlobal('tokenMeter', {
    overview: {
      query: vi.fn(async () => fixture), onInvalidate: () => () => {},
      onSessionEvent: (callback: typeof sessionEvent) => { sessionEvent = callback; return () => {}; },
    },
    devices: { query: queryDevices },
  });
});
afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

function mount(inventory?: DeviceInventory) {
  const onOpenSessions = vi.fn();
  render(<TooltipProvider><Overview inventory={inventory} quotas={[]} onOpenAnalytics={vi.fn()}
    onOpenQuota={vi.fn()} onOpenSessions={onOpenSessions} /></TooltipProvider>);
  return { onOpenSessions };
}

it('shows local data without device range queries and collapses the live strip on stop', async () => {
  const user = userEvent.setup();
  const { onOpenSessions } = mount({ today: fixture.today, requestedAt: Date.now(),
    report: { ...report, devices: report.devices.slice(0, 1) } });
  const live = within(await screen.findByRole('region', { name: 'Live sessions' }));
  expect(live.getByText('Running')).toBeTruthy();
  expect(screen.queryByRole('combobox', { name: 'Device scope' })).toBeNull();
  expect(screen.getByText('† 2 unpriced events', { selector: '.tm-hero .tm-badge' })).toBeTruthy();
  expect(screen.getByText('+20% vs this time yesterday')).toBeTruthy();
  expect(queryDevices).not.toHaveBeenCalled();

  act(() => sessionEvent?.({ sourceKind: 'dsh_jsonl', sessionKey: 's1', event: 'idle' }));
  expect(live.getByText('Waiting')).toBeTruthy();
  act(() => sessionEvent?.({ sourceKind: 'dsh_jsonl', sessionKey: 's1', event: 'stop' }));
  expect(live.getByText('No active sessions')).toBeTruthy();
  await user.click(live.getByRole('button', { name: 'View 2 sessions today' }));
  expect(onOpenSessions).toHaveBeenCalledOnce();
});

it('defaults to all devices, switches to remote and local usage, and labels local sessions', async () => {
  const user = userEvent.setup();
  mount({ today: fixture.today, requestedAt: Date.now(), report });
  const scope = screen.getByRole('combobox', { name: 'Device scope' });
  const hero = within(document.querySelector('.tm-hero') as HTMLElement);
  expect(hero.getByText('270')).toBeTruthy();
  expect(hero.getByText('† 3 unpriced events')).toBeTruthy();
  expect(await screen.findByText('Local only', { selector: '.tm-section-head span' })).toBeTruthy();

  scope.focus();
  await user.keyboard('{Enter}');
  await user.click(screen.getByRole('option', { name: 'Linux' }));
  await waitFor(() => expect(hero.getByText('150')).toBeTruthy());
  expect(hero.queryByText(/main sessions/)).toBeNull();
  expect(hero.getByText('† Missing token counts (1)')).toBeTruthy();
  expect(await screen.findByText('All-time session count unavailable for this device')).toBeTruthy();

  scope.focus();
  await user.keyboard('{Enter}');
  await user.click(screen.getByRole('option', { name: 'Local only' }));
  await waitFor(() => expect(hero.getByText('120')).toBeTruthy());
  expect(hero.getByText('2 main sessions')).toBeTruthy();
  expect(queryDevices).toHaveBeenCalledWith('', '2026-12-03', '2026-12-03');
});

it('opens window details in Overview and keeps the all-time local KPI visible after closing it', async () => {
  const user = userEvent.setup();
  const onOpenQuota = vi.fn();
  const account: WindowAccount = {
    provider: 'codex', label: 'Pro', devices: [], tokens: 0, costMicros: 0, windows: [
      { id: 'codex-secondary', label: '7d', remainingPercent: 0, resetAt: '2099-12-09T10:00:00Z', tokens: 1, costMicros: 0 },
    ],
    balances: [{ label: 'Credits', amount: '0.005', isCredit: true }],
  };
  render(<TooltipProvider><Overview quotas={[quotaProviderCard('codex', 'Codex', [account])]} onOpenQuota={onOpenQuota}
    onOpenSessions={vi.fn()} onOpenAnalytics={vi.fn()} /></TooltipProvider>);
  const total = await screen.findByRole('heading', { name: 'All-time total' });
  expect(total.parentElement?.textContent).toContain('300');
  expect(total.parentElement?.textContent).toContain('10 main sessions');
  expect(screen.getByText('<0.01')).toHaveProperty('title', '0.005');
  await user.click(screen.getByRole('button', { name: /Codex/ }));
  const sheet = await screen.findByRole('dialog', { name: /Codex.*Window details/ });
  expect(within(sheet).getByText('Using credits')).toBeTruthy();
  expect(onOpenQuota).not.toHaveBeenCalled();
  await user.keyboard('{Escape}');
  await user.click(screen.getByRole('button', { name: 'Open Quotas' }));
  expect(onOpenQuota).toHaveBeenCalledOnce();
});

it('waits for all seven device readings and preserves the actual ratio across metric changes', async () => {
  const user = userEvent.setup();
  let finishHistory = () => {};
  const history = new Promise<void>((resolve) => { finishHistory = resolve; });
  queryDevices.mockImplementation(async (_, from, to) => {
    await history;
    return {
      ...report, costMicros: from === to && from === '2026-12-03' ? 1_000_000 : 600_000,
      tokens: !from ? 17_000 : from === to && from === '2026-12-03' ? 2_700 : 1_200,
    };
  });
  mount({ today: fixture.today, requestedAt: Date.now(), report });
  expect(document.querySelector('.tm-usage-bar')).toBeNull();
  await act(async () => { finishHistory(); });
  const today = await waitFor(() => {
    const bar = document.querySelector<HTMLElement>('.tm-usage-target[data-latest="true"] .tm-usage-bar');
    expect(bar?.style.getPropertyValue('--bar-ratio')).toBe('0.1');
    return bar!;
  });
  const lifetime = await screen.findByRole('heading', { name: 'All-time total' });
  expect(lifetime.parentElement?.textContent).toContain('17K');
  expect(lifetime.parentElement?.textContent).toContain('10 main sessions · Local only');
  const controls = screen.getByRole('group', { name: '7-day usage pulse' });
  await user.click(within(controls).getByRole('button', { name: 'Spend' }));
  expect(today.isConnected).toBe(true);
  expect(today.style.getPropertyValue('--bar-ratio')).toBe('0.2');
  expect(queryDevices).toHaveBeenCalledWith('', '', '');
  queryDevices.mockResolvedValue(report);
});
