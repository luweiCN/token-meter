import { useCallback, useEffect, useState } from 'react';
import { localBucketKeys, pad2 } from '../../shared/calendar.js';
import type { DeviceReport, OverviewReady } from '../api.js';
import { useAutoRefresh } from '../hooks/useAutoRefresh.js';

export function localDay(value: Date) {
  return [value.getFullYear(), pad2(value.getMonth() + 1), pad2(value.getDate())].join('-');
}

export function overviewDates(today: string) {
  const current = new Date(today + 'T00:00:00');
  const week = new Date(current);
  week.setDate(week.getDate() - (current.getDay() + 6) % 7);
  const pulseStart = new Date(current);
  pulseStart.setDate(pulseStart.getDate() - 6);
  return { week: localDay(week), month: today.slice(0, 7) + '-01',
    days: [...localBucketKeys(localDay(pulseStart), today, 'day')] };
}

export function useDeviceInventory() {
  const [current, setCurrent] = useState<DeviceInventory>();
  const [pending, setPending] = useState(true);
  const load = useCallback(async () => {
    const requestedAt = Date.now();
    const today = localDay(new Date(requestedAt));
    try {
      const report = await window.tokenMeter.devices.query('', today, today);
      setCurrent({ today, report, requestedAt });
    } catch {
      // Local usage remains available while device sync is unavailable.
    } finally {
      setPending(false);
    }
  }, []);
  useAutoRefresh(load, { intervalMs: 60_000 });
  return { inventory: current, pending };
}

export type DeviceInventory = { today: string; report: DeviceReport; requestedAt: number } | undefined;
export interface UsageAmount {
  tokens: number; unknownTokens: number; cost: number; unknownCost: number;
}
export interface UsageSummary {
  today: UsageAmount; week: UsageAmount; month: UsageAmount; total: UsageAmount;
  days: { date: string; amount: UsageAmount }[];
  todaySessions?: number; yesterday?: number; sameTime?: boolean; cacheHit?: number;
}
const emptyAmount: UsageAmount = { tokens: 0, cost: 0, unknownCost: 0, unknownTokens: 0 };

export function localUsage(data: OverviewReady): UsageSummary {
  const { kpis: k } = data;
  const { days } = overviewDates(data.today);
  const format = (tokens: number, unknownTokens: number, cost: number, unknownCost: number) => ({ tokens, unknownTokens, cost, unknownCost });
  const heatByDay = new Map(data.heatmap.map((day) => [day.date, day]));
  return {
    today: format(k.todayTokens, k.todayTokenUnreportedEvents, k.todayCostUsdMicros, k.todayCostUnknownEvents),
    week: format(k.weekTokens, k.weekTokenUnreportedEvents, k.weekCostUsdMicros, k.weekCostUnknownEvents),
    month: format(k.monthTokens, k.monthTokenUnreportedEvents, k.monthCostUsdMicros, k.monthCostUnknownEvents),
    total: format(k.totalTokens, k.totalTokenUnreportedEvents, k.totalCostUsdMicros, k.totalCostUnknownEvents),
    days: days.map((date) => {
      const row = heatByDay.get(date);
      return { date, amount: row ? format(row.tokens, row.tokenUnreportedEvents, row.costUsdMicros,
        row.costUnknownEvents ?? (date === data.today ? k.todayCostUnknownEvents : 0)) : emptyAmount };
    }),
    todaySessions: k.todaySessions,
    cacheHit: data.todayCacheHit,
    yesterday: data.yesterdaySameTimeTokens ?? k.yesterdayTokens,
    sameTime: data.yesterdaySameTimeTokens !== undefined,
  };
}

function deviceAmount(report: DeviceReport, scope: string): UsageAmount | undefined {
  if (!scope) return { tokens: report.tokens, unknownTokens: report.unknownTokens, cost: report.costMicros, unknownCost: report.unknownCost };
  const row = report.devices.find(({ id }) => id === scope);
  if (!row || row.costMicros === undefined || row.unknownCost === undefined) return undefined;
  return { tokens: row.tokens, unknownTokens: row.unknownTokens, cost: row.costMicros, unknownCost: row.unknownCost };
}

export function useDeviceOverview(inventory: DeviceInventory, enabled: boolean, scope: string) {
  const [ranges, setRanges] = useState<{ date: string; reports: Map<string, DeviceReport> }>();
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    if (!inventory || !enabled) return;
    const date = inventory.today;
    const periods = overviewDates(date);
    const jobs = new Map<string, [string, string]>([['/', ['', '']]]);
    const reports = new Map([[date + '/' + date, inventory.report]]);
    for (const [from, to] of [[periods.week, date], [periods.month, date], ...periods.days.map((day) => [day, day])]) {
      if (!reports.has(from + '/' + to)) jobs.set(from + '/' + to, [from, to]);
    }
    let obsolete = false;
    async function load() {
      const pending = [...jobs];
      let missing = false;
      for (let index = 0; index < pending.length && !obsolete; index += 3) {
        await Promise.all(pending.slice(index, index + 3).map(async ([key, [from, to]]) => {
          try {
            const report = await window.tokenMeter.devices.query('', from, to);
            reports.set(key, report);
          } catch { missing = true; }
        }));
      }
      if (!obsolete) {
        setRanges((current) => missing && current?.date === date ? current : { date, reports });
        setFailed(missing);
      }
    }
    void load();
    return () => { obsolete = true; };
  }, [inventory, enabled]);

  if (!enabled || !inventory) return { summary: undefined, failed: false };
  const { today, report } = inventory;
  const periods = overviewDates(today);
  const reports = ranges?.date === today ? ranges.reports : undefined;
  const amount = (from: string, to: string) => {
    const value = reports?.get(from + '/' + to);
    return value ? deviceAmount(value, scope) : undefined;
  };
  const day = deviceAmount(report, scope);
  const week = amount(periods.week, today);
  const month = amount(periods.month, today);
  const days = periods.days.flatMap((date) => {
    const reading = amount(date, date);
    return reading ? [{ date, amount: reading }] : [];
  });
  const summary: Partial<UsageSummary> = {
    today: day, week, month, total: amount('', ''), yesterday: days.at(-2)?.amount?.tokens,
    // A temporary maximum from today's reading would distort the first chart transition.
    days: days.length === periods.days.length ? days : undefined,
  };
  if (!scope) {
    const { cache, input } = report.agents.reduce((total, row) => ({
      cache: total.cache + row.cacheRead,
      input: total.input + row.input + row.cacheRead + row.cacheWrite,
    }), { cache: 0, input: 0 });
    if (input) summary.cacheHit = cache / input;
  } else {
    const selected = report.devices.find(({ id }) => id === scope);
    if (selected?.input !== undefined && selected.cacheRead !== undefined && selected.cacheWrite !== undefined) {
      const input = selected.input + selected.cacheRead + selected.cacheWrite;
      if (input > 0) summary.cacheHit = selected.cacheRead / input;
    }
  }
  return { summary, failed };
}
