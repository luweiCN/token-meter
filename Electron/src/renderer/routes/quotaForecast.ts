import { parseUtcTimestamp } from '../format.js';
import type { EstimateContext, MeterSample, TokenPlanEstimate, WindowView } from '../api.js';
import { planInput, planPoolEntries, quotaPoolId, usesFullBudget, type TokenPlan } from './tokenEstimate.js';

const hasUnpricedModel = (sample: MeterSample) => sample.models?.some(model => model.unknownCost);

function validPastTimestamp(at: string | undefined, now: number): string | undefined {
  if (!at) return undefined;
  const parsed = parseUtcTimestamp(at);
  return Number.isFinite(parsed) && parsed <= now ? at : undefined;
}

function validPercent(value: number | undefined): number | undefined {
  return value !== undefined && Number.isFinite(value) ? Math.max(0, Math.min(100, value)) : undefined;
}

export function quotaEvidence(window: WindowView, now = Date.now()) {
  const context = window.estimateContext;
  const expired = !!window.resetAt && parseUtcTimestamp(window.resetAt) <= now;
  const usable = !expired && !window.conflict;
  const valuation = usable && (!context || context.kind === 'historical' || context.kind === 'current')
    ? window.valuation : undefined;
  const estimated = !!valuation && [valuation.tokens, valuation.fullTokens, valuation.costMicros, valuation.fullCostMicros]
    .some(value => value !== undefined);
  const inputs = valuation?.samples ?? [];
  const historical = estimated && (context?.kind === 'historical' || (!context && inputs.some(sample => sample.historical)));
  const hideExpiredEvidence = expired && Boolean(window.conflict);
  const recordedUsage = hideExpiredEvidence ? undefined : window.recordedUsage;
  const rawSamples = hideExpiredEvidence
    ? []
    : (window.basis?.current.samples ?? (historical ? [] : (expired ? (window.valuation?.samples ?? []) : inputs)));
  const samples = rawSamples.filter(sample => !sample.historical);
  const previous: EstimateContext['previous'] = context ? context.previous : window.basis?.previous?.readings?.at(-1);
  const lastCurrent = window.basis?.current.readings?.at(-1);
  const ownAt = validPastTimestamp(window.readingAt, now);
  const basisAt = validPastTimestamp(lastCurrent?.at, now);
  const rawRemaining = window.remainingPercent ?? (window.officialUsed === undefined ? undefined : 100 - window.officialUsed);
  const ownRemaining = validPercent(rawRemaining);
  const basisRemaining = validPercent(lastCurrent?.remainingPercent);
  const fallbackPrevious = previous && validPastTimestamp(previous.at, now)
    ? { at: previous.at, remainingPercent: validPercent(previous.remainingPercent) }
    : undefined;
  const expiredReading: EstimateContext['previous'] | undefined = ownAt
    ? { at: ownAt, remainingPercent: ownRemaining ?? (basisAt === ownAt ? basisRemaining : undefined) }
    : basisAt
      ? { at: basisAt, remainingPercent: basisRemaining ?? ownRemaining }
      : fallbackPrevious;
  const reading = expired
    ? (window.conflict ? undefined : expiredReading)
    : (usable && !estimated && previous && validPastTimestamp(previous.at, now) ? previous : undefined);
  const unpricedEstimate = inputs.some(hasUnpricedModel);
  const missingPrice = !expired && (unpricedEstimate || samples.some(hasUnpricedModel) || !!recordedUsage?.models?.some(model => model.unknownCost));
  const missingTokens = !expired && ([...inputs, ...samples].some(sample => !sample.tokenExcluded && sample.tokens === undefined && (sample.costMicros ?? 0) > 0) ||
    !!recordedUsage?.models?.some(model => !model.tokens && model.costMicros > 0));
  const comparisonBasis = usable && !historical && (!context || context.kind === 'current') ? window.basis : undefined;
  const first = usable && !missingPrice && !missingTokens && !estimated && !previous && !window.basis?.previous &&
    !window.basis?.earlier?.length && context?.kind === 'first';
  return {
    expired, estimated, historical, valuation, first, reading, recordedUsage, samples, missingPrice, missingTokens, comparisonBasis,
    onlyCurrentUnpriced: historical && missingPrice && !unpricedEstimate,
    from: historical ? context?.from ?? inputs[0]?.fromAt : undefined,
    through: historical ? context?.through ?? inputs.at(-1)?.toAt : undefined,
  };
}

export function quotaDate(at: string, locale: string, detail = false) {
  const date = new Date(parseUtcTimestamp(at));
  return new Intl.DateTimeFormat(locale, {
    year: date.getFullYear() === new Date().getFullYear() ? undefined : 'numeric',
    month: locale === 'en' ? 'short' : detail ? '2-digit' : 'numeric', day: detail ? '2-digit' : 'numeric',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).format(date);
}

export function estimateDates(forecast: ReturnType<typeof quotaEvidence>, locale: string, shortWindow: boolean) {
  const dates = [forecast.from, forecast.through].flatMap(at => {
    const time = at ? parseUtcTimestamp(at) : NaN;
    return Number.isFinite(time) ? [new Date(time)] : [];
  });
  if (!dates.length) return;
  const format = new Intl.DateTimeFormat(locale, {
    year: dates.some(date => date.getFullYear() !== new Date().getFullYear()) ? 'numeric' : undefined,
    month: 'short', day: 'numeric',
    ...(shortWindow && { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }),
  });
  const formatted = dates.map(date => locale === 'zh-CN'
    ? format.format(date).replace(/(\d)([年月日])/g, '$1 $2 ').trim() : format.format(date));
  return [...new Set(formatted)].join(' – ');
}

export function quotaProjection(window: WindowView, provider: string, plan?: TokenPlan, now = Date.now()) {
  return {
    entries: plan ? planPoolEntries(plan.entries, quotaPoolId(provider, window.id)).map(planInput) : [],
    scope: {
      budgetMicros: quotaEvidence(window, now).valuation?.fullCostMicros,
      models: window.plannerModels ?? [],
    },
  };
}

export function windowForecast(window: WindowView, plan?: TokenPlanEstimate, now = Date.now()) {
  const evidence = quotaEvidence(window, now);
  const { valuation } = evidence;
  const available = valuation?.costMicros;
  const full = valuation?.fullCostMicros;
  const cost = plan?.totalCostMicros;
  const fullPlan = usesFullBudget(plan, full);
  if (plan?.totalTokens === undefined || plan.error || cost === undefined || cost <= 0 ||
    full === undefined || full <= 0 || available === undefined ||
    (!fullPlan && !plan.allocations.some(row => row.mode === 'tokens'))) {
    return { ...evidence, available, full, tokens: valuation?.tokens, fullTokens: valuation?.fullTokens,
      separateSources: false, allocations: [] };
  }
  const factor = available / cost;
  const fullFactor = full / cost;
  const allocations = plan.allocations.flatMap((row) => row.tokens === undefined ? [] : [{
    ...row,
    remaining: row.tokens * factor,
    full: row.tokens * fullFactor,
    share: row.costMicros !== undefined ? row.costMicros / cost : undefined,
  }]).sort((a, b) => (b.share ?? 0) - (a.share ?? 0));
  return { ...evidence, available, full, tokens: plan.totalTokens * factor,
    fullTokens: fullPlan ? plan.totalTokens : valuation?.fullTokens, separateSources: !fullPlan, allocations };
}
