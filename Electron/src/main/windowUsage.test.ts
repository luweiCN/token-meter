import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';

const tempState = vi.hoisted(() => ({ home: '' }));

vi.mock('electron', () => ({ app: { getAppPath: () => '/tmp/TokenMeter.app/Contents/Resources/app' } }));
vi.mock('node:os', async (importOriginal) => {
  const actual = await importOriginal<typeof import('node:os')>();
  return { ...actual, homedir: () => tempState.home || actual.homedir() };
});

import {
  applyWindowPreference,
  emptyWindowPreferences,
  quotaRefreshCLIArgs,
  readWindowPreferences,
  saveWindowPreferences,
  windowCLIArgs
} from './windowUsage.js';

afterEach(async () => {
  if (tempState.home) {
    const dir = tempState.home;
    tempState.home = '';
    await rm(dir, { recursive: true, force: true });
  }
});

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

describe('quotaRefreshCLIArgs', () => {
  it('builds global and per-provider quota-refresh CLI arguments', () => {
    expect(quotaRefreshCLIArgs()).toEqual(['quota-refresh']);
    expect(quotaRefreshCLIArgs('antigravity')).toEqual(['quota-refresh', 'antigravity']);
    expect(() => quotaRefreshCLIArgs('--bad')).toThrow(/供应商无效/);
  });
});

describe('saveWindowPreferences concurrency', () => {
  it('serializes concurrent saves with unique temp files and preserves every update', async () => {
    tempState.home = await mkdtemp(join(tmpdir(), 'tm-win-pref-'));
    await Promise.all([
      saveWindowPreferences({ deviceAccount: { provider: 'codex', device: 'machine-a', account: '家里' } }),
      saveWindowPreferences({ deviceAccount: { provider: 'codex', device: 'machine-b', account: '公司' } }),
      saveWindowPreferences({ deviceAccount: { provider: 'antigravity', device: 'machine-c', account: '主号' } })
    ]);
    const final = await readWindowPreferences();
    expect(final.deviceAccounts).toEqual({
      codex: { 'machine-a': '家里', 'machine-b': '公司' },
      antigravity: { 'machine-c': '主号' }
    });
  });
});
