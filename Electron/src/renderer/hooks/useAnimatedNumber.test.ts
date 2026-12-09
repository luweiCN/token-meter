// @vitest-environment jsdom

import { renderHook, waitFor } from '@testing-library/react';
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { useAnimatedNumber } from './useAnimatedNumber.js';

describe('useAnimatedNumber', () => {
  // 用可控的帧时钟验证过渡，不依赖 Vitest 并发时的渲染速度。
  let clock = 0;
  beforeEach(() => {
    clock = 0;
    vi.stubGlobal('requestAnimationFrame', (cb: FrameRequestCallback) => {
      clock += 1000;
      cb(clock);
      return 1;
    });
    vi.stubGlobal('cancelAnimationFrame', () => {});
  });
  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it('shows the initial value immediately on mount, without animating up from zero', () => {
    const { result } = renderHook(() => useAnimatedNumber(1000));
    expect(result.current).toBe(1000);
  });

  it('animates toward a new value and settles exactly on it', async () => {
    const { result, rerender } = renderHook(({ value }) => useAnimatedNumber(value, 30), {
      initialProps: { value: 1000 }
    });

    rerender({ value: 2000 });

    await waitFor(() => {
      expect(result.current).toBe(2000);
    });
  });

  it('re-targets smoothly from wherever it currently is if the value changes again mid-animation', async () => {
    const { result, rerender } = renderHook(({ value }) => useAnimatedNumber(value, 100), {
      initialProps: { value: 0 }
    });

    rerender({ value: 1000 });
    rerender({ value: 500 });

    await waitFor(() => {
      expect(result.current).toBe(500);
    });
  });

  it('hides an unavailable value and settles on the next estimate', () => {
    const { result, rerender } = renderHook(({ value }: { value?: number }) => useAnimatedNumber(value), {
      initialProps: { value: 1000 } as { value?: number },
    });
    rerender({ value: undefined });
    expect(result.current).toBeUndefined();
    rerender({ value: 2000 });
    expect(result.current).toBe(2000);
  });
});
