import { ChevronRight, LoaderCircle } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useEffect, useId, useRef, useState, type ReactNode } from 'react';
import { resetPending, resetUnsupported } from '../../shared/codexReset.js';
import { useCodexReset } from '../hooks/useCodexReset.js';
import { useI18n, type Locale } from '../i18n/index.js';
import { DetailDialog } from './DetailDialog.js';
import { Button } from './ui/button.js';
import { ControlTooltip } from './ui/tooltip.js';
import './codex-reset.css';

function dateLabel(value: number, now: number, locale: Locale, style: 'short' | 'long' | 'confirmation') {
  const date = new Date(value);
  const year = date.getFullYear() === new Date(now).getFullYear() ? undefined : 'numeric';
  if (locale === 'en') {
    const day = new Intl.DateTimeFormat(locale, { year, month: 'short', day: 'numeric' }).format(date);
    const time = new Intl.DateTimeFormat(locale, { hour: 'numeric', minute: '2-digit' }).format(date);
    return day + (style === 'confirmation' ? ' at ' : ', ') + time;
  }
  const day = new Intl.DateTimeFormat(locale, { year, month: 'numeric', day: 'numeric' }).format(date);
  const time = new Intl.DateTimeFormat(locale, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(date);
  if (style === 'short') return day + ' ' + time;
  return (year ? date.getFullYear() + ' 年 ' : '') + (date.getMonth() + 1) + ' 月 ' + date.getDate() + ' 日 ' + time;
}

function TimeParts({ children, remaining }: { children: ReactNode; remaining: string }) {
  return <span className="reset-times">
    <span>{children}</span>
    <span>{remaining}</span>
  </span>;
}

export function CodexResetAction({ providerEnabled, busy, onReadingsChanged }: {
  providerEnabled: boolean;
  busy: boolean;
  onReadingsChanged?: () => Promise<void>;
}) {
  const { locale, t } = useI18n();
  const { view, selection, phase, online, start, cancel, confirm } = useCodexReset(providerEnabled, busy, onReadingsChanged);
  const [now, setNow] = useState(Date.now);
  const [expanded, setExpanded] = useState(false);
  const action = useRef<HTMLButtonElement>(null);
  const account = useRef<HTMLSpanElement>(null);
  const detailsId = useId();
  const { scope, accountLabel, status, reading, refreshPending } = view ?? {};
  const count = reading?.availableCount;
  const expiries = reading?.expiries.filter(value => value > now) ?? [];
  const earliest = expiries[0];
  const unknown = (count ?? 0) - expiries.length;
  const offline = !online || status === 'offline';
  const pending = resetPending(view);
  const checking = phase === 'checking' || phase === 'reading';
  const unsupported = resetUnsupported(status);
  const stale = !!reading && (offline || status === 'stale' || status === 'missingReading' || status === 'unavailable' || status === 'needsLogin'
    || status === 'paused' || status === 'disabled' || !providerEnabled || (status === 'ready' && reading.expiries[0] <= now));
  const canUse = status === 'ready' && !!scope && !!earliest && !!count && !stale;
  const retry = !!view && !pending && !unsupported && !offline && !canUse
    && status !== 'empty' && status !== 'missingDetails' && status !== 'disabled' && status !== 'paused';
  const disabled = !providerEnabled || busy || offline || !!phase || (!pending && !retry && !canUse);
  const label = accountLabel ? t('localDevice') + ' · ' + accountLabel : t('localDevice');

  useEffect(() => { setExpanded(false); }, [scope?.source, scope?.account]);
  useEffect(() => {
    const delay = Math.min(60_000 - Date.now() % 60_000, earliest ? earliest - Date.now() : Infinity);
    const timer = window.setTimeout(() => setNow(Date.now()), Math.max(0, delay));
    return () => window.clearTimeout(timer);
  }, [now, earliest]);

  const date = (at: number, style: 'short' | 'long' | 'confirmation' = 'short') => dateLabel(at, now, locale, style);
  function remaining(at: number, summary = true) {
    const minutes = Math.floor((at - now) / 60_000);
    if (minutes < 1) return t('resetLessMinute');
    const hours = Math.floor(minutes / 60);
    const days = Math.floor(hours / 24);
    const parts = [
      days && t('resetDays', { value: days }),
      hours % 24 && t('resetHours', { value: hours % 24 }),
      !days && minutes % 60 && t('resetMinutes', { value: minutes % 60 })
    ];
    const time = parts.filter(Boolean).join(' ');
    return summary || locale === 'en' ? t('resetLeft', { time }) : time;
  }

  const earliestLabel = t(unknown ? 'resetEarliestKnown' : 'resetEarliest');
  const recorded = t(count === 1 ? 'resetLastOne' : 'resetLastMany', { count: count ?? '' });
  const updated = reading && date(reading.fetchedAt);
  let title: ReactNode;
  let note: ReactNode;
  let tone: 'warn' | 'ok' | undefined;
  if (!view) {
    title = <span className="reset-skeleton" />;
    note = <span className="reset-skeleton" />;
  } else if (refreshPending) {
    title = t('resetUsed');
    tone = 'ok';
    note = t('resetNeedsRefresh') + (updated ? t('resetLastAt', { record: recorded, time: updated }) : '');
  } else if (status === 'uncertain') {
    title = t('resetUnconfirmed');
    tone = 'warn';
    const last = updated ? t(count === 1 ? 'resetRecordOne' : 'resetRecordMany', { time: updated, count: count ?? '' }) : '';
    note = last + t(offline ? 'resetCheckOnline' : checking ? 'resetCheckingRequest' : 'resetRequestUnknown');
  } else if (unsupported) {
    title = t('resetOldVersion');
    note = t(status === 'unsupportedCLI' ? 'resetUpdateCLI' : 'resetUpdateSource');
  } else if (stale && updated) {
    title = (offline ? t('resetOffline') + ' · ' : '') + recorded;
    tone = 'warn';
    const stamp = t('resetUpdatedAt', { time: updated });
    note = earliest ? <TimeParts remaining={earliestLabel + ' ' + (locale === 'en' ? date(earliest) : t('resetExpires', { date: date(earliest) }))}>
      {stamp}
    </TimeParts> : stamp;
  } else if (count === undefined) {
    title = t('resetMissing');
    note = t(status === 'needsLogin' ? 'resetNeedsLogin' : 'resetCheckLogin');
  } else {
    title = t('resetCount', { count });
    const absolute = earliest ? date(earliest, 'long') : '';
    note = !count ? t('resetEmpty') : !earliest ? t('resetNoExpiry') : <>
      {locale === 'en' && <span className="reset-expiry-label">{earliestLabel} </span>}
      <TimeParts remaining={remaining(earliest)}>
        {locale === 'en' ? absolute : earliestLabel + ' ' + t('resetExpires', { date: absolute })}
      </TimeParts>
    </>;
  }

  const expandable = !!scope && !!count && !!earliest && (count > 1 || pending || unsupported);
  const secondary = pending || retry;
  const idleLabel = t(refreshPending ? 'refresh' : pending ? 'resetCheckStatus' : retry ? 'retry' : 'resetUseOne');
  const progress = phase === 'submitting' ? t('resetUsing') : t('resetPreparing');

  return <>
    <div className="qp-card-head">
      <h3>{t('resetCard')}</h3>
      <ControlTooltip label={<span className="reset-full-account">{label}</span>} side="top">
        <span ref={account} className="reset-account" tabIndex={0}>{label}</span>
      </ControlTooltip>
    </div>
    <div className="reset-manual">
      <div className="reset-row">
        <div className="reset-summary" aria-live="polite" aria-atomic="true">
          <div className="reset-count" data-tone={tone}>
            {expandable ? <Button variant="ghost" type="button" className="reset-toggle" aria-expanded={expanded}
              aria-controls={expanded ? detailsId : undefined} onClick={() => setExpanded(!expanded)}>
              {title}<ChevronRight className="size-3.5" aria-hidden="true" />
            </Button> : title}
          </div>
          <div className="reset-note">{note}</div>
        </div>
        {!(status === 'uncertain' && offline) && <Button ref={action} type="button" size="sm"
          variant={secondary ? 'outline' : 'default'} className="reset-action"
          disabled={disabled && phase !== 'submitting'} aria-disabled={disabled} aria-busy={!!phase}
          onClick={() => { if (!disabled) void start(retry); }}>
          <span>{phase && <LoaderCircle className="size-3.5 spin" aria-hidden="true" />}{phase ? progress : idleLabel}</span>
          <span aria-hidden="true">{secondary ? t('resetCheckStatus') : t('resetUseOne')}</span>
          <span aria-hidden="true"><LoaderCircle className="size-3.5" />{t('resetPreparing')}</span>
          <span aria-hidden="true">{secondary ? t('refresh') : <><LoaderCircle className="size-3.5" />{t('resetUsing')}</>}</span>
          {secondary && <span aria-hidden="true">{t('retry')}</span>}
        </Button>}
      </div>
      {expanded && expandable && <div id={detailsId} className="reset-details">
        {expiries.map((expiry, index) => <div key={index} className="reset-item">
          <span>#{index + 1}</span>
          <span><span className="reset-date-short">{t('resetExpires', { date: date(expiry) })}</span>
            <span className="reset-date-long">{t('resetExpires', { date: date(expiry, 'long') })}</span></span>
          <span>{remaining(expiry, false)}</span>
        </div>)}
        {unknown > 0 && <span>{t(unknown === 1 ? 'resetUnknownOne' : 'resetUnknownMany', { count: unknown })}</span>}
      </div>}
    </div>
    <Dialog.Root open={!!selection} onOpenChange={open => { if (!open) cancel(); }}>
      <DetailDialog title={t('resetConfirmTitle')} className="reset-dialog" overlayClassName="reset-scrim"
        onCloseAutoFocus={event => {
          event.preventDefault();
          (action.current && !action.current.disabled ? action.current : account.current)?.focus();
        }}>
        {selection && <>
          <dl className="reset-fields">
            <div><dt>{t('resetAccount')}</dt><dd>{selection.accountLabel}</dd></div>
            <div><dt>{t('resetSelected')}</dt><dd>
              <TimeParts remaining={remaining(selection.expiresAt)}>
                {t('resetExpires', { date: date(selection.expiresAt, 'confirmation') })}
              </TimeParts>
            </dd></div>
          </dl>
          <p className="reset-consequence">{t('resetConfirmNote')}</p>
          <div className="reset-confirm">
            <Dialog.Close asChild><Button type="button" variant="outline" size="sm">{t('cancel')}</Button></Dialog.Close>
            <Button type="button" size="sm" disabled={disabled || selection.validUntil <= now || selection.expiresAt <= now}
              onClick={event => { if (event.isTrusted) void confirm(); }}>{t('resetConfirm')}</Button>
          </div>
        </>}
      </DetailDialog>
    </Dialog.Root>
  </>;
}
