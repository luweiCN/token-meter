import { describe, expect, it } from 'vitest';
import { compareQuotaRounds } from './quotaComparison.js';

const segments = (costMicros: number) => [
  { from: 10, to: 15, costMicros },
  { from: 15, to: 20, costMicros },
];
const time = '2026-12-09T12:00:00Z';
const consecutiveSegments = (costs: number[], offset: number) => costs.map((costMicros, index) => ({
  from: offset + index * 5,
  to: offset + (index + 1) * 5,
  costMicros,
}));

describe('quota round comparison', () => {
  it('preserves the exact-match result for aligned segments and caps history at four rounds', () => {
    const result = compareQuotaRounds({
      current: { readings: [], samples: segments(900_000) },
      previous: { readings: [], samples: segments(1_000_000) },
      earlier: [1_000_000, 1_000_000, 1_000_000, 100_000_000]
        .map((cost) => ({ from: time, through: time, samples: segments(cost) })),
    });
    expect(result).toMatchObject({ referenceRounds: 4, status: 'shrink',
      currentFullMicros: 18_000_000, referenceFullMicros: 20_000_000 });
    expect(result.deltaPercent).toBeCloseTo(-10);
  });

  it.each([
    [0.8, 'shrink', -15.301801],
    [1, 'stable', 5.872749],
    [1.2, 'increase', 27.047298],
  ] as const)('weights offset segments correctly for a current cost multiplier of %s', (multiplier, status, delta) => {
    const result = compareQuotaRounds({
      current: { readings: [], samples: consecutiveSegments([1, 2, 4].map((cost) => cost * multiplier * 1_000_000), 0) },
      previous: { readings: [], samples: consecutiveSegments([2_000_000, 1_000_000, 4_000_000], 0.41746) },
      earlier: [{ from: time, through: time, samples: consecutiveSegments([2_000_000, 2_000_000, 3_000_000], 1.25) }],
    });
    expect(result).toMatchObject({ status, referenceRounds: 2 });
    expect(result.currentFullMicros).toBeCloseTo(48_260_486.357471 * multiplier);
    expect(result.referenceFullMicros).toBeCloseTo(45_583_482.962252);
    expect(result.deltaPercent).toBeCloseTo(delta, 5);
  });

  it('ignores a round with 9.5 percentage points of priced overlap', () => {
    const result = compareQuotaRounds({
      current: { readings: [], samples: segments(1_000_000) },
      previous: { readings: [], samples: segments(1_000_000) },
      earlier: [{ from: time, through: time, samples: consecutiveSegments([2_000_000, 2_000_000], 10.5) }],
    });
    expect(result).toMatchObject({ status: 'pending', referenceRounds: 1, deltaPercent: null });
  });

  it('uses the same progress and skips incomplete, excluded, and unknown-cost samples', () => {
    const result = compareQuotaRounds({
      current: { readings: [], samples: segments(1_020_000) },
      previous: { readings: [], samples: segments(1_000_000) },
      earlier: [
        { from: time, through: time, samples: segments(1_000_000) },
        { from: time, through: time, samples: [
          { from: 10, to: 15, costMicros: 999_999_999, costExcluded: true },
          { from: 15, to: 20 },
          { from: 15, to: 19, costMicros: 10_000 },
          { from: 25, to: 30, costMicros: 10_000 },
        ] },
      ],
    });
    expect(result).toMatchObject({ referenceRounds: 2, status: 'stable' });
    expect(result.deltaPercent).toBeCloseTo(2);
  });

  it.each([
    [900_100, 'stable'],
    [1_099_900, 'stable'],
    [1_100_000, 'increase'],
    [1_121_000, 'increase'],
  ] as const)('classifies a comparable round cost of %i as %s', (cost, status) => {
    const result = compareQuotaRounds({
      current: { readings: [], samples: segments(cost) },
      previous: { readings: [], samples: segments(1_000_000) },
      earlier: [{ from: time, through: time, samples: segments(1_000_000) }],
    });
    expect(result).toMatchObject({ referenceRounds: 2, status });
  });

  it('does not count zero-cost historical rounds, even alongside a positive reference', () => {
    expect(compareQuotaRounds(undefined).status).toBe('pending');
    const current = { readings: [], samples: segments(1_000_000) };
    const previous = { readings: [], samples: segments(0) };
    const earlier = [{ from: time, through: time, samples: segments(0) }];
    expect(compareQuotaRounds({ current, previous, earlier })).toMatchObject({ status: 'pending', referenceRounds: 0, deltaPercent: null });
    expect(compareQuotaRounds({ current, previous, earlier: [...earlier, { from: time, through: time, samples: segments(1_000_000) }] }))
      .toMatchObject({ status: 'pending', referenceRounds: 1, deltaPercent: null });
  });
});
