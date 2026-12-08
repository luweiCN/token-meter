import type { MeterSample, QuotaWindowBasis } from '../api.js';

const STEP = 5;
const EPSILON = 0.000001;
const CHANGE_THRESHOLD_PERCENT = 10;

export function pricedQuotaSegments(samples: readonly MeterSample[] = []) {
  return samples.flatMap((sample) => {
    const { from, to, costMicros } = sample;
    return !sample.costExcluded && from >= 0 && to <= 100 + EPSILON &&
      Math.abs(to - from - STEP) < EPSILON &&
      costMicros !== undefined && Number.isFinite(costMicros) && costMicros >= 0
      ? [{ ...sample, costMicros }]
      : [];
  });
}

export function historicalRounds(basis: QuotaWindowBasis) {
  return [basis.previous, ...(basis.earlier ?? [])].slice(0, 4);
}

interface QuotaComparison {
  deltaPercent: number | null;
  status: 'shrink' | 'stable' | 'increase' | 'pending';
  referenceRounds: number;
  currentFullMicros: number | null;
  referenceFullMicros: number | null;
}

export function compareQuotaRounds(basis?: QuotaWindowBasis): QuotaComparison {
  const pending: QuotaComparison = { deltaPercent: null, status: 'pending', referenceRounds: 0,
    currentFullMicros: null, referenceFullMicros: null };
  if (!basis) return pending;

  const current = pricedQuotaSegments(basis.current.samples);
  const rounds = historicalRounds(basis).flatMap((round) => {
    const matched = pricedQuotaSegments(round?.samples).flatMap((sample) => {
      const now = current.find((item) => Math.abs(item.from - sample.from) < EPSILON);
      return now ? [{ now: now.costMicros, reference: sample.costMicros }] : [];
    });
    if (matched.length < 2) return [];
    const scale = 100 / (STEP * matched.length);
    return [{
      now: matched.reduce((sum, row) => sum + row.now, 0) * scale,
      reference: matched.reduce((sum, row) => sum + row.reference, 0) * scale,
    }];
  });
  if (rounds.length < 2) return { ...pending, referenceRounds: rounds.length };
  const reference = rounds.reduce((sum, round) => sum + round.reference, 0) / rounds.length;
  if (reference <= 0) return { ...pending, referenceRounds: rounds.length };
  const currentComparable = rounds.reduce((sum, round) => sum + round.now, 0) / rounds.length;
  const deltaPercent = (currentComparable / reference - 1) * 100;
  const status = Math.abs(deltaPercent) < CHANGE_THRESHOLD_PERCENT - EPSILON
    ? 'stable' : deltaPercent < 0 ? 'shrink' : 'increase';
  return {
    deltaPercent,
    status,
    referenceRounds: rounds.length,
    currentFullMicros: currentComparable,
    referenceFullMicros: reference,
  };
}
