import { CalendarDays } from 'lucide-react';
import { enUS, zhCN } from 'date-fns/locale';
import { useState } from 'react';
import { nextLocalDay, type UsageFilter } from '../../../shared/usageFilter.js';
import { useI18n } from '../../i18n/index.js';
import type { MessageKey } from '../../i18n/messages.js';
import { localDay } from '../../routes/overviewScopes.js';
import { Button } from './button.js';
import { Calendar } from './calendar.js';
import { Input } from './input.js';
import { Popover, PopoverContent, PopoverTrigger } from './popover.js';

export type Range = { start?: string; end?: string; startTime?: string; endTime?: string; preset?: MessageKey };

const presets = [
  { key: 'todayShort', days: 1 }, { key: 'yesterday', days: 1 },
  { key: 'lastSeven', days: 7 }, { key: 'lastThirty', days: 30 },
  { key: 'monthToDate', days: 0 }, { key: 'pastYear', days: 365 },
  { key: 'allTime', days: 0 },
] as const;

export function presetRange(preset: MessageKey, today = new Date()): Range {
  if (preset === 'allTime') return { preset };
  const config = presets.find(({ key }) => key === preset);
  const end = new Date(today);
  if (preset === 'yesterday') end.setDate(end.getDate() - 1);
  const start = new Date(end);
  if (preset === 'monthToDate') start.setDate(1);
  else start.setDate(start.getDate() - ((config?.days ?? 1) - 1));
  return { start: localDay(start), end: localDay(end), preset };
}

export function usageBounds(range: Range): UsageFilter {
  return {
    allTime: range.preset === 'allTime' || undefined,
    dateFrom: range.start,
    dateTo: range.end,
    fromEpochMs: range.start && range.startTime ? Date.parse(range.start + 'T' + range.startTime) : undefined,
    toEpochMs: range.end && range.endTime ? Date.parse(range.end + 'T' + range.endTime + ':59.999') : undefined,
  };
}

export function usageEpochs(range: Range) {
  const bounds = usageBounds(range);
  return {
    fromEpochMs: bounds.fromEpochMs ?? (range.start ? Date.parse(range.start + 'T00:00:00') : undefined),
    toEpochMs: bounds.toEpochMs ?? (range.end ? nextLocalDay(range.end) - 1 : undefined),
  };
}

export function DateTimeRangePicker({ value, onChange }: { value: Range; onChange: (value: Range) => void }) {
  const { t, date, locale } = useI18n();
  const [open, setOpen] = useState(false);
  const [draft, setDraft] = useState(value);
  const start = draft.start ? new Date(draft.start + 'T00:00:00') : undefined;
  const end = draft.end ? new Date(draft.end + 'T00:00:00') : undefined;
  const epochs = usageEpochs({ ...draft, end: draft.end ?? draft.start });
  const valid = !!draft.start && (epochs.fromEpochMs ?? 0) <= (epochs.toEpochMs ?? Infinity);
  const rangeLabel = value.start ? [
    date(new Date(value.start + 'T00:00:00')),
    value.end && value.end !== value.start ? date(new Date(value.end + 'T00:00:00')) : '',
  ].filter(Boolean).join(' – ') : '';
  const summary = value.preset ? t(value.preset) : rangeLabel || t('dateRange');
  const fullDate = new Intl.DateTimeFormat(locale, { dateStyle: 'medium' });
  const fullRange = [
    value.start && fullDate.format(new Date(value.start + 'T00:00:00')) + (value.startTime ? ' ' + value.startTime : ''),
    value.end && fullDate.format(new Date(value.end + 'T00:00:00')) + (value.endTime ? ' ' + value.endTime : ''),
  ].filter(Boolean).join(' – ');

  return <Popover open={open} onOpenChange={(next) => { if (next) setDraft(value); setOpen(next); }}>
    <PopoverTrigger asChild>
      <Button variant="outline" size="sm" className="tm-date-trigger" title={fullRange || undefined}
        aria-label={t('dateRange') + ' · ' + summary}><CalendarDays aria-hidden="true" />{summary}</Button>
    </PopoverTrigger>
    <PopoverContent align="start" collisionPadding={12} className="tm-date-popover">
      <div className="tm-range-presets">
        {presets.map(({ key }) => <Button key={key} size="sm" variant={value.preset === key ? 'secondary' : 'ghost'}
          onClick={() => { onChange(presetRange(key)); setOpen(false); }}>{t(key)}</Button>)}
      </div>
      <div className="min-w-0">
        <Calendar mode="range" defaultMonth={start} selected={start ? { from: start, to: end } : undefined}
          locale={locale === 'zh-CN' ? zhCN : enUS} weekStartsOn={1} numberOfMonths={1}
          onSelect={(range) => setDraft({
            start: range?.from ? localDay(range.from) : undefined, end: range?.to ? localDay(range.to) : undefined,
            startTime: draft.startTime, endTime: draft.endTime,
          })} />
        <form className="tm-range-time" onSubmit={(event) => {
          event.preventDefault();
          if (valid) { onChange({ ...draft, end: draft.end ?? draft.start, preset: undefined }); setOpen(false); }
        }}>
          <label>{t('rangeStart')}<Input type="time" aria-label={t('startTime')} value={draft.startTime ?? ''} disabled={!draft.start}
            onChange={(event) => setDraft({ ...draft, startTime: event.target.value || undefined })} /></label>
          <label>{t('rangeEnd')}<Input type="time" aria-label={t('endTime')} value={draft.endTime ?? ''} disabled={!draft.start}
            onChange={(event) => setDraft({ ...draft, endTime: event.target.value || undefined })} /></label>
          <div className="tm-inline justify-end">
            <Button type="button" variant="ghost" size="sm" onClick={() => setOpen(false)}>{t('cancel')}</Button>
            <Button type="submit" size="sm" disabled={!valid}>{t('applyRange')}</Button>
          </div>
        </form>
      </div>
    </PopoverContent>
  </Popover>;
}
