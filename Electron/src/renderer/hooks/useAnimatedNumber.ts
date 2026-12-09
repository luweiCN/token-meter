import { useEffect, useRef, useState } from 'react';
import { numberDuration, reducedMotion } from '../lib/motion.js';

function easeOutCubic(t: number): number {
  return 1 - Math.pow(1 - t, 3);
}

// 试算结果暂缺时隐藏数值，拿到下一份结果后从上次显示的位置继续插值。
export function useAnimatedNumber(value: number, durationMs?: number): number;
export function useAnimatedNumber(value: number | undefined, durationMs?: number): number | undefined;
export function useAnimatedNumber(value: number | undefined, durationMs = numberDuration): number | undefined {
  const [display, setDisplay] = useState(value);
  const displayRef = useRef(value);
  const rafRef = useRef<number | undefined>(undefined);

  useEffect(() => {
    if (value === undefined) return;
    const from = displayRef.current;
    if (from === undefined || reducedMotion() || durationMs <= 0) {
      displayRef.current = value;
      setDisplay(value);
      return;
    }

    const delta = value - from;
    if (delta === 0) return;

    let start: number | undefined;
    const tick = (now: number) => {
      start ??= now;
      const t = reducedMotion() ? 1 : Math.max(0, Math.min(1, (now - start) / durationMs));
      const next = from + delta * easeOutCubic(t);
      displayRef.current = next;
      setDisplay(next);
      if (t < 1) {
        rafRef.current = requestAnimationFrame(tick);
      }
    };
    rafRef.current = requestAnimationFrame(tick);

    return () => {
      if (rafRef.current !== undefined) cancelAnimationFrame(rafRef.current);
    };
  }, [value, durationMs]);

  return value === undefined ? undefined : display ?? value;
}
