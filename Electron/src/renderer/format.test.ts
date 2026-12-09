import { describe, expect, it } from 'vitest';

import { addCreditPicos, formatCreditAmount, formatCredits, formatTokens, formatUsdMicros, setMoneyDisplay } from './format.js';

describe('formatTokens', () => {
  it('uses K/M/B for aggregated (multi-day) values', () => {
    expect(formatTokens(1_111_111_111_111)).toBe('1.11T');
    expect(formatTokens(775)).toBe('775');
    expect(formatTokens(3_400)).toBe('3.4K');
    expect(formatTokens(521_319_916)).toBe('521.32M');
    expect(formatTokens(2_398_499_879)).toBe('2.4B');
  });

  it('uses K for small daily totals and keeps large daily totals in M', () => {
    // 单日数字不升 B：2.4B 写成 2398.5M，每涨一百万都看得见（用户裁定）。
    expect(formatTokens(2_398_499_879, true)).toBe('2398.5M');
    expect(formatTokens(521_319_916, true)).toBe('521.32M');   // 未过 1B 时格式不变
    expect(formatTokens(3_400, true)).toBe('3.4K');
    expect(formatTokens(335_963, true)).toBe('335.96K');
  });
});

describe('formatUsdMicros money display', () => {
  it('defaults to USD until settings arrive', () => {
    expect(formatUsdMicros(1_500_000)).toBe('$1.50');
  });

  it('converts to CNY with the injected daily rate', () => {
    setMoneyDisplay('cny', 6.76);
    expect(formatUsdMicros(1_500_000)).toBe('¥10.14');
  });

  it('switches back to USD through the same formatter', () => {
    setMoneyDisplay('usd', 6.76);
    expect(formatUsdMicros(1_500_000)).toBe('$1.50');
  });
});

describe('Credits integer formatting', () => {
  it('formats picos without converting the Int64 value to an unsafe JS number', () => {
    expect(formatCredits('250000000000')).toBe('0.25 Credits');
    expect(formatCredits('12345678901234567')).toBe('12,345.68 Credits');
    expect(formatCredits('12356789000000')).toBe('12.36 Credits');
    expect(formatCredits('9000000000')).toBe('<0.01 Credits');
  });

  it('displays two decimals for balance text and small credit amounts consistently', () => {
    expect(formatCreditAmount('9,007,199,254,740,993.235')).toBe('9,007,199,254,740,993.24');
    expect(formatCreditAmount(0)).toBe('0');
    expect(formatCreditAmount(-0.009)).toBe('>-0.01');
    expect(formatCreditAmount(0.01)).toBe('0.01');
  });

  it('adds provider-grouped picos exactly beyond Number.MAX_SAFE_INTEGER', () => {
    expect(addCreditPicos('9007199254740993', '7')).toBe('9007199254741000');
  });
});


it('uses fixed K, M, B and T units and explicit currency symbols in both languages', async () => {
  const { createI18n } = await import('./i18n/index.js');
  for (const locale of ['zh-CN', 'en'] as const) {
    const usd = createI18n(locale);
    expect([999, 1_000, 1_000_000, 2_000_000_000, 4_000_000_000_000].map((value) => usd.tokens(value)))
      .toEqual(['999', '1K', '1M', '2B', '4T']);
    expect(usd.tokens(2_000_000_000, true)).toBe('2000M');
    expect(usd.money(10_000_000)).toBe('$10.00');
    expect(createI18n(locale, 'CNY', 7.2).money(10_000_000)).toBe('¥72.00');
  }
});
