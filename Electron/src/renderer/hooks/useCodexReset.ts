import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import {
  mergeResetRead, resetPending, sameResetOperation, sameResetScope, settledReset,
  type ResetSelection, type ResetStatus, type ResetView
} from '../../shared/codexReset.js';
import { showToast } from '../components/toast.js';
import { useI18n } from '../i18n/index.js';
import { useAutoRefresh } from './useAutoRefresh.js';

type Phase = 'preparing' | 'submitting' | 'checking' | 'reading';

export function useCodexReset(providerEnabled: boolean, busy: boolean, onReadingsChanged?: () => Promise<void>) {
  const api = window.tokenMeter.codexReset;
  const { t } = useI18n();
  const [online, setOnline] = useState(navigator.onLine);
  const [view, setView] = useState<ResetView>();
  const [selection, setSelection] = useState<ResetSelection>();
  const [phase, setPhase] = useState<Phase>();
  const sequence = useRef(0);
  const active = useRef<Phase | undefined>(undefined);
  const blocked = busy || !providerEnabled;
  const mounted = useRef(false);
  const wasBlocked = useRef(blocked);
  const announced = useRef<ResetView | undefined>(undefined);

  function setActivity(step?: Phase) {
    active.current = step;
    setPhase(step);
  }

  function begin(step?: Phase) {
    setActivity(step);
    return ++sequence.current;
  }

  function cancel() {
    begin();
    setSelection(undefined);
    void api.cancel();
  }

  function feedback(status: ResetStatus) {
    if (status === 'succeeded' || status === 'nothingToReset') {
      showToast('ok', t(status === 'succeeded' ? 'resetDone' : 'resetNotNeeded'), 'reset');
      return;
    }
    const key = status === 'accountChanged' || status === 'sourceChanged' ? 'resetChanged'
      : status === 'needsLogin' ? 'resetLoginAgain'
      : status === 'noCredit' || status === 'empty' ? 'resetCardGone'
      : status === 'unsupportedCLI' ? 'resetUpdateCLI'
      : status === 'unsupportedSource' ? 'resetUpdateSource'
      : status === 'offline' || status === 'unavailable' || status === 'missingReading' ? 'resetCheckFailed' : 'operationFailed';
    showToast('error', t(key), 'reset');
  }

  const read = () => api.read().catch((): ResetView => ({ status: 'unavailable' }));

  // A scoped read can also deliver the result of an operation completed while
  // the page was closed. Acknowledging it only retires that particular notice.
  async function acceptRead(previous: ResetView | undefined, latest: ResetView, version: number): Promise<ResetView> {
    const next = mergeResetRead(previous, latest);
    if (version !== sequence.current || document.hidden) return next;
    const loggedOut = !latest.scope && latest.status === 'needsLogin' && previous?.status === 'needsLogin' && previous.localRequest;
    const notice = loggedOut ? previous : latest;
    if (!settledReset(notice) || (!loggedOut && !sameResetOperation(next, notice))
      || (settledReset(previous) && !sameResetOperation(previous, notice))) return next;
    if (notice.localRequest && !sameResetOperation(announced.current, notice)) {
      announced.current = notice;
      feedback(notice.status);
    }
    // Keep the old action disabled between acknowledging a notice and
    // obtaining the next actionable snapshot, including during auto-refresh.
    const recovering = !!view && !active.current;
    if (recovering) setActivity('reading');
    try {
      await api.acknowledge(notice.scope, notice.operationId);
      if (version !== sequence.current) return next;
      void onReadingsChanged?.();
      return loggedOut ? next : mergeResetRead(next, await read());
    } catch {
      return next;
    } finally {
      if (recovering && version === sequence.current) setActivity();
    }
  }

  async function finish(request: ResetView, result: ResetView, version: number) {
    const { scope, operationId } = request;
    if (version !== sequence.current || !scope) return;
    if (!operationId) {
      const updated = mergeResetRead(request, result);
      setView(updated);
      if (!resetPending(updated) && sameResetScope(scope, updated.scope)) void onReadingsChanged?.();
      return;
    }
    if (!sameResetOperation(request, result) || (request.refreshPending && result.status !== 'succeeded')
      || (!resetPending(result) && !settledReset(result))) {
      setView(request);
      return;
    }
    if (resetPending(result)) {
      setView(mergeResetRead(request, result));
      return;
    }
    if (!request.localRequest) void onReadingsChanged?.();
    const next = await acceptRead(result, await read(), version);
    if (version === sequence.current) setView(next);
  }

  async function check(request: ResetView, refresh: boolean) {
    if (!request.scope || !navigator.onLine || !resetPending(request)) return;
    const version = begin('checking');
    try {
      const result = await api.check(request.scope, request.operationId, refresh).catch(() => request);
      await finish(request, result, version);
    } finally {
      if (version === sequence.current) begin();
    }
  }

  const reload = useAutoRefresh(async () => {
    if (!mounted.current || active.current || busy) return;
    const version = ++sequence.current;
    const next = await acceptRead(view, await read(), version);
    if (version !== sequence.current) return;
    if (selection) {
      if (next.status === 'ready' && sameResetScope(selection.scope, next.scope)
        && navigator.onLine && Date.now() < Math.min(selection.validUntil, selection.expiresAt)
        && next.reading && (next.reading.fetchedAt < selection.reading.fetchedAt
          || next.reading.expiries[0] === selection.expiresAt)) return;
      cancel();
      if (next.scope && !sameResetScope(selection.scope, next.scope)) feedback('accountChanged');
    }
    setView(next);
    if (resetPending(next) && next.operationId && navigator.onLine && !blocked && next.scope) {
      await check(next, false);
    } else if (resetPending(view) && !view?.localRequest && !resetPending(next) && sameResetScope(view?.scope, next.scope)) {
      void onReadingsChanged?.();
    }
  }, { intervalMs: 30_000 });

  useLayoutEffect(() => {
    if (blocked && (active.current === 'preparing' || selection)) cancel();
    if (wasBlocked.current && !blocked) void reload();
    wasBlocked.current = blocked;
  }, [blocked, reload]);

  useLayoutEffect(() => {
    mounted.current = true;
    return () => {
      mounted.current = false;
      sequence.current++;
      void api.cancel();
    };
  }, [api]);

  useEffect(() => {
    const connectivity = () => {
      setOnline(navigator.onLine);
      if (!navigator.onLine && (active.current === 'preparing' || selection)) {
        cancel();
        feedback('offline');
      }
      if (navigator.onLine) void reload();
    };
    const visibility = () => {
      if (document.hidden && (active.current === 'preparing' || selection)) cancel();
    };
    window.addEventListener('online', connectivity);
    window.addEventListener('offline', connectivity);
    window.addEventListener('focus', reload);
    document.addEventListener('visibilitychange', visibility);
    return () => {
      window.removeEventListener('online', connectivity);
      window.removeEventListener('offline', connectivity);
      window.removeEventListener('focus', reload);
      document.removeEventListener('visibilitychange', visibility);
    };
  }, [selection, reload, t]);

  useEffect(() => {
    if (!selection) return;
    const timer = window.setTimeout(() => {
      cancel();
      void reload();
    }, Math.min(selection.validUntil, selection.expiresAt) - Date.now());
    return () => window.clearTimeout(timer);
  }, [selection, reload]);

  async function start(retry: boolean) {
    if (active.current || blocked || selection || !navigator.onLine || !view) return;
    if (resetPending(view)) return check(view, !!view.refreshPending);
    const prepare = !retry;
    if (prepare && (view.status !== 'ready' || !view.scope || !view.reading?.expiries[0] || view.reading.expiries[0] <= Date.now())) return;
    const version = begin(prepare ? 'preparing' : 'reading');
    try {
      const result = prepare && view.scope ? await api.prepare(view.scope) : await api.refresh(view.scope);
      if (version !== sequence.current) return;
      if (result.status === 'prepared') {
        if (!prepare || !sameResetScope(view.scope, result.scope) || !navigator.onLine || document.hidden
          || Date.now() >= Math.min(result.expiresAt, result.validUntil)) {
          cancel();
          return;
        }
        setView({ scope: result.scope, status: 'ready', accountLabel: result.accountLabel, reading: result.reading });
        setSelection(result);
        return;
      }
      if (!prepare && settledReset(result)) {
        const next = await acceptRead(view, result, version);
        if (version === sequence.current) setView(next);
        return;
      }
      setView(mergeResetRead(view, result));
      if (resetPending(result)) return;
      if (!prepare && result.reading) void onReadingsChanged?.();
      if (prepare || !result.reading || result.status === 'unavailable') feedback(result.status);
    } catch {
      if (version === sequence.current) {
        cancel();
        feedback('unavailable');
      }
    } finally {
      if (version === sequence.current) begin();
    }
  }

  async function confirm() {
    if (active.current || !selection || blocked || !sameResetScope(selection.scope, view?.scope)
      || !navigator.onLine || Date.now() >= Math.min(selection.validUntil, selection.expiresAt)) return;
    const version = begin('submitting');
    setSelection(undefined);
    const pending: ResetView = { status: 'uncertain', localRequest: true, scope: selection.scope,
      operationId: selection.operationId, accountLabel: selection.accountLabel, reading: selection.reading, expiresAt: selection.expiresAt };
    try {
      const result = await api.submit(selection.scope, selection.operationId, true).catch(() => pending);
      if (version !== sequence.current) return;
      if (!result.scope && !result.operationId && ['expired', 'sourceChanged', 'unavailable', 'offline'].includes(result.status)) {
        feedback(result.status);
        setView(mergeResetRead(view, result));
        return;
      }
      await finish(pending, result, version);
      if (version === sequence.current && result.status === 'uncertain' && navigator.onLine) await check(pending, false);
    } finally {
      if (version === sequence.current) begin();
    }
  }

  return { view, selection, phase, online, start, cancel, confirm };
}
