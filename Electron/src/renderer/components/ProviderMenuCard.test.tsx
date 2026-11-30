// @vitest-environment jsdom

import { fireEvent, render, screen } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { SettingsSnapshot } from '../api.js';
import { settingsStore } from '../stores/settingsStore.js';
import { ProviderMenuCard } from './ProviderMenuCard.js';

function snapshot(): SettingsSnapshot {
  return {
    version: 3,
    autoRefreshSeconds: 300,
    enabledAgentKinds: [],
    providerOverrides: [
      { providerId: 'codex', enabled: true },
      { providerId: 'claude-code', enabled: true },
      { providerId: 'zhipu', enabled: true }
    ],
    quotaUsedThresholdPercent: 0,
    codexResetAutoRedeemEnabled: false,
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
    }
  };
}

describe('ProviderMenuCard', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
    window.tokenMeter = {
      settings: {
        get: vi.fn(async () => snapshot()),
        update: vi.fn(async () => ({ requestedVersion: 4, status: 'pending' as const }))
      }
    } as unknown as typeof window.tokenMeter;
  });

  async function mount() {
    (window.tokenMeter.settings.get as ReturnType<typeof vi.fn>).mockResolvedValue(snapshot());
    await settingsStore.load();
    return render(<ProviderMenuCard />);
  }

  it('patches Codex visibility and glyph windows', async () => {
    const spy = vi.spyOn(settingsStore, 'applyPatch').mockResolvedValue({ requestedVersion: 4, status: 'pending' });
    await mount();

    fireEvent.click(screen.getByRole('button', { name: 'Codex 菜单栏显示' }));
    expect(spy).toHaveBeenCalledWith(expect.objectContaining({ providerMenubarVisible: { codex: false } }));

    const codexRow = screen.getByRole('button', { name: 'Codex 菜单栏显示' }).closest('tr');
    const shortButton = Array.from(codexRow?.querySelectorAll('.seg.mini')[0]?.querySelectorAll('button') ?? [])
      .find((button) => button.textContent === '5h');
    expect(shortButton).toBeTruthy();
    fireEvent.click(shortButton as HTMLButtonElement);
    expect(spy).toHaveBeenCalledWith(expect.objectContaining({ providerGlyphWindows: { codex: ['7d'] } }));
  });

  it('includes Grok Build as a single 7d window row', async () => {
    const spy = vi.spyOn(settingsStore, 'applyPatch').mockResolvedValue({ requestedVersion: 4, status: 'pending' });
    await mount();

    fireEvent.click(screen.getByRole('button', { name: 'Grok Build 菜单栏显示' }));
    expect(spy).toHaveBeenCalledWith(expect.objectContaining({ providerMenubarVisible: { grok: false } }));
    const labels = Array.from(
      screen.getByRole('button', { name: 'Grok Build 菜单栏显示' }).closest('tr')?.querySelectorAll('.seg.mini')[0]?.querySelectorAll('button') ?? []
    ).map((button) => button.textContent);
    expect(labels).toEqual(['7d']);
  });

  it('includes Command Code with 5h, 7d, and 30d windows', async () => {
    const spy = vi.spyOn(settingsStore, 'applyPatch').mockResolvedValue({ requestedVersion: 4, status: 'pending' });
    await mount();

    fireEvent.click(screen.getByRole('button', { name: 'Command Code 菜单栏显示' }));
    expect(spy).toHaveBeenCalledWith(expect.objectContaining({ providerMenubarVisible: { 'command-code': false } }));
    const labels = Array.from(
      screen.getByRole('button', { name: 'Command Code 菜单栏显示' }).closest('tr')?.querySelectorAll('.seg.mini')[0]?.querySelectorAll('button') ?? []
    ).map((button) => button.textContent);
    expect(labels).toEqual(['5h', '7d', '30d']);
  });
});
