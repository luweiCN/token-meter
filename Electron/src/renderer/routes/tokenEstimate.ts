import type { QuotaPlannerModel } from '../api.js';

export type TokenQuotaPool = '' | 'gemini' | '3p' | 'other';

export interface TokenPlanEntry {
  modelId: string;
  mode: 'share' | 'tokens';
  value: string;
  pool?: TokenQuotaPool;
}

export interface TokenPlan {
  id: string;
  name: string;
  entries: TokenPlanEntry[];
}

export interface TokenEstimatorScope {
  id: string;
  label: string;
  pool?: TokenQuotaPool;
  budgetMicros?: number;
  models: readonly QuotaPlannerModel[];
}

interface Allocation {
  modelId: string;
  label: string;
  mode: TokenPlanEntry['mode'];
  tokens?: number;
  costMicros?: number;
  issue?: string;
}

interface PlanEstimate {
  hasFixed: boolean;
  hasShares: boolean;
  shareTotal: number;
  autoShareIndex: number;
  fixedMicros?: number;
  differenceMicros?: number;
  allocations: Allocation[];
  error?: string;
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

export function modelEstimateIssue(model: QuotaPlannerModel): string | undefined {
  if (model.usdPerMillion !== undefined && Number.isFinite(model.usdPerMillion) && model.usdPerMillion >= 0) {
    return undefined;
  }
  return model.unavailable === 'usage' ? '暂无用量比例' : 'API 单价不完整';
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

export function estimateTokenPlan(entries: readonly TokenPlanEntry[], scope: TokenEstimatorScope): PlanEstimate {
  const modes = entries.map((entry) => entry.mode);
  const hasFixed = modes.includes('tokens');
  const autoShareIndex = hasFixed ? modes.lastIndexOf('share') : -1;
  const estimate: PlanEstimate = {
    hasFixed,
    hasShares: modes.includes('share'),
    shareTotal: 0,
    autoShareIndex,
    allocations: [],
  };
  if (!entries.length) return { ...estimate, error: '请选择模型' };

  const models = new Map(scope.models.map((model) => [model.id, model]));
  const used = new Set<string>();
  const rows: Array<{ allocation: Allocation; value: number; rate?: number }> = [];
  let fixedMicros = 0;
  let fixedUnpriced = false;
  const invalid = (error: string): PlanEstimate => ({ ...estimate, error });
  for (const [index, entry] of entries.entries()) {
    if (!entry.modelId) return invalid('请选择模型');
    if (used.has(entry.modelId)) return invalid('每个模型只能添加一次');
    used.add(entry.modelId);
    const value = entry.mode === 'tokens' ? parseTokenCount(entry.value) :
      index === autoShareIndex ? 0 : parseBudgetShare(entry.value);
    if (value === undefined) {
      return invalid(entry.mode === 'share' ? '请输入 0% 到 100% 的预算比例' : '请输入有效的百万 Token 数量');
    }
    const model = models.get(entry.modelId);
    const issue = model ? modelEstimateIssue(model) : '暂未获取该模型';
    const rate = issue ? undefined : model?.usdPerMillion;
    const allocation: Allocation = { modelId: entry.modelId, label: model?.label ?? entry.modelId, mode: entry.mode, issue };
    rows.push({ allocation, value, rate });
    if (entry.mode === 'tokens') {
      allocation.tokens = value;
      if (rate === undefined) {
        fixedUnpriced = true;
      } else {
        allocation.costMicros = Math.round(value * rate);
        fixedMicros += allocation.costMicros;
      }
    } else {
      estimate.shareTotal += value;
    }
  }
  if (!Number.isSafeInteger(fixedMicros)) return invalid('预计费用超出可计算范围');
  if (!fixedUnpriced) estimate.fixedMicros = fixedMicros;
  if (autoShareIndex >= 0 && estimate.shareTotal <= 10_000) {
    rows[autoShareIndex].value = 10_000 - estimate.shareTotal;
    estimate.shareTotal = 10_000;
  }
  if (estimate.hasShares && estimate.shareTotal !== 10_000) {
    return invalid(autoShareIndex >= 0 ? '手动分配的比例合计需在 100% 以内' : '预算比例合计需为 100%');
  }

  const available = scope.budgetMicros === undefined || fixedUnpriced
    ? undefined
    : Math.max(0, scope.budgetMicros - fixedMicros);
  let cumulativeShare = 0;
  let allocated = 0;
  for (const { value, rate, allocation } of rows) {
    if (allocation.mode === 'tokens' || available === undefined) continue;
    cumulativeShare += value;
    const usedBudget = Math.floor(available * (cumulativeShare / 10_000));
    allocation.costMicros = usedBudget - allocated;
    allocated = usedBudget;
    if (rate === 0 && allocation.costMicros > 0) {
      allocation.issue = '加权单价为零，请填写固定 Token';
    } else if (rate !== undefined) {
      const tokens = allocation.costMicros === 0 ? 0 : Math.floor(allocation.costMicros / rate);
      if (!Number.isSafeInteger(tokens)) return invalid('预计 Token 超出可计算范围');
      allocation.tokens = tokens;
    }
  }
  if (scope.budgetMicros !== undefined && !fixedUnpriced) {
    estimate.differenceMicros = scope.budgetMicros - fixedMicros - allocated;
  }
  estimate.allocations = rows.map(({ allocation }) => allocation);
  return estimate;
}
