// @vitest-environment jsdom

import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { SettingsSnapshot } from '../api.js';
import { settingsStore } from '../stores/settingsStore.js';
import { MenubarAppearance, elementLocks, previewStateFromSettings, stylePatch } from './MenubarAppearance.js';

function snapshotWith(partial?: Partial<SettingsSnapshot['menubarAppearance']>): SettingsSnapshot {
  return {
    version: 3,
    autoRefreshSeconds: 300,
    enabledAgentKinds: [],
    providerOverrides: [
      { providerId: 'codex', enabled: true, showPlanInPopover: null },
      { providerId: 'claude-code', enabled: true, showPlanInPopover: null },
      { providerId: 'zhipu', enabled: true, showPlanInPopover: null }
    ],
    quotaUsedThresholdPercent: 0,
    codexResetAutoRedeemEnabled: false,
    appLanguage: 'zh-CN',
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
      peakBadgeStyle: 'dotWord',
      ...partial
    }
  };
}

describe('MenubarAppearance', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
    window.tokenMeter = {
      settings: {
        get: vi.fn(async () => snapshotWith()),
        update: vi.fn(async () => ({ requestedVersion: 4, status: 'pending' as const }))
      }
    } as unknown as typeof window.tokenMeter;
  });

  async function mount(partial?: Partial<SettingsSnapshot['menubarAppearance']>) {
    (window.tokenMeter.settings.get as ReturnType<typeof vi.fn>).mockResolvedValue(snapshotWith(partial));
    await settingsStore.load();
    return render(<MenubarAppearance />);
  }

  it('gallery click applies style patch with side effects', async () => {
    await mount();
    const update = window.tokenMeter.settings.update as ReturnType<typeof vi.fn>;

    fireEvent.click(screen.getByText('样式', { selector: 'summary' }));
    fireEvent.click(screen.getByRole('button', { name: /纯数字/ }));
    await waitFor(() => expect(update).toHaveBeenCalledWith(
      expect.objectContaining({ menubarStyle: 'digits', menubarShowGlyph: false }),
      3
    ));

    await waitFor(() => expect(document.querySelector('fieldset')?.disabled).toBe(false));
    fireEvent.click(screen.getByRole('button', { name: /双层堆叠/ }));
    await waitFor(() => expect(update).toHaveBeenCalledWith(
      expect.objectContaining({ menubarStyle: 'deck2', menubarShowNumber: true, menubarShowGlyph: false }),
      3
    ));
  });

  it('locks element switches per style', async () => {
    await mount({ style: 'tagnum' });
    // 数字支：图形与数字锁死
    expect((screen.getByRole('switch', { name: '图形' }) as HTMLButtonElement).disabled).toBe(true);
    expect((screen.getByRole('switch', { name: '剩余百分比数字' }) as HTMLButtonElement).disabled).toBe(true);
    expect((screen.getByRole('switch', { name: '品牌短名' }) as HTMLButtonElement).disabled).toBe(false);
  });

  it('can enable the peak-hours panel while the menu bar badge is hidden', async () => {
    await mount({ showPeakBadge: false, showPeakSection: false });
    const update = window.tokenMeter.settings.update as ReturnType<typeof vi.fn>;

    const section = screen.getByRole('switch', { name: '在菜单栏弹窗中显示峰谷时段' });
    expect(section.getAttribute('aria-checked')).toBe('false');
    fireEvent.click(section);
    await waitFor(() => expect(update).toHaveBeenCalledWith({ menubarShowPeakSection: true }, 3));
    expect(screen.getByRole('switch', { name: '在顶部菜单栏显示峰/谷标识' }).getAttribute('aria-checked'))
      .toBe('false');
  });

  it('disables the last remaining element switch', async () => {
    await mount({ showName: false, showGlyph: true, showNumber: false });
    // 只剩图形开着 → 图形开关禁用（至少保一）
    expect((screen.getByRole('switch', { name: '图形' }) as HTMLButtonElement).disabled).toBe(true);
    expect(screen.getByText('至少保留一个元素')).toBeTruthy();
  });

  it('window order segment patches menubarWindowOrder', async () => {
    const spy = vi
      .spyOn(settingsStore, 'applyPatch')
      .mockResolvedValue({ requestedVersion: 4, status: 'pending' });
    await mount();

    fireEvent.click(screen.getByRole('button', { name: '5 小时在前' }));
    expect(spy).toHaveBeenCalledWith(expect.objectContaining({ menubarWindowOrder: 'shortFirst' }));
  });

  it('toggles per-provider visibility and window selections inline beneath the preview', async () => {
    await mount();
    const update = window.tokenMeter.settings.update as ReturnType<typeof vi.fn>;

    fireEvent.click(screen.getByRole('switch', { name: 'Codex 菜单栏显示' }));
    await waitFor(() => expect(update).toHaveBeenCalledWith({ providerMenubarVisible: { codex: false } }, 3));

    await waitFor(() => expect(document.querySelector('fieldset')?.disabled).toBe(false));
    const glyphGroup = screen.getByRole('group', { name: 'Codex 图形窗口' });
    fireEvent.click(glyphGroup.querySelector('button')!);
    await waitFor(() => expect(update).toHaveBeenCalledWith({ providerGlyphWindows: { codex: ['7d'] } }, 3));
  });

  it('links Antigravity visibility and windows into the live menubar preview', () => {
    const snap = snapshotWith();
    snap.providerOverrides.push({
      providerId: 'antigravity',
      showPlanInPopover: null,
      enabled: true,
      showInMenuBar: false,
      menubarGlyphWindows: ['5h'],
      menubarNumberWindows: ['7d']
    });
    const state = previewStateFromSettings(snap);
    const agy = state.providers.find((item) => item.id === 'antigravity');
    expect(agy).toEqual(expect.objectContaining({
      id: 'antigravity',
      visible: false,
      glyphWindows: ['5h'],
      numberWindows: ['7d']
    }));
  });

  it('shows the default popover plan toggle and reloads the separate per-provider preference after saving', async () => {
    let snapshot = snapshotWith();
    const get = vi.mocked(window.tokenMeter.settings.get).mockImplementation(async () => snapshot);
    const update = vi.mocked(window.tokenMeter.settings.update).mockImplementation(async (patch) => {
      snapshot = {
        ...snapshot, version: 4,
        providerOverrides: snapshot.providerOverrides.map((provider) => ({
          ...provider, showPlanInPopover: patch.providerShowPlanInPopover?.[provider.providerId] ?? provider.showPlanInPopover,
        })),
      };
      return { requestedVersion: 4, status: 'applied' };
    });
    await settingsStore.load();
    render(<MenubarAppearance />);
    const codex = screen.getByRole('switch', { name: 'Codex 弹窗方案' });
    expect(codex.getAttribute('aria-checked')).toBe('true');
    fireEvent.click(codex);
    await waitFor(() => expect(codex.getAttribute('aria-checked')).toBe('false'));
    expect(update).toHaveBeenCalledWith({ providerShowPlanInPopover: { codex: false } }, 3);
    expect(screen.getByRole('switch', { name: 'Claude Code 弹窗方案' }).getAttribute('aria-checked')).toBe('true');
    expect(get).toHaveBeenCalledTimes(2);
  });
});

describe('stylePatch / elementLocks（spec §3 表）', () => {
  it('encodes gallery side effects', () => {
    expect(stylePatch('digits', { showName: true, showNumber: true })).toEqual({
      menubarStyle: 'digits',
      menubarShowGlyph: false
    });
    expect(stylePatch('monogram', { showName: false, showNumber: true })).toEqual({
      menubarStyle: 'monogram',
      menubarShowName: true,
      menubarShowGlyph: false
    });
    expect(stylePatch('ringdeck', { showName: true, showNumber: false })).toEqual({
      menubarStyle: 'ringdeck',
      menubarShowNumber: true,
      menubarShowGlyph: true
    });
    expect(stylePatch('grid', { showName: true, showNumber: true })).toEqual({
      menubarStyle: 'grid',
      menubarShowGlyph: true
    });
    // 名称与数字全关时切普通样式 → 图形兜底开
    expect(stylePatch('vbars', { showName: false, showNumber: false })).toEqual({
      menubarStyle: 'vbars',
      menubarShowGlyph: true
    });
    expect(stylePatch('rings', { showName: true, showNumber: true })).toEqual({ menubarStyle: 'rings' });
  });

  it('encodes element locks', () => {
    expect(elementLocks('digits')).toEqual({ glyph: true });
    expect(elementLocks('monogram')).toEqual({ name: true, glyph: true });
    expect(elementLocks('deck2')).toEqual({ glyph: true, pct: true });
    expect(elementLocks('barsdeck')).toEqual({ glyph: true, pct: true });
    expect(elementLocks('sentinel')).toEqual({ glyph: true });
    expect(elementLocks('rings')).toEqual({});
  });
});
