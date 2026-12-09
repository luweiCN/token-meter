// @vitest-environment jsdom

import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { beforeEach, afterEach, describe, expect, it, vi } from 'vitest';

import type { ModelUsageItem, WindowDeviceModel } from '../api.js';
import { mergeModelDevices, Models, remoteRowsForSearch } from './Models.js';

beforeEach(() => { vi.spyOn(navigator, 'language', 'get').mockReturnValue('zh-CN'); });
afterEach(() => { vi.restoreAllMocks(); vi.unstubAllGlobals(); });

const context = { range: {}, filter: {}, scope: 'all', local: false, multi: true, inventory: undefined, revision: 0 } as const;

function local(partial: Partial<ModelUsageItem> & Pick<ModelUsageItem, 'model'>): ModelUsageItem {
  return {
    displayName: partial.model,
    tokensTotal: 0,
    costUsdMicros: 0,
    costUnknownEvents: 0,
    tokenUnreportedEvents: 0,
    eventsCount: 0,
    sessionsCount: 0,
    agents: [],
    credits: [],
    firstUsedEpochMs: 0,
    lastUsedEpochMs: 0,
    ...partial
  };
}

function remote(partial: Partial<WindowDeviceModel> & Pick<WindowDeviceModel, 'model' | 'deviceId'>): WindowDeviceModel {
  return { deviceName: partial.deviceId, tokens: 0, costMicros: 0, ...partial };
}

describe('mergeModelDevices', () => {
  it('adds other devices without turning their missing sessions into zero', () => {
    const [row] = mergeModelDevices(
      [local({ model: 'gpt-5', displayName: 'GPT', tokensTotal: 100, costUsdMicros: 5, sessionsCount: 3, eventsCount: 4 })],
      [remote({ model: 'gpt-5', deviceId: 'peer', deviceName: '笔记本', tokens: 40, costMicros: 2 })]
    );
    expect(row?.tokensTotal).toBe(140);
    expect(row?.costUsdMicros).toBe(7);
    expect(row?.sessionsCount).toBe(3);
    expect(row?.devices).toEqual([
      { deviceId: 'local', deviceName: 'local', tokens: 100, costMicros: 5, sessions: 3, daily: false },
      { deviceId: 'peer', deviceName: '笔记本', tokens: 40, costMicros: 2, sessions: null, daily: false }
    ]);
  });

  it('sums repeated rows for the same device and leaves a remote-only model without session counts', () => {
    const rows = mergeModelDevices(
      [],
      [
        remote({ model: 'claude', deviceId: 'peer', tokens: 10, costMicros: 1, daily: true }),
        remote({ model: 'claude', deviceId: 'peer', tokens: 5, costMicros: 2 })
      ]
    );
    expect(rows).toHaveLength(1);
    expect(rows[0]?.eventsCount).toBeNull();
    expect(rows[0]?.sessionsCount).toBeNull();
    expect(rows[0]?.lastUsedEpochMs).toBeNull();
    expect(rows[0]?.devices).toEqual([
      { deviceId: 'peer', deviceName: 'peer', tokens: 15, costMicros: 3, sessions: null, daily: true }
    ]);
  });
});

describe('remoteRowsForSearch', () => {
  const catalog = [
    remote({ model: 'gpt-5', deviceId: 'a' }),
    remote({ model: 'claude-sonnet', deviceId: 'a' }),
    remote({ model: 'gpt-5-mini', deviceId: 'b' })
  ];

  it('keeps devices for a display-name hit and still matches a remote model id', () => {
    const matchedLocal = [local({ model: 'gpt-5', displayName: '对话模型' })];
    expect(remoteRowsForSearch(matchedLocal, catalog, '对话').map((row) => row.model)).toEqual(['gpt-5']);
    expect(remoteRowsForSearch([], catalog, 'mini').map((row) => row.model)).toEqual(['gpt-5-mini']);
    expect(remoteRowsForSearch(matchedLocal, catalog, '')).toBe(catalog);
  });
});

describe('Models page', () => {
  it('expands each device and shows the daily-data note', async () => {
    const user = userEvent.setup();
    const devices = vi.fn(async () => ({
      localDevice: 'self',
      models: [remote({ model: 'gpt-5', deviceId: 'peer', deviceName: '笔记本', tokens: 40, costMicros: 2_000_000, daily: true })],
      note: '上线前其他设备只有按天数据，已把重叠的整天计入。'
    }));
    vi.stubGlobal('tokenMeter', {
      models: {
        query: vi.fn(async () => ({
          items: [local({
            model: 'gpt-5', displayName: 'GPT', tokensTotal: 100, costUsdMicros: 1_000_000,
            sessionsCount: 3, eventsCount: 4, lastUsedEpochMs: Date.parse('2026-11-30T01:02:00Z')
          })]
        })),
        trend: vi.fn(async () => ({ buckets: [], rows: [] })),
        devices
      },
      overview: { onInvalidate: () => () => {} }
    });

    render(<Models context={context} />);

    expect(await screen.findByText('设备汇总按天统计')).toBeTruthy();
    expect(devices).toHaveBeenCalledWith({});
    await user.click(await screen.findByRole('button', { name: 'GPT' }));
    expect(screen.getByText('笔记本')).toBeTruthy();
    expect(screen.getAllByText('仅本机').length).toBeGreaterThan(1);
  });

  it('keeps the local rows when other devices cannot be read', async () => {
    vi.stubGlobal('tokenMeter', {
      models: {
        query: vi.fn(async () => ({
          items: [local({ model: 'gpt-5', displayName: 'GPT', tokensTotal: 100, sessionsCount: 3, eventsCount: 4 })]
        })),
        trend: vi.fn(async () => ({ buckets: [], rows: [] })),
        devices: vi.fn(async () => ({ localDevice: '', models: [], error: 'windows: unknown command' }))
      },
      overview: { onInvalidate: () => () => {} }
    });

    render(<Models context={context} />);

    expect((await screen.findByRole('status')).textContent).toMatch(/暂时无法读取数据/);
    expect(screen.getByRole('button', { name: 'GPT' })).toBeTruthy();
    expect(screen.queryByText('笔记本')).toBeNull();
  });
});
