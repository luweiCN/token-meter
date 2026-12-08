// @vitest-environment jsdom

import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import type { DeviceReport } from '../api.js';
import { Devices } from './Devices.js';

beforeEach(() => { vi.spyOn(window.navigator, 'language', 'get').mockReturnValue('en-US'); });
afterEach(() => { vi.restoreAllMocks(); vi.unstubAllGlobals(); });

it('shows period totals, direct contact, stale sources and contribution without duplicate tables', async () => {
  const now = Math.floor(Date.now() / 1_000);
  const report: DeviceReport = {
    tokens: 3_000_000, unknownTokens: 0, costMicros: 10_000_000, unknownCost: 3,
    devices: [
      { id: 'a', name: 'Mac', local: true, os: 'darwin', tokens: 2_000_000, unknownTokens: 0, observed: now },
      { id: 'b', name: 'Lab', local: false, os: 'freebsd', tokens: 1_000_000, unknownTokens: 0, observed: now - 850, partialSources: 2 },
    ],
    agents: [{ agent: 'codex', model: 'gpt-5', input: 1, output: 1, cacheRead: 0, cacheWrite: 0, costMicros: 0, unknownCost: 0, unknownTokens: 0 }],
    quotas: [{ provider: 'codex', account: 'Lab', observedAt: '2026-01-01T00:00:00Z' }],
  };
  const query = vi.fn(async () => report);
  const list = vi.fn(async () => [{ id: 'b', name: 'Lab', role: 'peer', lastSync: now - 70 }]);
  vi.stubGlobal('tokenMeter', { devices: { query }, pairing: { list, onUpdate: () => () => {} } });
  render(<Devices />);
  expect(await screen.findByText('$10.00')).toBeTruthy();
  expect(screen.getByText('† 3 unpriced events')).toBeTruthy();
  expect(screen.getByText('macOS · Collected locally')).toBeTruthy();
  const row = screen.getByRole('heading', { name: 'Lab' }).closest('li');
  if (!row) throw new Error('Missing device row');
  expect(within(row).getByText('Stale data')).toBeTruthy();
  expect(within(row).getByText('freebsd · Two-way sync')).toBeTruthy();
  expect(within(row).getByText('2 sources have not updated')).toBeTruthy();
  const iso = (sec: number) => new Date(sec * 1_000).toISOString();
  expect(within(row).getAllByRole('time').map((time) => time.getAttribute('datetime'))).toEqual([iso(now - 70), iso(now - 850)]);
  expect(screen.queryByRole('table')).toBeNull();
  fireEvent.mouseDown(screen.getByRole('tab', { name: 'All time' }), { button: 0 });
  await waitFor(() => expect(query).toHaveBeenLastCalledWith('', ''));
});

it('separates viewers from usage devices while keeping contributors and two-way peers in the usage tab', async () => {
  const now = Math.floor(Date.now() / 1_000);
  const report: DeviceReport = {
    tokens: 35_000, unknownTokens: 0, costMicros: 1_000, unknownCost: 0, agents: [], quotas: [],
    devices: [
      { id: 'mac', name: 'Mac', local: true, os: 'darwin', tokens: 30_000, unknownTokens: 0, observed: now },
      { id: 'phone', name: 'iPhone', local: false, os: 'ios', tokens: 0, unknownTokens: 0, observed: now },
      { id: 'viewer-with-usage', name: 'Workstation', local: false, os: 'linux', tokens: 5_000, unknownTokens: 0, observed: now },
      { id: 'viewer-with-events', name: 'Laptop', local: false, os: 'linux', tokens: 0, unknownTokens: 0, events: 2, observed: now },
    ],
  };
  const peers = [
    { id: 'phone', name: 'iPhone', role: 'viewer', lastSync: now - 70 },
    { id: 'tablet', name: 'iPad', role: 'viewer' },
    { id: 'lab', name: 'Lab', role: 'peer' },
    { id: 'viewer-with-usage', name: 'Workstation', role: 'viewer' },
    { id: 'viewer-with-events', name: 'Laptop', role: 'viewer' },
  ];
  vi.stubGlobal('tokenMeter', {
    devices: { query: async () => report },
    pairing: { list: async () => peers, onUpdate: () => () => {} },
  });
  render(<Devices />);
  expect(await screen.findByText('3 usage devices · 2 read-only devices')).toBeTruthy();
  const usageTab = screen.getByRole('tab', { name: 'Usage devices (4)' });
  expect(usageTab.getAttribute('aria-selected')).toBe('true');
  expect(screen.getByRole('heading', { name: 'Lab' })).toBeTruthy();
  expect(screen.getByRole('heading', { name: 'Workstation' })).toBeTruthy();
  expect(screen.getByRole('heading', { name: 'Laptop' })).toBeTruthy();
  expect(screen.queryByRole('heading', { name: 'iPhone' })).toBeNull();
  fireEvent.mouseDown(screen.getByRole('tab', { name: 'Read-only devices (2)' }), { button: 0 });
  const panel = within(screen.getByRole('tabpanel', { name: 'Read-only devices (2)' }));
  expect(panel.getByRole('heading', { name: 'iPad' })).toBeTruthy();
  expect(panel.getByText('iOS')).toBeTruthy();
  expect(panel.queryByText('Usage contribution')).toBeNull();
  expect(panel.queryByText('Spend')).toBeNull();
  const phone = within(panel.getByRole('heading', { name: 'iPhone' }).closest('li')!);
  expect(phone.getByRole('time').getAttribute('datetime')).toBe(new Date((now - 70) * 1_000).toISOString());
  fireEvent.click(phone.getByRole('button', { name: 'Manage pairing' }));
  expect(await within(screen.getByRole('dialog')).findByText('iPhone')).toBeTruthy();
});
