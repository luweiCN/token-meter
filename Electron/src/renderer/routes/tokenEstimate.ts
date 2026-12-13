import type { TokenPlanEstimate, TokenPlanInput, TokenPlanPreview } from '../api.js';

export type TokenQuotaPool = NonNullable<TokenPlanInput['pool']>;

export interface TokenPlanEntry extends Omit<TokenPlanInput, 'quantity'> {
  value: string;
}

export interface TokenPlan {
  id: string;
  name: string;
  entries: TokenPlanEntry[];
  referenceScopes?: Partial<Record<TokenQuotaPool, string>>;
}

export type TokenEstimatorScope = TokenPlanPreview['scope'] & {
  id: string;
  label: string;
  pool?: TokenQuotaPool;
  poolLabel?: string;
  providerOnly?: boolean;
  budgetSource?: 'window' | 'historicalWindow' | 'credits';
  resetAt?: string;
};

export function usesFullBudget(estimate: TokenPlanEstimate | undefined, budget: number | undefined) {
  return budget !== undefined && budget > 0 && estimate?.budgetMicros === budget && estimate.totalCostMicros === budget &&
    estimate.totalTokens !== undefined && !estimate.error && estimate.allocations.length > 0 &&
    estimate.allocations.every(row => row.mode === 'share' && !row.issue);
}

export const TOKEN_MILLION = 1_000_000;
const unitDigits: Readonly<Record<string, number>> = { k: 3, m: 6, b: 9, t: 12, 万: 4, 亿: 8 };
const chineseDigits: Readonly<Record<string, number>> = {
  零: 0, 〇: 0, 一: 1, 二: 2, 两: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9
};
const chinesePlaces: Readonly<Record<string, number>> = { 十: 10, 百: 100, 千: 1000 };

function chineseCoefficient(text: string): number {
  let total = 0;
  let digit: number | undefined;
  let lastPlace = 10_000;
  for (const character of text) {
    const place = chinesePlaces[character];
    if (place) {
      if (place >= lastPlace || (digit === undefined && (total !== 0 || place !== 10))) return NaN;
      total += (digit ?? 1) * place;
      lastPlace = place;
      digit = undefined;
    } else {
      if (digit !== undefined && digit !== 0) return NaN;
      digit = chineseDigits[character];
    }
  }
  return total + (digit ?? 0);
}

export function parseTokenCount(text: string, inMillions = false): number | undefined {
  const clean = text.normalize('NFKC').trim().toLowerCase().replace(/[\s,]/g, '');
  const match = /^(\d+(?:\.\d+)?|[零〇一二两三四五六七八九十百千]+)([万亿kmbt]?)(?:tokens?)?$/.exec(clean);
  if (!match) return undefined;
  const [, value, unit] = match;
  const digits = unit ? unitDigits[unit] : inMillions ? unitDigits.m : 0;
  const [integer, fraction = ''] = value.split('.');
  if (/[1-9]/.test(fraction.slice(digits))) return undefined;
  const amount = /^\d/.test(value)
    ? Number(integer + fraction.slice(0, digits).padEnd(digits, '0'))
    : chineseCoefficient(value) * 10 ** digits;
  return Number.isSafeInteger(amount) && amount > 0 ? amount : undefined;
}

export function parseBudgetShare(text: string): number | undefined {
  const input = text.normalize('NFKC').trim();
  if (!/^\d+(?:\.\d{1,2})?\s*%?$/.test(input)) return undefined;
  const percent = Number.parseFloat(input);
  return percent <= 100 ? Math.round(percent * 100) : undefined;
}

export function quotaPoolId(provider: string, windowId: string): TokenQuotaPool {
  if (provider !== 'antigravity') return '';
  if (/^gemini-(5h|weekly)$/.test(windowId)) return 'gemini';
  if (/^3p-(5h|weekly)$/.test(windowId)) return '3p';
  return 'other';
}

export function planPoolEntries(entries: readonly TokenPlanEntry[], pool: TokenQuotaPool = '') {
  return entries.filter((entry) => (entry.pool ?? '') === pool);
}

export function percentOfBudget(cost: number, budget: number | undefined): number | undefined {
  if (budget === undefined || (budget === 0 && cost > 0)) return undefined;
  return budget === 0 ? 0 : cost / budget * 100;
}

export function planInput({ modelId, mode, value, pool }: TokenPlanEntry): TokenPlanInput {
  return {
    modelId,
    mode,
    pool,
    quantity: mode === 'tokens' ? parseTokenCount(value) : parseBudgetShare(value)
  };
}
