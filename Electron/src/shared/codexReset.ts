export interface ResetScope {
  source: string;
  account: string;
}

export function sameResetScope(a?: ResetScope, b?: ResetScope): boolean {
  return !!a && a.source === b?.source && a.account === b.account;
}

export interface ResetReading {
  fetchedAt: number;
  availableCount: number;
  expiries: number[];
}

export const resetStatuses = [
  'ready', 'empty', 'missingDetails', 'missingReading', 'stale', 'prepared', 'disabled', 'paused',
  'needsLogin', 'accountChanged', 'sourceChanged', 'unauthorized', 'unsupportedSource', 'unsupportedCLI',
  'expired', 'quotaChanged', 'noCredit', 'nothingToReset', 'offline', 'unavailable', 'uncertain', 'succeeded'
] as const;
export type ResetStatus = typeof resetStatuses[number];

export interface ResetView {
  status: Exclude<ResetStatus, 'prepared'>;
  scope?: ResetScope;
  accountLabel?: string;
  reading?: ResetReading;
  operationId?: string;
  expiresAt?: number;
  refreshPending?: boolean;
  // On a settled receipt only the original, unreported result needs a toast.
  localRequest?: true;
}

const outcomes = [
  'succeeded', 'nothingToReset', 'noCredit', 'expired', 'quotaChanged', 'accountChanged', 'needsLogin',
  'disabled', 'paused', 'unauthorized', 'unsupportedCLI', 'missingReading', 'unavailable'
] as const satisfies readonly ResetStatus[];
export type ResetOutcome = typeof outcomes[number];

export function isResetOutcome(status: unknown): status is ResetOutcome {
  return outcomes.some(value => value === status);
}

export function resetPending(view?: ResetView) {
  return view?.status === 'uncertain' || (view?.status === 'succeeded' && !!view.refreshPending);
}

export function resetUnsupported(status?: ResetStatus) {
  return status === 'unsupportedSource' || status === 'unsupportedCLI';
}

export function sameResetOperation(a: ResetView | undefined, b: ResetView) {
  return !!a?.operationId && !!a.expiresAt && sameResetScope(a.scope, b.scope)
    && a.operationId === b.operationId && a.expiresAt === b.expiresAt;
}

export function settledReset(view?: ResetView): view is ResetView & {
  scope: ResetScope; operationId: string; expiresAt: number; status: ResetOutcome
} {
  return !!view?.scope && !!view.operationId && !!view.expiresAt && isResetOutcome(view.status) && !resetPending(view);
}

// A read without a receipt can release another client's lock only when the
// source reports a usable, empty or partially known snapshot for that account.
export function mergeResetRead(previous: ResetView | undefined, next: ResetView): ResetView {
  if (!previous || (next.scope && !sameResetScope(previous.scope, next.scope))) return next;
  if (!next.scope && (next.status === 'accountChanged' || next.status === 'sourceChanged')) return next;
  if (sameResetOperation(previous, next) && settledReset(previous) && resetPending(next)) return previous;
  if (resetPending(previous) && previous.localRequest) {
    if (!sameResetOperation(previous, next) || (!next.localRequest && !settledReset(next))
      || (previous.refreshPending && next.status !== 'succeeded')) return previous;
  } else if (resetPending(previous) && !next.localRequest) {
    if (!next.scope) return previous;
    if (previous.refreshPending && next.status === 'uncertain' && previous.operationId === next.operationId) return previous;
    if (!resetPending(next) && (!next.reading || !['ready', 'empty', 'missingDetails'].includes(next.status))) return previous;
  }
  if (!next.scope && resetUnsupported(next.status)) return next;
  return {
    ...next, scope: next.scope ?? previous.scope, accountLabel: next.accountLabel ?? previous.accountLabel,
    reading: next.reading ?? previous.reading
  };
}

export interface ResetSelection {
  status: 'prepared';
  scope: ResetScope;
  accountLabel: string;
  reading: ResetReading;
  operationId: string;
  expiresAt: number;
  validUntil: number;
}

export interface CodexResetAPI {
  read(): Promise<ResetView>;
  refresh(scope?: ResetScope): Promise<ResetView>;
  prepare(scope: ResetScope): Promise<ResetView | ResetSelection>;
  cancel(): Promise<void>;
  submit(scope: ResetScope, operationId: string, confirmed: true): Promise<ResetView>;
  check(scope: ResetScope, operationId: string | undefined, refresh: boolean): Promise<ResetView>;
  acknowledge(scope: ResetScope, operationId: string): Promise<void>;
}
