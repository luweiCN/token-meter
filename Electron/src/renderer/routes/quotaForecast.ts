import { parseUtcTimestamp } from '../format.js';
import type { EstimateContext, MeterSample, QuotaValuation, TokenPlanEstimate, WindowModelUsage, WindowView } from '../api.js';
import type { MessageKey } from '../i18n/messages.js';
import { planInput, planPoolEntries, quotaPoolId, usesFullBudget, type TokenPlan } from './tokenEstimate.js';

const hasUnpricedModel = (sample: MeterSample) => sample.models?.some(model => model.unknownCost);
const hasUnreportedModelTokens = (model: WindowModelUsage) => !model.tokens && (model.costMicros > 0 || !!model.unknownCost);

const issueMessages = new Map<string, MessageKey>([
  ['syncGap', 'quotaSyncGap'],
  ['scanFailed', 'quotaScanFailed'],
  ['dayBoundary', 'quotaDayBoundary'],
  ['bucketBoundary', 'quotaBucketBoundary'],
  ['unassigned', 'quotaUnassigned'],
  ['missingPrice', 'apiUnknown'],
  ['missingUsage', 'quotaMissingUsage'],
  ['multiStep', 'quotaMultiStep'],
  ['readingConflict', 'conflict'],
]);

export function quotaIssueMessages(issues: Iterable<string>): MessageKey[] {
  return [...new Set(Array.from(issues, issue => issueMessages.get(issue) ?? 'quotaNeedsReview'))];
}

function quotaSummary(issues: ReadonlySet<string>, estimated: boolean, missingDimensions: MessageKey[]): {
  warnings: MessageKey[];
  note?: MessageKey;
} {
  const faults = quotaIssueMessages(['syncGap', 'scanFailed'].filter(issue => issues.has(issue)));
  if (estimated) return { warnings: [...faults, ...missingDimensions] };
  if (faults.length) return { warnings: faults.slice(0, 1) };
  if (issues.has('unassigned')) return { warnings: [], note: 'quotaUnassigned' };
  if (missingDimensions.length) return { warnings: missingDimensions.slice(0, 1) };
  if (issues.has('missingUsage')) return { warnings: [], note: 'quotaMissingUsage' };
  return { warnings: [...issues].some(issue => !issueMessages.has(issue)) ? ['quotaNeedsReview'] : [] };
}

export function quotaSampleBasis(valuation: QuotaValuation | undefined) {
  if (!valuation?.samples?.length) return { cost: undefined, tokens: undefined };
  let costSample: MeterSample | undefined;
  let tokenSample: MeterSample | undefined;
  for (let index = valuation.samples.length - 1; index >= 0; index--) {
    const sample = valuation.samples[index];
    if (sample.historical || Math.abs(sample.to - sample.from - valuation.step) >= 0.000001) continue;
    if (!costSample && sample.costMicros !== undefined && !sample.costExcluded &&
      !sample.issues?.includes('missingPrice') && !hasUnpricedModel(sample)) costSample = sample;
    if (!tokenSample && sample.tokens !== undefined && !sample.tokenExcluded) tokenSample = sample;
    if (costSample && tokenSample) break;
  }
  // Older reports can use an aggregate step value, which may have no single matching sample.
  return {
    cost: costSample?.costMicros === valuation.stepCostMicros ? costSample : undefined,
    tokens: tokenSample?.tokens === valuation.stepTokens ? tokenSample : undefined,
  };
}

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
  const conflict = Boolean(window.conflict) || (context?.issues?.includes('readingConflict') ?? false);
  const usable = !expired && !conflict;
  const valuation = usable && (!context || context.kind === 'historical' || context.kind === 'current')
    ? window.valuation : undefined;
  const estimated = !!valuation && [valuation.tokens, valuation.fullTokens, valuation.costMicros, valuation.fullCostMicros]
    .some(value => value !== undefined);
  const inputs = valuation?.samples ?? [];
  const historical = estimated && (context?.kind === 'historical' || inputs.some(sample => sample.historical));
  const recordedUsage = window.recordedUsage;
  const rawSamples = window.basis?.current.samples ?? (context?.kind === 'historical' ? [] : window.valuation?.samples ?? []);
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
    ? (conflict ? undefined : expiredReading)
    : (usable && !estimated && previous && validPastTimestamp(previous.at, now) ? previous : undefined);
  const issues = new Set(context?.issues);
  const evidenceSamples = [...samples, ...inputs];
  for (const sample of evidenceSamples) {
    for (const issue of sample.issues ?? []) issues.add(issue);
  }
  // This window's usage cannot explain a missing dimension in a borrowed estimate.
  const dimensionSamples = historical ? inputs : evidenceSamples;
  const recordedModels = historical ? undefined : recordedUsage?.models;
  const hasMissingPrice = (!historical && issues.has('missingPrice')) ||
    dimensionSamples.some(sample => sample.issues?.includes('missingPrice') || hasUnpricedModel(sample)) ||
    !!recordedModels?.some(model => model.unknownCost);
  const hasMissingTokens = dimensionSamples.some(sample =>
    (!sample.tokenExcluded && sample.tokens === undefined && (sample.costMicros ?? 0) > 0) ||
    (sample.issues?.includes('missingUsage') &&
      ((sample.tokenExcluded && !sample.costExcluded) || sample.models?.some(hasUnreportedModelTokens)))) ||
    !!recordedModels?.some(hasUnreportedModelTokens);
  const missingDimensions: MessageKey[] = [];
  if (valuation?.costMicros === undefined && hasMissingPrice) missingDimensions.push('apiUnknown');
  if (valuation?.tokens === undefined && hasMissingTokens) missingDimensions.push('tokensMissing');
  const summary = usable ? quotaSummary(issues, estimated, missingDimensions) : { warnings: [], note: undefined };
  const showPartialBadge = usable && !!window.incomplete && !estimated && summary.warnings.length === 0 && !summary.note;
  const comparison = valuation?.segmentComparison;
  const fullCost = valuation?.fullCostMicros;
  const segmentComparison = !historical && comparison && fullCost !== undefined && fullCost >= 0 && Number.isFinite(fullCost) &&
    comparison.previousFullCostMicros > 0 && Number.isFinite(comparison.previousFullCostMicros) && Number.isFinite(comparison.deltaPercent)
    ? { ...comparison, currentFullCostMicros: fullCost } : undefined;
  const first = usable && !hasMissingPrice && !hasMissingTokens && !estimated && !previous && !window.basis?.previous &&
    !window.basis?.earlier?.length && issues.size === 0 && context?.kind === 'first';
  return {
    expired, conflict, estimated, historical, valuation, first, reading, recordedUsage, samples, summary, segmentComparison,
    showPartialBadge,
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
