import { useMemo, useSyncExternalStore } from 'react';
import type { AppLanguage } from '../../shared/appLanguage.js';
import { formatMoneyValue, formatTokens } from '../format.js';
import { useSettings } from '../stores/settingsStore.js';
import { messages, type MessageKey } from './messages.js';

export type Locale = 'zh-CN' | 'en';

export function resolveLocale(preference: AppLanguage, system = navigator.language): Locale {
  return preference === 'system' ? (/^zh(?:-|$)/i.test(system) ? 'zh-CN' : 'en') : preference;
}

function subscribe(listener: () => void) {
  window.addEventListener('languagechange', listener);
  return () => window.removeEventListener('languagechange', listener);
}

type Params = Record<string, string | number>;

export function createI18n(locale: Locale, currency: 'USD' | 'CNY' = 'USD', rate = 1) {
  const number = new Intl.NumberFormat(locale, { maximumFractionDigits: 2 });
  const percent = new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 1 });
  const signed = new Intl.NumberFormat(locale, { style: 'percent', maximumFractionDigits: 1, signDisplay: 'exceptZero' });
  const smallSigned = new Intl.NumberFormat(locale, { style: 'percent', maximumSignificantDigits: 2, signDisplay: 'exceptZero' });
  const fallback = messages.dash[locale === 'zh-CN' ? 0 : 1];
  const relativeFormat = new Intl.RelativeTimeFormat(locale, { numeric: 'auto' });
  const date = new Intl.DateTimeFormat(locale, { month: 'numeric', day: 'numeric' });
  const dateTime = new Intl.DateTimeFormat(locale, { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit' });
  const unitFormat = (unit: 'minute' | 'hour' | 'day') => new Intl.NumberFormat(locale, { style: 'unit', unit, unitDisplay: 'narrow' });
  const minutes = unitFormat('minute');
  const hours = unitFormat('hour');
  const days = unitFormat('day');

  return {
    locale,
    t(key: MessageKey, params: Params = {}) {
      return messages[key][locale === 'zh-CN' ? 0 : 1].replace(/\{(\w+)\}/g, (placeholder, name: string) => {
        const value = params[name];
        return typeof value === 'number' ? number.format(value) : value ?? placeholder;
      });
    },
    n: number.format,
    tokens: formatTokens,
    usd: (value: number, fractionDigits = 2) => formatMoneyValue(value, 'USD', locale, 2, fractionDigits),
    percent: percent.format,
    signedPercent: signed.format,
    segmentChange: (percent: number) => (Math.abs(percent) < 0.1 ? smallSigned : signed).format(percent / 100),
    date: (value: number | Date) => Number.isFinite(+value) ? date.format(value) : fallback,
    time: (value: number | Date) => Number.isFinite(+value) ? dateTime.format(value) : fallback,
    relative(ms: number) {
      if (!Number.isFinite(ms)) return fallback;
      if (Math.abs(ms) < 60_000) return relativeFormat.format(0, 'second');
      if (Math.abs(ms) < 3_600_000) return relativeFormat.format(Math.trunc(ms / 60_000), 'minute');
      if (Math.abs(ms) < 86_400_000) return relativeFormat.format(Math.trunc(ms / 3_600_000), 'hour');
      return relativeFormat.format(Math.trunc(ms / 86_400_000), 'day');
    },
    duration(ms: number) {
      if (!Number.isFinite(ms)) return fallback;
      const totalMinutes = Math.max(0, Math.ceil(ms / 60_000));
      const totalHours = Math.floor(totalMinutes / 60);
      if (totalHours >= 24) return [days.format(Math.floor(totalHours / 24)), hours.format(totalHours % 24)].join(' ');
      if (totalHours > 0) return [hours.format(totalHours), minutes.format(totalMinutes % 60)].join(' ');
      return minutes.format(totalMinutes);
    },
    money(micros?: number, compact = false) {
      if (micros === undefined || !Number.isFinite(micros)) return fallback;
      const value = micros * rate / 1_000_000;
      return value > 0 && value < 0.01 ? '<' + formatMoneyValue(0.01, currency, locale) : formatMoneyValue(value, currency, locale, compact ? 0 : 2);
    },
  };
}

export function useI18n() {
  const settings = useSettings();
  const system = useSyncExternalStore(subscribe, () => navigator.language);
  const locale = resolveLocale(settings.appLanguage ?? 'system', system);
  const cny = settings.displayCurrency === 'cny';
  const rate = cny ? settings.exchangeRateUsdToCny : 1;
  return useMemo(() => createI18n(locale, cny ? 'CNY' : 'USD', rate), [locale, cny, rate]);
}
