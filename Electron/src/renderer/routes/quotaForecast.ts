import { parseUtcTimestamp } from '../format.js';
import type { TokenPlanEstimate, WindowView } from '../api.js';
import { planInput, planPoolEntries, quotaPoolId, type TokenPlan } from './tokenEstimate.js';

export function quotaProjection(window: WindowView, provider: string, plan?: TokenPlan) {
  return {
    entries: plan ? planPoolEntries(plan.entries, quotaPoolId(provider, window.id)).map(planInput) : [],
    scope: {
      budgetMicros: window.valuation?.fullCostMicros,
      models: window.plannerModels ?? [],
    },
  };
}

export function windowForecast(window: WindowView, plan?: TokenPlanEstimate, now = Date.now()) {
  const expired = window.resetAt && parseUtcTimestamp(window.resetAt) <= now;
  const valuation = expired ? undefined : window.valuation;
  const available = valuation?.costMicros;
  const full = valuation?.fullCostMicros;
  const basis = plan?.totalCostMicros;
  const factor = available !== undefined && basis !== undefined && basis > 0 ? available / basis : undefined;
  const modeled = plan?.totalTokens !== undefined && !plan.error && factor !== undefined;
  const allocations = modeled ? plan.allocations.flatMap((row) => row.tokens === undefined ? [] : [{
    ...row,
    remaining: row.tokens * factor,
    share: row.costMicros !== undefined && plan.totalCostMicros
      ? row.costMicros / plan.totalCostMicros : undefined,
  }]).filter(({ remaining }) => Math.round(remaining) > 0).sort((a, b) => (b.share ?? 0) - (a.share ?? 0)) : [];
  const tokens = modeled ? plan.totalTokens! * factor : plan ? undefined : valuation?.tokens;
  return {
    available,
    full,
    tokens: tokens !== undefined && Math.round(tokens) > 0 ? tokens : undefined,
    allocations,
  };
}
