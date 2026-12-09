import { useAnimatedNumber } from '../hooks/useAnimatedNumber.js';

export function AnimatedMetric({ value, format, className }: {
  value?: number;
  format: (value: number) => string;
  className?: string;
}) {
  const display = useAnimatedNumber(value);
  return <span className={className}>{display === undefined ? '—' : format(display)}</span>;
}
