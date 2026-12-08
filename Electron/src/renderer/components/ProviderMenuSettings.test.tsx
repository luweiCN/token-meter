// @vitest-environment jsdom

import { fireEvent, render, screen, within } from '@testing-library/react';
import { beforeEach, afterEach, expect, it, vi } from 'vitest';
beforeEach(() => { vi.spyOn(navigator, 'language', 'get').mockReturnValue('zh-CN'); });
afterEach(() => { vi.restoreAllMocks(); });


import { QUOTA_PROVIDERS } from '../providers.js';
import { ProviderMenuSettings } from './ProviderMenuSettings.js';

function mount(id: string) {
  const provider = QUOTA_PROVIDERS.find((item) => item.id === id);
  if (!provider?.menuWindows) throw new Error(`Missing menu windows for ${id}`);
  const apply = vi.fn();
  render(<ProviderMenuSettings provider={{ ...provider, menuWindows: provider.menuWindows }} onApply={apply} />);
  return apply;
}

it('sets visibility and changes Codex glyph windows without changing the numeric windows', () => {
  const apply = mount('codex');

  fireEvent.click(screen.getByRole('switch', { name: 'Codex 菜单栏显示' }));
  expect(apply).toHaveBeenCalledWith({ providerMenubarVisible: { codex: false } });

  const glyph = screen.getByRole('group', { name: '图形窗口' });
  fireEvent.click(within(glyph).getByRole('button', { name: '5 小时' }));
  expect(apply).toHaveBeenCalledWith({ providerGlyphWindows: { codex: ['7d'] } });
});

it('can toggle visibility for single-window Grok Build without repeating both window pickers', () => {
  const apply = mount('grok');

  fireEvent.click(screen.getByRole('switch', { name: 'Grok Build 菜单栏显示' }));
  expect(apply).toHaveBeenCalledWith({ providerMenubarVisible: { grok: false } });
  expect(screen.queryByRole('group', { name: '图形窗口' })).toBeNull();
});

it('shows Command Code’s three windows in both independent selections', () => {
  mount('command-code');
  for (const title of ['图形窗口', '数字窗口']) {
    const group = screen.getByRole('group', { name: title });
    expect(within(group).getAllByRole('button').map((button) => button.textContent)).toEqual(['5 小时', '7 天', '30 天']);
  }
});
