import { expect, it } from 'vitest';

import { parseBudgetShare, parseTokenCount, percentOfBudget } from './tokenEstimate.js';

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

it('describes the amount relative to the selected budget', () => {
  expect(percentOfBudget(600, 1000)).toBe(60);
  expect(percentOfBudget(200, 1000)).toBe(20);
  expect(percentOfBudget(0, 0)).toBe(0);
  expect(percentOfBudget(1, 0)).toBeUndefined();
});
