import { useEffect, useId, useLayoutEffect, useRef, useState, type ComponentProps } from 'react';
import { leadTimes, type AutoChange, type AutoView } from '../../shared/codexAuto.js';
import { resetPending, sameResetScope, type ResetView } from '../../shared/codexReset.js';
import { useAutoRefresh } from '../hooks/useAutoRefresh.js';
import { useI18n } from '../i18n/index.js';
import { resetDateLabel } from './CodexResetAction.js';
import { clearSaveFailure, showToast } from './toast.js';
import { Choice } from './ui/choice.js';
import { Switch } from './ui/switch.js';
import { ControlTooltip } from './ui/tooltip.js';

const checkMessages = {
  paused: 'resetAutoPaused', needsLogin: 'autoNeedsLogin', missingDetails: 'resetMissingDetails',
  succeeded: 'resetSucceeded', nothingToReset: 'resetNothingToDo', noCredit: 'resetUnavailableCard',
  uncertain: 'resetUncertain', unavailable: 'resetNetworkUnavailable', unsupportedCLI: 'resetUnsupported',
} as const;

type Placement = ComponentProps<typeof Choice>['content'];

function viewport(block: HTMLElement) {
  let top = 0, bottom = window.innerHeight;
  for (let node = block.parentElement; node; node = node.parentElement) {
    if (getComputedStyle(node).overflowY === 'visible') continue;
    const bounds = node.getBoundingClientRect();
    const start = bounds.top + node.clientTop;
    top = Math.max(top, start);
    bottom = Math.min(bottom, start + node.clientHeight);
  }
  return { top, bottom };
}

// Report visibility *before* scrolling. A change must never resume after revealing a warning.
function reveal(block: HTMLElement) {
  const { top, bottom } = viewport(block);
  const area = block.getBoundingClientRect();
  if (area.top >= top && area.bottom <= bottom) return true;
  block.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' });
  return false;
}

function placeMenu(block: HTMLElement, trigger: HTMLElement): Placement {
  const gap = 4, height = 168, minHeight = 88; // One 32px row, two 24px scroll arrows and padding.
  const { top, bottom } = viewport(block);
  let area = block.getBoundingClientRect();
  const width = trigger.getBoundingClientRect().width;
  const space = () => Math.max(area.top - top, bottom - area.bottom) - gap;
  if (space() < minHeight && area.left < width + gap && window.innerWidth - area.right < width + gap) {
    block.scrollIntoView({ block: 'end', behavior: 'instant' });
    area = block.getBoundingClientRect();
    if (space() < minHeight) {
      // A single-column window has no provider rail. Reserve only the missing width.
      block.style.marginLeft = Math.ceil(width + gap - area.left) + 'px';
      reveal(block);
      area = block.getBoundingClientRect();
    }
  }
  const anchor = trigger.getBoundingClientRect();
  const above = area.top - top - gap;
  const below = bottom - area.bottom - gap;
  const leftFits = area.left >= width + gap;
  const rightFits = window.innerWidth - area.right >= width + gap;
  const lateral = space() < minHeight && (leftFits || rightFits);
  const side = lateral ? (leftFits ? 'left' : 'right') : (above >= below || above >= height ? 'top' : 'bottom');
  const sideOffset = side === 'left' ? anchor.left - area.left : side === 'right' ? area.right - anchor.right
    : side === 'top' ? anchor.top - area.top : area.bottom - anchor.bottom;
  const available = Math.min(height, lateral ? bottom - top - 2 * gap : space());
  const alignOffset = lateral
    ? Math.max(top + gap - anchor.top, Math.min(0, bottom - anchor.top - available - gap))
    : Math.max(gap - anchor.left, Math.min(0, window.innerWidth - anchor.right - gap));
  return { side, sideOffset: sideOffset + gap, alignOffset, avoidCollisions: false, collisionPadding: 0,
    style: { maxHeight: 'min(var(--radix-select-content-available-height), ' + available + 'px)' } };
}

export function CodexAutoSettings({ manual }: { manual?: ResetView }) {
  const { t, locale } = useI18n();
  const api = window.tokenMeter.codexAuto;
  const id = useId();
  const section = useRef<HTMLDivElement>(null);
  const lead = useRef<HTMLButtonElement>(null);
  const toggle = useRef<HTMLButtonElement>(null);
  const [view, setView] = useState<AutoView>();
  const [saving, setSaving] = useState(false);
  const [checking, setChecking] = useState(false);
  const [open, setOpen] = useState(false);
  const [placement, setPlacement] = useState<Placement>();
  const [compact, setCompact] = useState(false);
  const [changed, setChanged] = useState(false);
  const sequence = useRef(0);
  const sending = useRef(false);
  const origin = useRef<HTMLButtonElement | null>(null);
  const settings = view?.settings;
  const writable = view?.status === 'ready' && !!view.revision && !saving && !checking;

  function receive(result: AutoView, token: number) {
    // A definitive receipt is delivered only once, even if its panel unmounted.
    if (result.rejected) {
      const { enabled } = result.rejected;
      showToast('error', t(enabled === undefined ? 'autoLeadFailed' : enabled ? 'autoOnFailed' : 'autoOffFailed'),
        'reset', { returnFocus: origin.current });
    } else if (result.saved) clearSaveFailure();
    if (token !== sequence.current) return;
    if (!result.pending) origin.current = null;
    setSaving(false);
    setChecking(false);
    setView(result);
  }

  const reload = useAutoRefresh(async () => {
    if (sending.current || document.hidden) return;
    const token = ++sequence.current;
    const next = await api.read().catch((): AutoView => ({ status: 'offline', settings, pending: view?.pending }));
    receive(next, token);
  }, { intervalMs: view?.pending ? 3_000 : 15_000 });

  useEffect(() => {
    function resume() {
      if (sending.current || document.hidden) return;
      setChecking(true);
      void reload();
    }
    function onVisibility() {
      if (!document.hidden && !sending.current) setChecking(true);
    }
    window.addEventListener('focus', resume);
    window.addEventListener('online', resume);
    window.addEventListener('offline', resume);
    document.addEventListener('visibilitychange', onVisibility);
    return () => {
      sequence.current++;
      window.removeEventListener('focus', resume);
      window.removeEventListener('online', resume);
      window.removeEventListener('offline', resume);
      document.removeEventListener('visibilitychange', onVisibility);
    };
  }, [reload]);

  async function save(change: AutoChange) {
    if (!view?.revision || !writable || sending.current || !riskVisible()) return;
    sending.current = true;
    origin.current = change.enabled === undefined ? lead.current : toggle.current;
    const token = ++sequence.current;
    setSaving(true);
    const result = await api.set(view.revision, change).catch((): AutoView => ({ status: 'uncertain', settings, pending: change }));
    sending.current = false;
    receive(result, token);
  }

  const editing = useRef(settings);
  useLayoutEffect(() => {
    if (!open) return;
    const same = sameResetScope(editing.current?.scope, settings?.scope);
    if (!same || !writable || editing.current?.leadMinutes !== settings?.leadMinutes) {
      setOpen(false);
      if (same && writable) setChanged(true);
    }
  }, [settings, writable, open]);
  useEffect(() => {
    if (!changed) return;
    const timeout = window.setTimeout(() => setChanged(false), 4000);
    return () => window.clearTimeout(timeout);
  }, [changed]);

  const now = Date.now();
  const computer = settings?.executorName ?? '';
  const help = t(settings?.enabled ? 'autoHelpOn' : 'autoHelpOff', { computer }) + t('autoRequirements');
  const duration = (count: number) => count === 60 ? t('autoHour') : t('autoMinutes', { count });
  const verified = manual?.scope && manual.scope.source === settings?.scope.source &&
    ['ready', 'empty', 'missingDetails', 'missingReading', 'stale'].includes(manual.status);
  const sameAccount = Boolean(verified && sameResetScope(manual?.scope, settings?.scope) &&
    manual?.accountLabel && (manual.accountLabel !== 'Codex' || settings?.accountLabel === 'Codex'));
  const different = verified && manual.scope?.account !== settings?.scope.account && manual.accountLabel === settings?.accountLabel;
  const closeRisk = settings?.closeRiskComputer;
  const confirmed = settings?.enabledConfirmed && settings.leadConfirmed;
  const card = settings?.card;
  const local = settings?.localExecutor && sameResetScope(manual?.scope, settings.scope) ? manual : undefined;
  const reading = local?.reading;
  const newer = reading && reading.fetchedAt <= now && (!card || reading.fetchedAt >= card.checkedAt);
  const fresh = card && now >= card.checkedAt && now - card.checkedAt < 120_000;
  const expiry = resetPending(local) ? undefined : newer
    ? local?.status === 'ready' ? reading.expiries.find(value => value > now) : undefined
    : fresh ? card.expiresAt : undefined;
  const near = view?.status === 'ready' && expiry && expiry > now && expiry - now <= 60 * 60_000 &&
    (!settings?.enabled || expiry - now > settings.leadMinutes * 60_000);
  const [, updateTime] = useState(now);
  useEffect(() => {
    if (!expiry || !settings || expiry <= now) return;
    const next = Math.min(now + 60_000, ...[expiry, expiry - 60 * 60_000, expiry - settings.leadMinutes * 60_000,
      card && !newer ? card.checkedAt + 120_000 : 0].filter(at => at > now));
    const timer = window.setTimeout(() => updateTime(Date.now()), Math.max(0, next - Date.now()));
    return () => window.clearTimeout(timer);
  }, [card, expiry, newer, now, settings]);

  const unavailable = view?.status === 'unsupportedSource' ? t('autoUpgrade', { source: t('localDevice') })
    : view?.status === 'unauthorized' ? t('autoUnauthorized') : view?.status === 'conflict' ? t('autoConflict')
    : view?.status === 'needsLogin' ? t('resetNeedsLogin') : t('autoUnavailable');
  const warnings: string[] = [];
  if (closeRisk) warnings.push(t('autoOffUnconfirmed', { computer: closeRisk }));
  if (view?.pending) warnings.push(t(view.pending.enabled === false ? 'autoOffChecking' : 'autoChecking', { computer }));
  if (settings && view?.status !== 'ready') {
    const time = resetDateLabel(settings.readAt, now, locale, 'short');
    if (view?.status === 'offline') warnings.push(t('autoOffline', { time }));
    else {
      if (view?.status !== 'uncertain') warnings.push(unavailable);
      warnings.push(t('autoCached', { time }));
    }
  } else if (settings && !confirmed && (!closeRisk || settings.enabled)) {
    warnings.push(t('autoUnconfirmed', { computer }));
  }
  if (near) warnings.push(t(settings?.enabled ? 'autoLeadWarning' : 'autoEnableWarning'));
  const risk = warnings.join('\n');
  const blockedPress = useRef(false);
  function riskVisible() {
    return !risk || (!!section.current && reveal(section.current));
  }

  useLayoutEffect(() => {
    const node = section.current;
    if (!node) return;
    const layout = () => {
      if (!open || !risk) node.style.marginLeft = '';
      if (risk) reveal(node);
      if (open) setPlacement(risk && lead.current ? placeMenu(node, lead.current) : undefined);
      const font = parseFloat(getComputedStyle(node).fontSize);
      setCompact(node.clientWidth < (locale === 'en' ? 48 : 37) * font);
    };
    layout();
    const observer = new ResizeObserver(layout);
    observer.observe(node);
    const card = node.closest('.qp-reset');
    if (open && card) observer.observe(card);
    window.addEventListener('resize', layout);
    return () => {
      observer.disconnect();
      window.removeEventListener('resize', layout);
    };
  }, [open, risk, locale, compact, settings?.scope.source, settings?.scope.account]);

  if (!view) return <div className="auto-loading" aria-busy="true"><span className="reset-skeleton" /></div>;
  if (!settings) return <div className="auto-unavailable">
    <span>{t('autoUseBeforeExpiry')}</span><span role="status">{unavailable}</span>
  </div>;

  const describedBy = id + '-identity ' + id + '-status ' + id + '-help';
  const check = settings.checkStatus;
  let message;
  if (view.status === 'ready' && !closeRisk && settings.enabled && confirmed && check) {
    if (check === 'waiting' && !(newer && !expiry)) {
      message = !newer && settings.waitingForExpiry && expiry && expiry - now > settings.leadMinutes * 60_000
        ? t('resetWaiting', { duration: duration(settings.leadMinutes) }) : t('resetCardAwaiting');
    } else if (Object.hasOwn(checkMessages, check)) {
      message = t(checkMessages[check as keyof typeof checkMessages], { computer });
    }
  }
  const timeControl = <div key="lead" className="auto-lead">
    <span>{t('autoLead')}</span>
    <Choice label={t('autoLead')} className="auto-choice" value={String(settings.leadMinutes)}
      options={leadTimes.map(value => ({ value: String(value), label: duration(value) }))}
      onChange={value => {
        const leadMinutes = leadTimes.find(time => String(time) === value);
        if (leadMinutes && leadMinutes !== settings.leadMinutes) void save({ leadMinutes });
      }}
      open={open && writable}
      onOpenChange={next => {
        if (next && !writable) return;
        if (next) {
          editing.current = settings;
          setChanged(false);
          riskVisible();
        }
        setOpen(next);
      }}
      trigger={{ ref: lead, 'aria-disabled': !writable, 'aria-busy': saving || checking, 'aria-describedby': describedBy,
        onFocus: riskVisible,
        onKeyDown: event => {
          if (event.key.length === 1 && (event.repeat || !riskVisible())) event.preventDefault();
        } }}
      content={{ ...placement, className: 'auto-menu' + (placement ? ' auto-positioned' : '') }} />
  </div>;
  const switchControl = <Switch key="switch" ref={toggle} checked={settings.enabled}
    aria-label={t('autoUseResetCard')} aria-describedby={describedBy} aria-disabled={!writable} aria-busy={saving || checking}
    onFocus={riskVisible}
    onPointerDown={() => { blockedPress.current = !riskVisible(); }}
    onClick={event => {
      if (event.detail && blockedPress.current) event.preventDefault();
      blockedPress.current = false;
    }}
    onKeyDown={event => {
      if ((event.key === ' ' || event.key === 'Enter') && (event.repeat || !riskVisible())) event.preventDefault();
    }}
    onCheckedChange={enabled => void save({ enabled })} />;

  return <div className="auto-section">
    <div key={settings.scope.source + settings.scope.account} ref={section} className="auto-settings" data-compact={compact}>
      <div className="auto-controls">
        <div className="auto-title">
          <ControlTooltip label={help} side="top"><span>{t('autoUseBeforeExpiry')}</span></ControlTooltip>
          <span>{t('autoShared')}</span>
        </div>
        {compact ? [switchControl, timeControl] : [timeControl, switchControl]}
      </div>
      <div className="auto-identity" id={id + '-identity'}>
        <div><span>{t('autoLinked')}</span><span>{sameAccount ? t('autoSameAsManual') : settings.accountLabel}</span>
          {different && <strong>{t('autoDifferent')}</strong>}</div>
        <div><span>{t('autoExecutor')}</span><span>{computer}</span></div>
      </div>
      <div className="auto-status" id={id + '-status'} role="status" aria-atomic="true" aria-busy={checking}>
        {warnings.map(line => <div key={line} className="auto-warning">{line}</div>)}
        {settings.leadMinutes === 5 && <div>{t('autoShortLead')}</div>}
        {message && <div>{message}</div>}
        {changed && sameResetScope(editing.current?.scope, settings.scope) && <div>{t('autoLeadChanged')}</div>}
      </div>
      <span className="sr-only" id={id + '-help'}>{help}</span>
    </div>
  </div>;
}
