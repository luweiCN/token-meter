// @vitest-environment jsdom

import { render, screen } from '@testing-library/react';
import { beforeEach, afterEach, describe, expect, it, vi } from 'vitest';
beforeEach(() => { vi.spyOn(navigator, 'language', 'get').mockReturnValue('zh-CN'); });
afterEach(() => { vi.restoreAllMocks(); });


import { MenubarPreviewBar, PREVIEW_PROVIDERS, type MenubarPreviewState } from './MenubarPreview.js';

const base: MenubarPreviewState = {
  style: 'rings',
  showName: true,
  showGlyph: true,
  showNumber: true,
  usage: 'tok',
  windowOrder: 'longFirst',
  showPeakBadge: false,
  peakBadgeStyle: 'dotWord',
  providers: PREVIEW_PROVIDERS.map((p) => ({
    id: p.id,
    visible: p.id !== 'omp',
    glyphWindow: 'both' as const,
    numberWindow: 'both' as const
  }))
};

function onlyProviders(...ids: string[]): MenubarPreviewState['providers'] {
  return base.providers.map((p) => ({ ...p, visible: ids.includes(p.id) }));
}

describe('MenubarPreviewBar', () => {
  it('keeps the Claude prepaid pin inline or names it in a compact style', () => {
    const state = { ...base, pinnedBalance: { demoId: 'claude', name: '工作' } };
    const { rerender } = render(<MenubarPreviewBar mode="dark" state={state} />);
    expect(screen.getByText('$18.50')).toBeTruthy();
    rerender(<MenubarPreviewBar mode="light" state={{ ...state, style: 'grid' }} />);
    expect(screen.getByText('工作 $18.50')).toBeTruthy();
    rerender(<MenubarPreviewBar mode="dark" state={base} />);
    expect(screen.queryByText(/US\$18\.50/)).toBeNull();
    rerender(<MenubarPreviewBar mode="dark" state={{ ...base, pinnedBalance: { demoId: 'codex', name: 'GPT' } }} />);
    expect(screen.queryByText(/积分/)).toBeNull();
  });

  it('renders one cell per visible provider plus the usage tail for rings', () => {
    const { container } = render(<MenubarPreviewBar mode="dark" state={base} />);
    // 7 家可见（CC/CX/AGY/智谱/Go/Command/Grok，OMP 恒藏）+ 今日尾巴 = 8 个 cell
    expect(container.querySelectorAll('.mbcell').length).toBe(8);
    expect(container.querySelectorAll('svg').length).toBeGreaterThan(0);
    expect(screen.getByText('214.8M')).toBeTruthy();
  });

  it('renders the peak badge preview only when enabled, in the chosen style', () => {
    const hidden = render(<MenubarPreviewBar mode="dark" state={base} />);
    expect(hidden.container.querySelector('.mbpeak-dot, .mbpeak-pill')).toBeNull();

    const pill = render(
      <MenubarPreviewBar mode="dark" state={{ ...base, showPeakBadge: true, peakBadgeStyle: 'pill' }} />
    );
    expect(pill.container.querySelector('.mbpeak-pill')?.textContent).toBe('峰');
  });

  it('digits style renders no glyph and honors window order', () => {
    const longFirst = render(<MenubarPreviewBar mode="dark" state={{ ...base, style: 'digits' }} />);
    expect(longFirst.container.querySelector('.mb-vbars, .mb-dots, .mb-caps, svg')).toBeNull();
    // CC 5h=62 / 7d=41：longFirst → 41 在前
    const ccLong = longFirst.container.querySelectorAll('.mbcell')[0];
    expect(ccLong.textContent).toContain('41·62');

    const shortFirst = render(
      <MenubarPreviewBar mode="dark" state={{ ...base, style: 'digits', windowOrder: 'shortFirst' }} />
    );
    const ccShort = shortFirst.container.querySelectorAll('.mbcell')[0];
    expect(ccShort.textContent).toContain('62·41');
  });

  it('sentinel collapses to a single logo when all healthy and reports the worst family otherwise', () => {
    const quiet = render(
      <MenubarPreviewBar mode="dark" state={{ ...base, style: 'sentinel', usage: 'off', providers: onlyProviders('claude') }} />
    );
    expect(quiet.container.querySelectorAll('.mb-logo').length).toBe(1);
    expect(quiet.container.querySelector('.pct')).toBeNull();

    const alerting = render(
      <MenubarPreviewBar mode="dark" state={{ ...base, style: 'sentinel', usage: 'off', providers: onlyProviders('claude', 'zhipu') }} />
    );
    // 智谱 5h 剩 8（红）是最险家
    expect(alerting.container.textContent).toContain('智谱');
    expect(alerting.container.textContent).toContain('8');
  });

  it('keeps last-known quota visuals unchanged instead of previewing a stale state', () => {
    const digits = render(
      <MenubarPreviewBar
        mode="dark"
        state={{ ...base, style: 'digits', usage: 'off', providers: onlyProviders('omp') }}
      />
    );
    expect(digits.container.textContent).toContain('30·71');
    expect(digits.container.textContent).not.toContain('—');

    const sentinel = render(
      <MenubarPreviewBar
        mode="dark"
        state={{ ...base, style: 'sentinel', usage: 'off', providers: onlyProviders('omp') }}
      />
    );
    expect(sentinel.container.textContent).not.toContain('12m');
  });

  it('renders cost tail and the hidden-all placeholder', () => {
    const { container } = render(
      <MenubarPreviewBar
        mode="light"
        state={{ ...base, usage: 'cost', providers: base.providers.map((p) => ({ ...p, visible: false })) }}
      />
    );
    expect(container.textContent).toContain('$196.44');

    const empty = render(
      <MenubarPreviewBar
        mode="light"
        state={{ ...base, usage: 'off', providers: base.providers.map((p) => ({ ...p, visible: false })) }}
      />
    );
    expect(empty.container.textContent).toContain('全部隐藏');
  });

  it('per-provider number window narrows digits to the chosen window', () => {
    const { container } = render(
      <MenubarPreviewBar
        mode="dark"
        state={{
          ...base,
          style: 'digits',
          providers: base.providers.map((p) => (p.id === 'claude' ? { ...p, numberWindow: 'short' as const } : p))
        }}
      />
    );
    const cc = container.querySelectorAll('.mbcell')[0];
    expect(cc.textContent).toContain('62');
    expect(cc.textContent).not.toContain('41');
  });
});
