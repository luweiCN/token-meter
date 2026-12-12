import { app, ipcMain, net, type BrowserWindow, type IpcMainInvokeEvent } from 'electron';
import { randomUUID } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  isResetOutcome, mergeResetRead, resetPending, sameResetOperation, sameResetScope, settledReset,
  type ResetOutcome, type ResetScope, type ResetSelection, type ResetStatus, type ResetView
} from '../shared/codexReset.js';
import { isDeviceID, isRecord } from '../shared/pairing.js';
import { codexInstallation, isResetID, localResetSource, runReset } from './codexResetCLI.js';
import { isDashboardURL } from './devicePairing.js';

interface ResetOperation extends ResetView {
  scope: ResetScope;
  operationId: string;
  expiresAt: number;
  status: 'uncertain' | ResetOutcome;
}

interface ResetRecord {
  view: ResetOperation;
  installation?: string;
}

function validScope(scope: unknown): scope is ResetScope {
  return isRecord(scope) && Object.keys(scope).length === 2 && isDeviceID(scope.source) && isDeviceID(scope.account);
}

function pendingPath(scope: ResetScope) {
  return join(app.getPath('userData'), 'codex-reset', scope.source + '-' + scope.account + '.json');
}

function loadOperation(scope: ResetScope): ResetRecord | undefined {
  let value: unknown;
  try {
    value = JSON.parse(readFileSync(pendingPath(scope), 'utf8'));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return;
    throw new Error('Cannot read pending reset');
  }
  if (!isRecord(value) || !validScope(value.scope) || !sameResetScope(scope, value.scope)
    || !isResetID(value.operationId) || typeof value.expiresAt !== 'number' || !Number.isFinite(value.expiresAt)
    || (value.status !== 'uncertain' && !isResetOutcome(value.status))
    || (value.refreshPending !== undefined && typeof value.refreshPending !== 'boolean')) throw new Error('Invalid pending reset');
  const { reading } = value;
  const refreshPending = value.status === 'succeeded' && value.refreshPending !== false;
  const view: ResetOperation = {
    scope, operationId: value.operationId, expiresAt: value.expiresAt, status: value.status, refreshPending,
    localRequest: value.status === 'succeeded' && !refreshPending && value.refreshed === true ? undefined : true,
    reading: isRecord(reading) && typeof reading.fetchedAt === 'number' && typeof reading.availableCount === 'number'
      && Array.isArray(reading.expiries) && reading.expiries.every(Number.isFinite)
      ? { fetchedAt: reading.fetchedAt, availableCount: reading.availableCount, expiries: reading.expiries } : undefined
  };
  return { view, installation: typeof value.installation === 'string' ? value.installation : undefined };
}

function saveOperation({ scope, operationId, expiresAt, status, reading, refreshPending, localRequest }: ResetOperation, installation?: string) {
  const path = pendingPath(scope);
  const temp = path + '.' + randomUUID();
  mkdirSync(join(app.getPath('userData'), 'codex-reset'), { recursive: true, mode: 0o700 });
  try {
    const refreshed = status === 'succeeded' && !refreshPending && !localRequest;
    writeFileSync(temp, JSON.stringify({ scope, operationId, expiresAt, status, reading, refreshPending, refreshed, installation }),
      { mode: 0o600, flag: 'wx', flush: true });
    renameSync(temp, path);
  } finally {
    rmSync(temp, { force: true });
  }
}

const unavailable: ResetView = { status: 'unavailable' };

function withoutAccount(status: ResetStatus): ResetView {
  if (status === 'ready' || status === 'prepared' || status === 'succeeded' || status === 'uncertain') return unavailable;
  return { status };
}

export function registerCodexReset(mainWindow: () => BrowserWindow | null) {
  let current: ResetView | undefined;
  let selection: { view: ResetSelection; secret: string } | undefined;
  let expiry: NodeJS.Timeout | undefined;
  let generation = 0;
  const sending = new Set<string>();
  const refreshing = new Map<string, Promise<ResetView>>();
  const unsaved = new Map<string, ResetOperation>();
  let unsupported: { source: string; installation?: string } | undefined;
  let owner: BrowserWindow | null = null;

  function discard() {
    generation++;
    selection = undefined;
    clearTimeout(expiry);
  }

  function operationFor(scope: ResetScope): ResetRecord | undefined {
    const saved = loadOperation(scope);
    if (!saved) return;
    const memory = unsaved.get(pendingPath(scope));
    const operation = memory && sameResetOperation(memory, saved.view) ? memory : saved.view;
    const accountLabel = sameResetScope(current?.scope, scope) ? current?.accountLabel : undefined;
    return { view: { ...operation, accountLabel }, installation: saved.installation };
  }

  function forget(operation: ResetOperation) {
    const path = pendingPath(operation.scope);
    rmSync(path, { force: true });
    unsaved.delete(path);
    // An in-flight read may still hold the acknowledged record.
    generation++;
    if (sameResetOperation(current, operation)) current = undefined;
  }

  function authorize(event: IpcMainInvokeEvent) {
    const frame = event.senderFrame;
    const window = mainWindow();
    if (!window || event.sender !== window.webContents || !frame || frame !== event.sender.mainFrame
      || !isDashboardURL(frame.url, app.getAppPath(), process.env.VITE_DEV_SERVER_URL)) {
      throw new Error('Invalid reset caller');
    }
    if (owner === window) return;
    owner = window;
    const reset = () => {
      discard();
      current = undefined;
    };
    window.webContents.on('render-process-gone', reset);
    window.webContents.on('did-start-navigation', details => {
      if (details.isMainFrame && !details.isSameDocument) reset();
    });
    window.once('closed', () => {
      owner = null;
      reset();
    });
  }

  async function read(expected?: ResetScope, refresh = false): Promise<ResetView> {
    // A retry or scoped check supersedes older background reads.
    if (refresh || expected) {
      if (selection) return unavailable;
      generation++;
    }
    const version = generation;
    const source = await localResetSource();
    if (version !== generation || !source) return unavailable;
    if (expected && source !== expected.source) return { status: 'sourceChanged' };
    // When a notice was just acknowledged the UI can still show its last
    // reading. Rediscover the login before using that scope for a refresh.
    const result = await runReset({ action: 'read', account: current?.scope ? expected?.account : undefined });
    if (version !== generation) return unavailable;
    const scope = result.account && { source, account: result.account };
    if (expected && scope && !sameResetScope(scope, expected)) return { status: 'accountChanged' };
    if (!scope) {
      discard();
      const failure = withoutAccount(result.status);
      current = mergeResetRead(current, failure);
      return failure;
    }
    if (refresh && (await localResetSource() !== source || version !== generation
      || (expected && current?.scope && !sameResetScope(current.scope, expected)))) return unavailable;
    const record = operationFor(scope);
    let saved = record?.view;
    const canRefresh = !saved && !result.operationId && (['ready', 'empty', 'missingReading', 'missingDetails', 'stale'].includes(result.status)
      || (result.status === 'succeeded' && result.refreshPending));
    const refreshed = refresh && canRefresh
      ? await runReset({ action: 'read', refresh: true, account: scope.account }) : result;
    if (version !== generation) return unavailable;
    // A refresh can resolve another device's receipt. Only a separate read
    // can tell us whether the new snapshot is actionable.
    const data = refreshed.status === 'succeeded' && !refreshed.refreshPending && refreshed.account === scope.account && !saved
      ? await runReset({ action: 'read', account: scope.account }) : refreshed;
    if (version !== generation) return unavailable;
    if (data.account !== scope.account) {
      discard();
      if (data.account) current = undefined;
      return data.account ? { status: 'accountChanged' } : withoutAccount(data.status);
    }
    const { accountLabel, reading, operationId, expiresAt } = data;
    let status = data.status;
    if (status === 'prepared' || (status === 'succeeded' && !data.refreshPending)) status = 'unavailable';
    if (status === 'ready' && (!reading?.availableCount || !(reading.expiries[0] > Date.now()))) status = 'stale';
    const rejected = unsupported;
    if (saved?.status === 'unsupportedCLI' || (!saved && status === 'ready' && rejected?.source === source)) {
      const installation = await codexInstallation();
      if (version !== generation) return unavailable;
      if (saved) {
        // Status reads report historical schema failures. Never attribute one
        // to the program installed today without the original fingerprint.
        if (installation && installation === record?.installation) unsupported = { source, installation };
        else saved = { ...saved, localRequest: undefined };
      } else if (installation === rejected?.installation) status = 'unsupportedCLI';
      else if (unsupported === rejected) unsupported = undefined;
    }
    const next = mergeResetRead(current, saved ? { ...saved, accountLabel: accountLabel ?? saved.accountLabel } : {
      scope, accountLabel, reading, status, refreshPending: status === 'succeeded',
      ...(status === 'uncertain' || status === 'succeeded' ? { operationId, expiresAt } : {})
    });
    if (selection && (!sameResetScope(scope, selection.view.scope) || next.status !== 'ready' || !net.isOnline()
      || (reading && reading.fetchedAt >= selection.view.reading.fetchedAt && reading.expiries[0] !== selection.view.expiresAt))) discard();
    current = next;
    return next;
  }

  async function prepare(scope: ResetScope): Promise<ResetView | ResetSelection> {
    if (sending.has(pendingPath(scope)) || selection || current?.status !== 'ready' || !sameResetScope(scope, current.scope)
      || !current.reading?.expiries[0] || current.reading.expiries[0] <= Date.now()) return unavailable;
    const version = ++generation;
    const [source, installation] = await Promise.all([localResetSource(), codexInstallation()]);
    if (version !== generation || operationFor(scope)) return unavailable;
    if (source !== scope.source) return { status: source ? 'sourceChanged' : 'unavailable' };
    if (!net.isOnline()) return { status: 'offline' };
    const result = await runReset({ action: 'prepare', account: scope.account });
    if (version !== generation) return unavailable;
    const after = await localResetSource();
    if (version !== generation || !sameResetScope(current?.scope, scope) || current?.status !== 'ready') return unavailable;
    if (after !== source) return { status: after ? 'sourceChanged' : 'unavailable' };
    if (!net.isOnline()) return { status: 'offline' };
    const { account, accountLabel, reading, operationId, expiresAt, validUntil, confirmation, status } = result;
    if (account !== scope.account) return account ? { status: 'accountChanged' } : withoutAccount(status);
    if (status !== 'prepared') {
      if (status === 'succeeded' && !result.refreshPending) return unavailable;
      if (status === 'unsupportedCLI') unsupported = { source, installation };
      current = mergeResetRead(current, { scope, accountLabel, reading, operationId, expiresAt, status, refreshPending: status === 'succeeded' });
      return current;
    }
    if (!accountLabel || !reading || !operationId || !confirmation || !expiresAt || !validUntil
      || reading.expiries[0] !== expiresAt || validUntil > Date.now() + 120_000) return unavailable;
    const remaining = Math.min(expiresAt, validUntil) - Date.now();
    if (remaining <= 0) return { status: 'expired' };
    const view: ResetSelection = { scope, accountLabel, reading, operationId, expiresAt, validUntil, status };
    selection = { view, secret: confirmation };
    expiry = setTimeout(discard, remaining);
    return view;
  }

  // Settle against the original request even if the user has left the page.
  // A later login check controls delivery, never the outcome of the operation.
  function receipt(pending: ResetOperation, result: Awaited<ReturnType<typeof runReset>>): ResetView {
    const { scope, operationId, expiresAt } = pending;
    const saved = pending.localRequest ? operationFor(scope) : undefined;
    if (pending.localRequest) {
      if (!saved || !sameResetOperation(saved.view, pending)) return unavailable;
      if (!resetPending(saved.view)) return saved.view;
      pending = saved.view;
    }
    const { status, refreshPending, reading } = result;
    if (result.account !== scope.account || result.operationId !== operationId || result.expiresAt !== expiresAt
      || !isResetOutcome(status) || (pending.refreshPending && status !== 'succeeded')) return pending;
    const needsRefresh = status === 'succeeded' && !!refreshPending;
    if (pending.status === status && !!pending.refreshPending === needsRefresh) return pending;
    const resolved: ResetOperation = {
      ...pending, status, refreshPending: needsRefresh,
      localRequest: pending.refreshPending ? undefined : pending.localRequest,
      reading: reading ?? pending.reading
    };
    if (saved) {
      // The page that requested a refresh may already have gone away.
      // Keep even a silent completion until the active page acknowledges it.
      try {
        saveOperation(resolved, status === 'unsupportedCLI' ? saved.installation : undefined);
        unsaved.delete(pendingPath(scope));
      } catch {
        // The durable pre-send record still recovers this exact ID after restart.
        unsaved.set(pendingPath(scope), resolved);
      }
    }
    if (sameResetOperation(current, pending)) current = resolved;
    return resolved;
  }

  async function submit(scope: ResetScope, id: string): Promise<ResetView> {
    const key = pendingPath(scope);
    if (sending.has(key) || !selection || selection.view.operationId !== id || !sameResetScope(selection.view.scope, scope)) {
      return { status: 'expired' };
    }
    sending.add(key);
    try {
      const [source, installation] = await Promise.all([localResetSource(), codexInstallation()]);
      if (!selection || selection.view.operationId !== id || !sameResetScope(current?.scope, scope)) return { status: 'expired' };
      const { accountLabel, reading, expiresAt, validUntil } = selection.view;
      if (source !== scope.source) return { status: source ? 'sourceChanged' : 'unavailable' };
      if (!net.isOnline()) return { status: 'offline' };
      if (Date.now() >= Math.min(expiresAt, validUntil)) return { status: 'expired' };
      const pending: ResetOperation = { scope, accountLabel, reading, expiresAt, operationId: id, status: 'uncertain', localRequest: true };
      try {
        const prior = operationFor(scope);
        if (prior) return prior.view;
        saveOperation(pending, installation);
      } catch {
        return unavailable;
      }
      current = pending;
      const response = runReset({ account: scope.account, operationId: id, confirmed: true, confirmation: selection.secret });
      discard();
      return receipt(pending, await response);
    } finally {
      sending.delete(key);
      if (selection?.view.operationId === id && sameResetScope(scope, selection.view.scope)) discard();
    }
  }

  async function queryStatus(pending: ResetOperation, refresh: boolean) {
    const { scope, operationId } = pending;
    if (await localResetSource() !== scope.source || !sameResetScope(current?.scope, scope)) return pending;
    const result = await runReset({ action: 'status', account: scope.account, operationId, refresh });
    return receipt(pending, result);
  }

  async function check(scope: ResetScope, id: string | undefined, refresh: boolean): Promise<ResetView> {
    const saved = operationFor(scope)?.view;
    const pending = saved ?? current;
    if (!pending || pending.operationId !== id || !sameResetScope(scope, pending.scope)) return unavailable;
    if (!resetPending(pending)) return saved ?? unavailable;
    if (refresh && !pending.refreshPending) return unavailable;
    if (sending.has(pendingPath(scope)) || !net.isOnline()) return pending;
    if (!id) return read(scope, refresh);
    if (!pending.expiresAt) return pending;
    // A remounted page joins the original read-only refresh, even when its
    // own recovery check does not request another refresh.
    const key = [scope.source, scope.account, id, pending.expiresAt].join(':');
    const active = refreshing.get(key);
    if (active) return active;
    const result = queryStatus({ ...pending, scope, operationId: id, expiresAt: pending.expiresAt,
      status: pending.refreshPending ? 'succeeded' : 'uncertain' }, refresh);
    if (!refresh) return result;
    refreshing.set(key, result);
    try {
      return await result;
    } finally {
      refreshing.delete(key);
    }
  }

  ipcMain.handle('codexReset:read', event => {
    authorize(event);
    return read().catch(() => unavailable);
  });
  ipcMain.handle('codexReset:refresh', (event, scope: unknown) => {
    authorize(event);
    if (scope !== undefined && (!validScope(scope) || (current?.scope && !sameResetScope(scope, current.scope)))) return unavailable;
    return read(scope, true).catch(() => unavailable);
  });
  ipcMain.handle('codexReset:prepare', (event, scope: unknown) => {
    authorize(event);
    if (!validScope(scope)) return unavailable;
    return prepare(scope).catch(() => unavailable);
  });
  ipcMain.handle('codexReset:cancel', event => {
    authorize(event);
    discard();
  });
  ipcMain.handle('codexReset:submit', (event, scope: unknown, id: unknown, confirmed: unknown) => {
    authorize(event);
    if (confirmed !== true || !validScope(scope) || !isResetID(id)) return unavailable;
    return submit(scope, id).catch(() => ({ status: 'uncertain', scope, operationId: id }));
  });
  ipcMain.handle('codexReset:check', (event, scope: unknown, id: unknown, refresh: unknown) => {
    authorize(event);
    if (!validScope(scope) || !sameResetScope(scope, current?.scope) || (id !== undefined && !isResetID(id)) || typeof refresh !== 'boolean') return unavailable;
    return check(scope, id, refresh).catch(() => unavailable);
  });
  ipcMain.handle('codexReset:acknowledge', (event, scope: unknown, id: unknown) => {
    authorize(event);
    if (!validScope(scope) || !isResetID(id)) return;
    const saved = operationFor(scope)?.view;
    if (!settledReset(saved) || saved.operationId !== id) return;
    const loggedOut = saved.status === 'needsLogin' && current?.status === 'needsLogin' && sameResetScope(current.scope, scope);
    if (loggedOut || sameResetOperation(current, saved)) forget(saved);
  });
}
