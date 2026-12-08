// @vitest-environment jsdom

import { render, screen, fireEvent, within, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { useState } from 'react';
import { TooltipProvider } from '../components/ui/tooltip.js';
import type { RouteName } from '../components/Layout.js';
import { Analytics, type AnalyticsView } from './Analytics.js';
import type { DeviceInventory } from './overviewScopes.js';

const day = '2026-07-10';
const local = { id: 'local', name: 'Mac', local: true, os: 'darwin', observed: 1, tokens: 2_000_000, unknownTokens: 0 };
const peer = { ...local, id: 'peer', name: 'Lab', local: false };
const report = { devices: [local, peer], agents: [], quotas: [], tokens: 3_000_000, unknownTokens: 1, unknownCost: 2, costMicros: 2_000_000 };
const mocks = {
  overview: { query: vi.fn(async () => ({ dataState: 'ready', heatmap: [
    { date: day, tokens: 2_000_000, costUsdMicros: 1_200_000, events: 3, sessions: 1, tokenUnreportedEvents: 0, cacheHit: .82 },
  ], heatmapLastDay: day })), dayModelBreakdown: vi.fn(async () => []), onInvalidate: () => () => {} },
  projects: { list: vi.fn(async () => []) },
  sessions: { query: vi.fn(async () => ({ items: [], total: 0 })), projects: vi.fn(async () => []),
    trend: vi.fn(async () => ({ buckets: [day], rows: [{ bucket: day, providerId: 'codex', tokens: 2_000_000,
      costUsdMicros: 1_200_000, sessions: 1, tokenUnreportedEvents: 0, costUnknownEvents: 2 }] })) },
  models: { query: vi.fn(async () => ({ items: [] })) },
  devices: { query: vi.fn(async () => report) },
};

function TestAnalytics({ inventory }: { inventory?: DeviceInventory }) {
  const [route, setRoute] = useState<AnalyticsView>('analysis');
  return <TooltipProvider><Analytics route={route} inventory={inventory} onRoute={(value: RouteName) => setRoute(value as AnalyticsView)} /></TooltipProvider>;
}

beforeEach(() => {
  vi.spyOn(window.navigator, 'language', 'get').mockReturnValue('en-US');
  vi.stubGlobal('tokenMeter', mocks);
});
afterEach(() => { vi.restoreAllMocks(); vi.clearAllMocks(); vi.unstubAllGlobals(); });

it('renders the period metrics, known costs and annual activity on a single device', async () => {
  const { container } = render(<TestAnalytics />);
  expect(await screen.findByText('$1.20')).toBeTruthy();
  expect(await screen.findByText('† 2 unpriced events')).toBeTruthy();
  expect(screen.getByRole('heading', { name: 'Yearly activity' })).toBeTruthy();
  expect(screen.queryByRole('combobox', { name: 'Device scope' })).toBeNull();
  expect(container.querySelectorAll('.tm-heat-cell[data-date]')).toHaveLength(365);
  expect(mocks.devices.query).not.toHaveBeenCalled();
});

it('loads the multi-device summary and preserves the shared date and search when changing tabs', async () => {
  render(<TestAnalytics inventory={{ today: day, report, requestedAt: 1 }} />);
  expect(await screen.findByText('$2.00')).toBeTruthy();
  expect(screen.getByRole('combobox', { name: 'Device scope' }).textContent).toContain('All devices (2)');
  const range = screen.getByRole('button', { name: /Date range.*Last 30 days/ });
  fireEvent.click(range);
  fireEvent.click(await screen.findByRole('button', { name: 'Yesterday' }));
  fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'repository' } });
  fireEvent.mouseDown(within(screen.getByRole('tablist', { name: 'Analytics' })).getByRole('tab', { name: 'Sessions' }), { button: 0 });
  expect(screen.getByRole('button', { name: /Date range.*Yesterday/ })).toBeTruthy();
  expect(await screen.findByRole('heading', { name: 'Session history' })).toBeTruthy();
  await waitFor(() => expect(mocks.sessions.query).toHaveBeenLastCalledWith(expect.objectContaining({ search: 'repository' })));
});
