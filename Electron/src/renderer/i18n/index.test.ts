// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { createI18n, resolveLocale } from './index.js';
import { messages } from './messages.js';

describe('app language', () => {
  it('resolves system preference and explicit overrides', () => {
    expect(resolveLocale('system', 'zh-Hant')).toBe('zh-CN');
    expect(resolveLocale('system', 'fr-CA')).toBe('en');
    expect(resolveLocale('en', 'zh-CN')).toBe('en');
    expect(resolveLocale('zh-CN', 'en-US')).toBe('zh-CN');
  });

  it('provides copy and the same interpolation parameters in both locales', () => {
    const params = (message: string) => (message.match(/\{\w+\}/g) ?? []).sort();
    for (const [zh, en] of Object.values(messages)) {
      expect(zh.trim()).toBeTruthy();
      expect(en.trim()).toBeTruthy();
      expect(params(zh)).toEqual(params(en));
    }
    expect(createI18n('en').t('unknownPrice', { count: 2_000 })).toContain('2,000');
    expect(createI18n('zh-CN').date(new Date(2026, 11, 9))).toContain('12');
  });
});
