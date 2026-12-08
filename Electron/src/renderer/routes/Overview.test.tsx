// @vitest-environment jsdom
import { act, cleanup, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { ActivityRow, DeviceReport, OverviewReady, SessionStateEvent } from '../api.js';
import { TooltipProvider } from '../components/ui/tooltip.js';
import { Overview } from './Overview.js';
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
const queryDevices = vi.fn(async () => report);

beforeEach(() => {
  HTMLElement.prototype.scrollIntoView ??= () => {};
  vi.stubGlobal('matchMedia', vi.fn(() => ({ matches: true })));
  vi.spyOn(navigator, 'language', 'get').mockReturnValue('en');
  queryDevices.mockClear();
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

  scope.focus();
  await user.keyboard('{Enter}');
  await user.click(screen.getByRole('option', { name: 'Local only' }));
  await waitFor(() => expect(hero.getByText('120')).toBeTruthy());
  expect(hero.getByText('2 main sessions')).toBeTruthy();
  expect(queryDevices).toHaveBeenCalledWith('', '2026-12-03', '2026-12-03');
});
