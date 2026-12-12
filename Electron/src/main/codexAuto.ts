import { app, ipcMain, type BrowserWindow, type IpcMainInvokeEvent } from 'electron';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { leadTimes, type AutoChange, type AutoSettings, type AutoView } from '../shared/codexAuto.js';
import { sameResetScope, type ResetScope } from '../shared/codexReset.js';
import { isDeviceID, isRecord } from '../shared/pairing.js';
import { isResetID, localResetSource, safeCodexLabel } from './codexResetCLI.js';
import { isDashboardURL } from './devicePairing.js';
import { deviceCLI } from './deviceUsage.js';

type Request = { action: 'read' }
  | { action: 'status'; account: string; changeId: string }
  | ({ action: 'set'; account: string; changeId: string; version: string } & AutoChange);

interface SwitchProgress {
  group: string;
  generation: number;
  enabled: number[];
}

interface Progress extends SwitchProgress {
  lead: number[];
}

interface Snapshot {
  settings: AutoSettings;
  executor: string;
  progress?: Progress;
  enabledAt: number;
  leadAt: number;
  enabledVersion: string;
  leadVersion: string;
  version: string;
}

interface Pending {
  changeId: string;
  change: AutoChange;
  scope: ResetScope;
  executor: string;
  before: Pick<AutoSettings, 'readAt' | 'enabled' | 'leadMinutes' | 'enabledConfirmed' | 'leadConfirmed'>;
}

function validChange(value: unknown): value is AutoChange {
  return isRecord(value) && Object.keys(value).length === 1 &&
    (typeof value.enabled === 'boolean' || leadTimes.some(time => time === value.leadMinutes));
}

function isDisplayName(value: unknown): value is string {
  return typeof value === 'string' && !!value.trim() && value.length <= 255 &&
    !/[@\p{C}\p{Zl}\p{Zp}]/u.test(value) && !isDeviceID(value.toLowerCase());
}

function instant(value: unknown) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}T.*(?:Z|[+-]\d\d:\d\d)$/.test(value)) return;
  const time = Date.parse(value);
  return Number.isFinite(time) ? time : undefined;
}

function isClock(value: unknown): value is number[] {
  return Array.isArray(value) && value.length > 0 && value.length <= 32 &&
    value.every(n => Number.isSafeInteger(n) && n >= 0);
}

function isSwitchProgress(value: unknown): value is SwitchProgress {
  return isRecord(value) && isDeviceID(value.group) && typeof value.generation === 'number' &&
    Number.isSafeInteger(value.generation) && value.generation > 0 && isClock(value.enabled);
}

function isProgress(value: unknown): value is Progress {
  return isSwitchProgress(value) && 'lead' in value && isClock(value.lead) && value.enabled.length === value.lead.length;
}

function covers<Field extends 'enabled' | 'lead'>(next: Progress | undefined,
  prior: Pick<Progress, 'group' | 'generation' | Field> | undefined, field: Field, exact: boolean) {
  if (!next || !prior) return exact;
  if (next.group !== prior.group) return false;
  if (next.generation !== prior.generation) return next.generation > prior.generation;
  const a = next[field], b = prior[field];
  return a.length === b.length && a.every((n, i) => n >= b[i]) && (exact || a.some((n, i) => n > b[i]));
}

function decode(data: Record<string, unknown>): Snapshot | undefined {
  const { source, account, executor, executorName, version, enabledVersion, leadVersion,
    enabled, enabledConfirmed, leadConfirmed, checkStatus, waitingForExpiry } = data;
  const accountLabel = safeCodexLabel(data.accountLabel);
  const checkedAt = instant(data.checkedAt);
  const readAt = Date.now();
  const leadMinutes = leadTimes.find(time => time === data.leadMinutes);
  if (!isDeviceID(source) || !isDeviceID(account) || !isDeviceID(executor) || !accountLabel ||
    !isDisplayName(executorName) || !leadMinutes || typeof enabled !== 'boolean' ||
    typeof version !== 'string' || !version || typeof enabledVersion !== 'string' || !enabledVersion ||
    typeof leadVersion !== 'string' || !leadVersion || typeof enabledConfirmed !== 'boolean' ||
    typeof leadConfirmed !== 'boolean') return;
  return {
    executor, version, enabledVersion, leadVersion, enabledAt: readAt, leadAt: readAt,
    progress: isProgress(data.progress) ? data.progress : undefined,
    settings: {
      scope: { source, account }, accountLabel, executorName, enabled, leadMinutes, enabledConfirmed, leadConfirmed,
      localExecutor: executor === source, readAt,
      card: checkedAt === undefined ? undefined : { checkedAt, expiresAt: instant(data.expiresAt) },
      checkStatus: typeof checkStatus === 'string' ? checkStatus : undefined,
      waitingForExpiry: waitingForExpiry === true && checkedAt !== undefined && enabledConfirmed && leadConfirmed
    }
  };
}

function request(input: Request): Promise<Record<string, unknown>> {
  const body = JSON.stringify(input);
  const failure = { status: 'unavailable' };
  if (Buffer.byteLength(body) > 4096) return Promise.resolve({ status: 'unavailable' });
  return new Promise(resolve => {
    const child = execFile(deviceCLI(), ['_codex-auto'], { timeout: 10_000, killSignal: 'SIGKILL', maxBuffer: 16 * 1024 },
      (error, stdout, stderr) => {
        if (error) {
          resolve(stderr.trim() === 'token-meter: invalid command; see token-meter --help'
            ? { status: 'unsupportedSource' } : { status: 'offline' });
          return;
        }
        try {
          const result: unknown = JSON.parse(stdout);
          resolve(isRecord(result) ? result : failure);
        } catch {
          resolve(failure);
        }
      });
    child.stdin?.on('error', () => resolve(failure));
    child.stdin?.end(body);
  });
}

function pendingPath(scope: ResetScope) {
  return join(app.getPath('userData'), 'codex-auto', scope.source + '-' + scope.account + '.json');
}

function readPrivate(path: string): unknown {
  try {
    return JSON.parse(readFileSync(path, 'utf8'));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return;
    throw new Error('Cannot read auto-use state');
  }
}

function loadPending(scope: ResetScope): Pending | undefined {
  const data = readPrivate(pendingPath(scope));
  if (data === undefined) return;
  if (isRecord(data) && isRecord(data.scope) && data.scope.source === scope.source && data.scope.account === scope.account &&
    isResetID(data.changeId) && validChange(data.change) && isDeviceID(data.executor) && isRecord(data.before)) {
    const { enabled, enabledConfirmed, leadConfirmed, readAt, leadMinutes: minutes } = data.before;
    const leadMinutes = leadTimes.find(value => value === minutes);
    if (typeof enabled === 'boolean' && typeof enabledConfirmed === 'boolean' && typeof leadConfirmed === 'boolean' &&
      typeof readAt === 'number' && Number.isFinite(readAt) && leadMinutes) {
      return { scope, changeId: data.changeId, change: data.change, executor: data.executor,
        before: { enabled, leadMinutes, enabledConfirmed, leadConfirmed, readAt } };
    }
  }
  throw new Error('Invalid pending change');
}

function writePrivate(path: string, data: object) {
  const temp = path + '.' + randomUUID();
  mkdirSync(join(app.getPath('userData'), 'codex-auto'), { recursive: true, mode: 0o700 });
  try {
    writeFileSync(temp, JSON.stringify(data), { mode: 0o600, flag: 'wx', flush: true });
    renameSync(temp, path);
  } finally {
    rmSync(temp, { force: true });
  }
}

// A mixed view is display-only: the CLI version signs a single snapshot.
function reconcile(snapshot: Snapshot, previous?: Snapshot) {
  const { settings, progress } = snapshot;
  if (!previous || previous.executor !== snapshot.executor || !sameResetScope(previous.settings.scope, settings.scope) ||
    (progress && previous.progress && progress.group !== previous.progress.group)) return { enabled: true, lead: true };
  const prior = previous.settings;
  const enabled = !previous.progress || covers(progress, previous.progress, 'enabled',
    snapshot.enabledVersion === previous.enabledVersion && settings.enabled === prior.enabled);
  const lead = !previous.progress || covers(progress, previous.progress, 'lead',
    snapshot.leadVersion === previous.leadVersion && settings.leadMinutes === prior.leadMinutes);
  if (!enabled) {
    settings.enabled = prior.enabled;
    settings.enabledConfirmed = prior.enabledConfirmed;
    snapshot.enabledVersion = previous.enabledVersion;
    snapshot.enabledAt = previous.enabledAt;
  }
  if (!lead) {
    settings.leadMinutes = prior.leadMinutes;
    settings.leadConfirmed = prior.leadConfirmed;
    snapshot.leadVersion = previous.leadVersion;
    snapshot.leadAt = previous.leadAt;
  }
  if (previous.progress && (!enabled || !lead || !progress)) {
    snapshot.progress = {
      ...previous.progress,
      enabled: enabled && progress ? progress.enabled : previous.progress.enabled,
      lead: lead && progress ? progress.lead : previous.progress.lead,
    };
  }
  if (!enabled || !lead) {
    settings.readAt = Math.min(snapshot.enabledAt, snapshot.leadAt);
    settings.checkStatus = undefined;
    settings.waitingForExpiry = false;
    settings.card = prior.card;
  }
  // A policy edit hides the previous check in the CLI. Keep its observation
  // time, never its waiting reason or an acknowledgement of the new policy.
  if (prior.card && (settings.card ? settings.card.checkedAt < prior.card.checkedAt : !settings.checkStatus) &&
    previous.progress?.generation === snapshot.progress?.generation) {
    settings.card = prior.card;
    settings.waitingForExpiry = false;
  }
  return { enabled, lead };
}

type SwitchEvidence = 'read' | 'observed' | 'pending';

function closeRisk(snapshot: Snapshot, evidence: SwitchEvidence, progress: Progress | undefined) {
  const { enabledVersion, executor, settings } = snapshot;
  const { scope, executorName, enabled, enabledConfirmed } = settings;
  const path = join(app.getPath('userData'), 'codex-auto', 'off-' + scope.account + '.json');
  const previous = readPrivate(path);
  if (previous !== undefined && (!isRecord(previous) || !isDeviceID(previous.source) || !isDeviceID(previous.executor) ||
    typeof previous.version !== 'string' || !previous.version || !isDisplayName(previous.name) ||
    (previous.progress !== undefined && !isSwitchProgress(previous.progress)))) {
    throw new Error('Invalid disable confirmation');
  }
  const covered = previous?.source === scope.source && previous.executor === executor &&
    covers(progress, previous.progress as SwitchProgress | undefined, 'enabled', !enabled && previous.version === enabledVersion);
  if (evidence === 'read' && enabledConfirmed && covered) {
    rmSync(path);
    return;
  }
  if (evidence !== 'pending' && !enabled && !enabledConfirmed && (!previous || (covered && progress &&
    (previous.version !== enabledVersion || !previous.progress)))) {
    writePrivate(path, { source: scope.source, executor, version: enabledVersion, name: executorName,
      progress: progress && { group: progress.group, generation: progress.generation, enabled: progress.enabled } });
    return executorName;
  }
  return previous?.name as string | undefined;
}

export function registerCodexAuto(mainWindow: () => BrowserWindow | null) {
  let current: Snapshot | undefined;
  let revision: string | undefined;
  let pending: Pending | undefined;
  let queue = Promise.resolve();

  function authorize(event: IpcMainInvokeEvent) {
    const frame = event.senderFrame;
    if (mainWindow()?.webContents !== event.sender || !frame || frame !== event.sender.mainFrame ||
      !isDashboardURL(frame.url, app.getAppPath(), process.env.VITE_DEV_SERVER_URL)) {
      throw new Error('Invalid settings caller');
    }
  }

  function unavailable(status: AutoView['status'] = 'unavailable'): AutoView {
    revision = undefined;
    if (status === 'unauthorized' || status === 'sourceChanged' || status === 'needsLogin') {
      current = pending = undefined;
    }
    const settings = current?.settings;
    return { status, settings: settings && pending ? { ...settings, ...pending.before } : settings, pending: pending?.change };
  }

  function accept(snapshot: Snapshot, evidence: SwitchEvidence): AutoView {
    const { progress } = snapshot;
    const trusted = reconcile(snapshot, current);
    snapshot.settings.closeRiskComputer = closeRisk(snapshot, trusted.enabled ? evidence : 'pending', progress);
    if (!trusted.enabled || !trusted.lead) {
      current = snapshot;
      revision = undefined;
      return { status: 'unavailable', settings: snapshot.settings };
    }
    // Only this process retains the signed CLI version. A stale page never acquires
    // the version of a newer choice by sending a write after a background read.
    if (!revision || current?.version !== snapshot.version || current.enabledVersion !== snapshot.enabledVersion ||
      current.leadVersion !== snapshot.leadVersion || current.executor !== snapshot.executor ||
      !sameResetScope(current.settings.scope, snapshot.settings.scope)) {
      revision = randomUUID();
    }
    current = snapshot;
    return { status: 'ready', settings: snapshot.settings, revision };
  }

  async function resolveChange(entry: Pending, response: Record<string, unknown>): Promise<AutoView> {
    const { changeId, change, scope } = entry;
    if (response.status === 'unauthorized' || response.status === 'sourceChanged' || response.status === 'needsLogin' ||
      response.status === 'unsupportedSource') return unavailable(response.status);
    if ((response.source !== undefined && response.source !== scope.source) ||
      (response.account !== undefined && response.account !== scope.account) ||
      (response.executor !== undefined && response.executor !== entry.executor)) return unavailable('sourceChanged');
    const rejected = response.status === 'rejected' || response.status === 'conflict';
    const latest = decode(response);
    if (response.source !== scope.source || response.changeId !== changeId || (!rejected && response.status !== 'saved') ||
      (!latest && !rejected)) {
      return unavailable(response.status === 'offline' ? 'offline' : 'uncertain');
    }
    // Status describes the current state, not necessarily the change just saved.
    const accepted = latest && accept(latest, !rejected && change.enabled !== undefined ? 'read' : 'observed');
    rmSync(pendingPath(scope), { force: true });
    pending = undefined;
    const result = accepted && (!rejected || accepted.revision) ? accepted : await read();
    return rejected ? { ...result, rejected: change } : { ...result, saved: true };
  }

  async function read(): Promise<AutoView> {
    const data = await request({ action: 'read' });
    if (current && ((data.source !== undefined && current.settings.scope.source !== data.source) ||
      (data.account !== undefined && current.settings.scope.account !== data.account) ||
      (data.executor !== undefined && current.executor !== data.executor))) {
      current = pending = revision = undefined;
    }
    if (data.status !== 'ready') {
      switch (data.status) {
        case 'unsupportedSource': case 'unauthorized': case 'needsLogin': case 'conflict': case 'offline': case 'sourceChanged':
          return unavailable(data.status);
        default: return unavailable();
      }
    }
    const snapshot = decode(data);
    if (!snapshot) return unavailable();
    const { scope } = snapshot.settings;
    pending = loadPending(scope);
    if (!pending) return accept(snapshot, 'read');
    if (snapshot.executor !== pending.executor) return unavailable('sourceChanged');
    accept(snapshot, pending.change.enabled === false ? 'pending' : 'observed');
    revision = undefined;
    return resolveChange(pending, await request({ action: 'status', account: scope.account, changeId: pending.changeId }));
  }

  async function set(id: string, change: AutoChange): Promise<AutoView> {
    if (!current || pending || id !== revision) return { ...await read(), rejected: change };
    const { scope } = current.settings;
    const source = await localResetSource();
    if (source !== scope.source) return { ...unavailable(source ? 'sourceChanged' : 'offline'), rejected: change };
    const { enabled, enabledConfirmed, leadMinutes, leadConfirmed, readAt } = current.settings;
    const entry: Pending = { scope, executor: current.executor, changeId: randomUUID(), change,
      before: { enabled, enabledConfirmed, leadMinutes, leadConfirmed, readAt } };
    try {
      writePrivate(pendingPath(scope), entry);
    } catch {
      return { status: 'ready', settings: current.settings, revision, rejected: change };
    }
    pending = entry;
    revision = undefined;
    return resolveChange(entry, await request({
      action: 'set', account: scope.account, version: current.version, changeId: entry.changeId, ...change
    }));
  }

  // Reads, writes and status checks share one order across renderer remounts.
  function enqueue(work: () => Promise<AutoView>) {
    const result = queue.then(work).catch(() => unavailable());
    queue = result.then(() => {});
    return result;
  }

  ipcMain.handle('codexAuto:read', event => {
    authorize(event);
    return enqueue(read);
  });
  ipcMain.handle('codexAuto:set', (event, id: unknown, change: unknown) => {
    authorize(event);
    if (!isResetID(id) || !validChange(change)) return { status: 'unavailable' };
    return enqueue(() => set(id, change));
  });
}
