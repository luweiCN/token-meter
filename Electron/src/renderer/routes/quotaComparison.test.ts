import { describe, expect, it } from 'vitest';
import { compareQuotaRounds } from './quotaComparison.js';

const segments = (costMicros: number) => [
  { from: 10, to: 15, costMicros },
  { from: 15, to: 20, costMicros },
];
const time = '2026-12-09T12:00:00Z';

describe('quota round comparison', () => {
  it('compares priced progress segments against up to four comparable rounds', () => {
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

  it('remains pending without enough reference rounds or a positive reference', () => {
    expect(compareQuotaRounds(undefined).status).toBe('pending');
    const current = { readings: [], samples: segments(1_000_000) };
    const previous = { readings: [], samples: segments(0) };
    expect(compareQuotaRounds({ current, previous })).toMatchObject({ status: 'pending', referenceRounds: 1, deltaPercent: null });
    const earlier = [{ from: time, through: time, samples: segments(0) }];
    expect(compareQuotaRounds({ current, previous, earlier })).toMatchObject({ status: 'pending', referenceRounds: 2, deltaPercent: null });
  });
});
