import { expect, it } from 'vitest';

import { estimateTokenPlan, parseBudgetShare, parseTokenCount, percentOfBudget, type TokenEstimatorScope } from './tokenEstimate.js';

const scope: TokenEstimatorScope = {
  id: 'codex-7d', label: '7 天', budgetMicros: 10_000_000_000,
  models: [
    { id: 'astra', label: 'Astra', usdPerMillion: 2 },
    { id: 'sol', label: 'Sol', usdPerMillion: 1 },
  ],
};

it('parses quantities in common units and respects two decimals in shares', () => {
  expect(parseTokenCount('30 亿')).toBe(3_000_000_000);
  expect(parseTokenCount('三十亿')).toBe(3_000_000_000);
  expect(parseTokenCount('十亿')).toBe(1_000_000_000);
  expect(parseTokenCount('1.25B Token')).toBe(1_250_000_000);
  expect(parseTokenCount('1,000 万')).toBe(10_000_000);
  expect(parseTokenCount('0.5')).toBeUndefined();
  expect(parseTokenCount('70,000', true)).toBe(70_000_000_000);
  expect(parseTokenCount('70B', true)).toBe(70_000_000_000);
  expect(parseTokenCount('0.000001', true)).toBe(1);
  expect(parseTokenCount('-30亿')).toBeUndefined();
  expect(parseBudgetShare('25.01%')).toBe(2501);
  expect(parseBudgetShare('100.01')).toBeUndefined();
});

it('treats percentages as shares of API spend', () => {
  const result = estimateTokenPlan([
    { modelId: 'astra', mode: 'share', value: '25' },
    { modelId: 'sol', mode: 'share', value: '75%' },
  ], scope);
  expect(result.error).toBeUndefined();
  expect(result.allocations).toMatchObject([
    { costMicros: 2_500_000_000, tokens: 1_250_000_000 },
    { costMicros: 7_500_000_000, tokens: 7_500_000_000 },
  ]);
  expect(result.differenceMicros).toBe(0);
});

it('reserves fixed requests before sharing the remainder and exposes shortfalls', () => {
  const share = { modelId: 'sol', mode: 'share', value: '100' } as const;
  const result = estimateTokenPlan([{ modelId: 'astra', mode: 'tokens', value: '30亿' }, share], scope);
  expect(result.fixedMicros).toBe(6_000_000_000);
  expect(result.allocations).toMatchObject([
    { costMicros: 6_000_000_000, tokens: 3_000_000_000 },
    { costMicros: 4_000_000_000, tokens: 4_000_000_000 },
  ]);
  expect(result.differenceMicros).toBe(0);

  const over = estimateTokenPlan([{ modelId: 'astra', mode: 'tokens', value: '60亿' }, share], scope);
  expect(over.allocations[1]).toMatchObject({ costMicros: 0, tokens: 0 });
  expect(over.differenceMicros).toBe(-2_000_000_000);
});

it('blocks incomplete shares and preserves known fixed cost while waiting for a budget', () => {
  const invalid = estimateTokenPlan([{ modelId: 'astra', mode: 'share', value: '90' }], scope);
  expect(invalid.error).toBe('预算比例合计需为 100%');
  expect(invalid.allocations).toHaveLength(0);

  const pending = estimateTokenPlan([
    { modelId: 'astra', mode: 'tokens', value: '30亿' },
    { modelId: 'sol', mode: 'share', value: '100' },
  ], { ...scope, budgetMicros: undefined });
  expect(pending.allocations[0].costMicros).toBe(6_000_000_000);
  expect(pending.allocations[1].tokens).toBeUndefined();
  expect(pending.differenceMicros).toBeUndefined();
});

it('assigns the last ratio model the actual remaining budget in each preview', () => {
  const models = [
    { id: 'a', label: 'A', usdPerMillion: 0.05 },
    { id: 'b', label: 'B', usdPerMillion: 0.025 },
    { id: 'c', label: 'C', usdPerMillion: 0.5 },
  ];
  const entries = [
    { modelId: 'a', mode: 'tokens', value: '70B' },
    { modelId: 'b', mode: 'tokens', value: '20B' },
    { modelId: 'c', mode: 'share', value: '100' },
  ] as const;
  for (const [budgetMicros, percent, tokens, difference] of [
    [10_000_000_000, 60, 12_000_000_000, 0],
    [5_000_000_000, 20, 2_000_000_000, 0],
    [2_000_000_000, 0, 0, -2_000_000_000],
  ]) {
    const result = estimateTokenPlan(entries, { ...scope, models, budgetMicros });
    expect(result.autoShareIndex).toBe(2);
    expect(result.differenceMicros).toBe(difference);
    expect(result.allocations[2].tokens).toBe(tokens);
    expect(percentOfBudget(result.allocations[2].costMicros!, budgetMicros)).toBe(percent);
  }
});

it('waits for unknown fixed cost before allocating a remaining budget', () => {
  const plan = estimateTokenPlan([
    { modelId: 'astra', mode: 'tokens', value: '3B' },
    { modelId: 'sol', mode: 'share', value: '' },
  ], { ...scope, models: [{ id: 'astra', label: 'Astra', unavailable: 'usage' }, scope.models[1]] });
  expect(plan.error).toBeUndefined();
  expect(plan.allocations[0].issue).toBe('暂无用量比例');
  expect(plan.allocations[1].costMicros).toBeUndefined();
  expect(plan.differenceMicros).toBeUndefined();
});
