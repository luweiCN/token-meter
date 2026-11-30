// @vitest-environment jsdom

import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, expect, it, vi } from 'vitest';

import type { WindowReport } from '../api.js';
import { Providers } from './Providers.js';

afterEach(() => {
  vi.unstubAllGlobals();
});

it('estimates one provider window in money and hides the internal meters', async () => {
  const user = userEvent.setup();
  const report: WindowReport = {
    localDevice: 'local',
    models: [{ model: 'gpt-5.4', deviceId: 'machine-a', deviceName: 'Mac Studio', tokens: 100, costMicros: 1, provider: 'codex' }],
    prices: [{ model: 'gpt-5.4', inputPerMTok: 2, outputPerMTok: 8, cacheReadPerMTok: 0.5 }],
    accounts: [],
    groups: [{
      provider: 'codex',
      label: 'person@example.com',
      hash: 'h1',
      devices: [{ id: 'machine-a', name: 'Mac Studio' }],
      tokens: 100,
      costMicros: 1_000_000,
      inputTokens: 50,
      outputTokens: 30,
      cacheReadTokens: 20,
      balances: [{ label: '余额', amount: '17595.84' }],
      windows: [
        {
          id: '7d',
          label: '7d',
          timeProgress: 27,
          officialUsed: 64,
          tokens: 0,
          costMicros: 0,
          worthMedianMicros: 20_000_000,
          worthMeanMicros: 22_000_000,
          worthSlices: 4
        },
        { id: '5h', label: '5小时', timeProgress: 80, officialUsed: 10, tokens: 0, costMicros: 0 }
      ]
    }]
  };
  const savePreferences = vi.fn(async () => ({ deviceAccounts: { codex: { 'machine-a': '家里' } }, creditUsdPerPoint: {} }));
  vi.stubGlobal('tokenMeter', {
    windows: {
      report: vi.fn(async () => report),
      preferences: vi.fn(async () => ({ deviceAccounts: {}, creditUsdPerPoint: {} })),
      savePreferences
    },
    credentials: { state: vi.fn(async () => false) },
    opencodeGo: { status: vi.fn(async () => ({ configured: false })) }
  });

  render(<Providers />);
  const provider = await screen.findByRole('region', { name: 'Codex 用量估算' });
  expect(within(provider).getByLabelText('7d').querySelector('.v')?.textContent).toBe('$20.00');
  expect(within(provider).getByLabelText('7d').textContent).toContain('平均 $22.00');
  expect(provider.textContent).toContain('5小时还估不出');
  expect(provider.textContent).toContain('17595.84');
  expect(provider.textContent).not.toMatch(/时间进度|官方已用|这段用量|整窗预估|剩余预估|开头没记到|64%|27%/);
  const estimate = within(provider).getByRole('table', { name: '用量估算' });
  expect(within(estimate).getByText('5.71M')).toBeTruthy();

  const account = within(provider).getByRole('textbox', { name: 'Mac Studio 的登录账号' });
  await user.type(account, '家里');
  await user.tab();
  await waitFor(() => {
    expect(savePreferences).toHaveBeenCalledWith({
      deviceAccount: { provider: 'codex', device: 'machine-a', account: '家里' }
    });
  });
});
