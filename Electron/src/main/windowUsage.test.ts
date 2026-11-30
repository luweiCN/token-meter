import { describe, expect, it, vi } from 'vitest';

vi.mock('electron', () => ({ app: { getAppPath: () => '/tmp/TokenMeter.app/Contents/Resources/app' } }));

import { applyWindowPreference, emptyWindowPreferences, windowCLIArgs } from './windowUsage.js';

describe('windowCLIArgs', () => {
  it('sends instants and never turns a search into an exact model', () => {
    const from = Date.parse('2026-11-30T04:00:00.000Z');
    expect(windowCLIArgs({ fromEpochMs: from, model: 'gpt' }, false)).toEqual([
      'windows', '--json', '--from', '2026-11-30T04:00:00.000Z'
    ]);
    expect(windowCLIArgs({ model: 'gpt', provider: 'codex', device: 'local' }, true)).toEqual([
      'windows', '--json', '--device', 'local', '--model', 'gpt', '--provider', 'codex'
    ]);
  });

  it('rejects a device id that is not this machine or a peer key', () => {
    expect(() => windowCLIArgs({ device: 'laptop' }, false)).toThrow(/设备 ID 无效/);
  });
});

describe('applyWindowPreference', () => {
  it('stores a machine account and drops it when cleared', () => {
    const saved = applyWindowPreference(emptyWindowPreferences(), {
      deviceAccount: { provider: 'codex', device: 'machine-a', account: '家里' }
    });
    expect(saved.deviceAccounts).toEqual({ codex: { 'machine-a': '家里' } });
    const cleared = applyWindowPreference(saved, {
      deviceAccount: { provider: 'codex', device: 'machine-a', account: '  ' }
    });
    expect(cleared.deviceAccounts).toEqual({});
  });

  it('rejects a negative credit rate and removes a zero rate', () => {
    const saved = applyWindowPreference(emptyWindowPreferences(), {
      creditUsdPerPoint: { provider: 'codex', account: '家里', usd: 0.02 }
    });
    expect(saved.creditUsdPerPoint).toEqual({ codex: { 家里: 0.02 } });
    expect(applyWindowPreference(saved, {
      creditUsdPerPoint: { provider: 'codex', account: '家里', usd: 0 }
    }).creditUsdPerPoint).toEqual({});
    expect(() => applyWindowPreference(saved, {
      creditUsdPerPoint: { provider: 'codex', account: '家里', usd: -1 }
    })).toThrow(/积分汇率无效/);
  });
});
