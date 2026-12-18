import type { MeterSample, QuotaWindowBasis } from '../api.js';

export const QUOTA_SEGMENT_PERCENT = 5;
const EPSILON = 0.000001;
const CHANGE_THRESHOLD_PERCENT = 10;

export function isCompleteQuotaSegment(sample: MeterSample): boolean {
  return Math.abs(sample.to - sample.from - QUOTA_SEGMENT_PERCENT) < EPSILON;
}

type PricedQuotaSample = MeterSample & { costMicros: number };

function hasPricedQuotaSegment(sample: MeterSample): sample is PricedQuotaSample {
  const { from, to, costMicros } = sample;
  return !sample.historical && from >= 0 && to <= 100 + EPSILON && isCompleteQuotaSegment(sample) &&
    !sample.issues?.includes('missingPrice') && !sample.issues?.includes('readingConflict') &&
    !sample.models?.some(model => model.unknownCost) &&
    costMicros !== undefined && Number.isFinite(costMicros) && costMicros >= 0;
}

export function pricedQuotaSegments(samples: readonly MeterSample[] = []) {
  return samples.filter(hasPricedQuotaSegment).filter(sample => !sample.costExcluded);
}

export function historicalReferenceSegments(samples: readonly MeterSample[] = []) {
  return samples.filter(hasPricedQuotaSegment).filter(sample =>
    sample.costExcluded && sample.issues?.length && sample.issues.every(issue => issue === 'multiStep'));
}

export function sampleRange(sample: MeterSample, percent: (value: number) => string) {
  return `${percent(sample.from / 100)}–${percent(sample.to / 100)}`;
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

// Retained for the legacy report fixtures. The live UI uses valuation.segmentComparison.
export function compareQuotaRounds(basis?: QuotaWindowBasis): QuotaComparison {
  const pending: QuotaComparison = { deltaPercent: null, status: 'pending', referenceRounds: 0,
    currentFullMicros: null, referenceFullMicros: null };
  if (!basis) return pending;

  const current = pricedQuotaSegments(basis.current.samples);
  const rounds = historicalRounds(basis).flatMap((round) => {
    const historical = pricedQuotaSegments(round?.samples);
    let overlapWeight = 0;
    let currentCost = 0;
    let referenceCost = 0;
    for (const now of current) {
      for (const reference of historical) {
        const overlap = Math.min(now.to, reference.to) - Math.max(now.from, reference.from);
        if (overlap <= EPSILON) continue;
        const share = overlap / QUOTA_SEGMENT_PERCENT;
        overlapWeight += overlap;
        currentCost += now.costMicros * share;
        referenceCost += reference.costMicros * share;
      }
    }
    if (overlapWeight < 2 * QUOTA_SEGMENT_PERCENT - EPSILON || referenceCost <= 0) return [];
    const scale = 100 / overlapWeight;
    return [{ now: currentCost * scale, reference: referenceCost * scale }];
  });
  if (rounds.length < 2) return { ...pending, referenceRounds: rounds.length };
  const reference = rounds.reduce((sum, round) => sum + round.reference, 0) / rounds.length;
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
