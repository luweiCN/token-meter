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
