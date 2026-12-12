import { execFile } from 'node:child_process';
import { constants } from 'node:fs';
import { access, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { delimiter, isAbsolute, join } from 'node:path';
import { isDeviceID, isRecord } from '../shared/pairing.js';
import { resetStatuses, type ResetReading, type ResetStatus } from '../shared/codexReset.js';
import { deviceCLI } from './deviceUsage.js';

type ResetRequest =
  | { action: 'read'; account?: string; refresh?: boolean }
  | { action: 'prepare'; account: string }
  | { action: 'status'; account: string; operationId: string; refresh: boolean }
  | { confirmed: true; account: string; operationId: string; confirmation: string };

interface ResetResponse {
  status: ResetStatus;
  account?: string;
  accountLabel?: string;
  reading?: ResetReading;
  operationId?: string;
  expiresAt?: number;
  validUntil?: number;
  confirmation?: string;
  refreshPending?: boolean;
}

export function isResetID(value: unknown): value is string {
  return typeof value === 'string' && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);
}

function timestamp(value: unknown) {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(value)) return;
  const ms = Date.parse(value);
  if (Number.isFinite(ms) && new Date(ms).toISOString() === value.replace('Z', '.000Z')) return ms;
}

function reading(snapshot: unknown): ResetReading | undefined {
  if (!isRecord(snapshot) || snapshot.providerId !== 'codex' || !isRecord(snapshot.resetCredits)) return;
  const fetchedAt = timestamp(snapshot.fetchedAt);
  const { availableCount, credits } = snapshot.resetCredits;
  if (!fetchedAt || typeof availableCount !== 'number' || !Number.isSafeInteger(availableCount) || availableCount < 0) return;
  const expiries: number[] = [];
  if (Array.isArray(credits)) {
    for (const card of credits) {
      const expiry = isRecord(card) && timestamp(card.expiresAt);
      if (expiry) expiries.push(expiry);
    }
  }
  return { fetchedAt, availableCount, expiries: expiries.sort((a, b) => a - b).slice(0, availableCount) };
}

export function safeCodexLabel(label: unknown) {
  return typeof label === 'string' && /^[^\s@]\*{3}@[^\s@]+$/u.test(label)
    ? label.replace('***', '•••') : label === 'Codex' ? label : undefined;
}

function decode(value: unknown): ResetResponse {
  if (!isRecord(value)) return { status: 'unavailable' };
  const status = resetStatuses.find(item => item === value.status);
  if (!status || (value.refreshPending !== undefined && typeof value.refreshPending !== 'boolean')) {
    return { status: 'unavailable' };
  }
  return {
    status,
    account: isDeviceID(value.account) ? value.account : undefined,
    accountLabel: safeCodexLabel(value.accountLabel),
    reading: reading(value.snapshot),
    operationId: isResetID(value.operationId) ? value.operationId : undefined,
    expiresAt: timestamp(value.expiresAt),
    validUntil: timestamp(value.validUntil),
    confirmation: status === 'prepared' && isResetID(value.confirmation) ? value.confirmation : undefined,
    refreshPending: value.refreshPending === true
  };
}

// Mirror Environment.SearchPath on macOS for invalidating an old rejection.
// The service checks the schema on prepare and submit. Never execute this path here.
export async function codexInstallation() {
  const homeBins = ['.local/bin', '.codex/packages/standalone/current/bin', '.volta/bin', '.bun/bin',
    '.cargo/bin', '.npm-global/bin', '.local/share/pnpm'];
  const dirs = new Set([
    ...(process.env.PATH ?? '').split(delimiter).filter(isAbsolute), ...homeBins.map(dir => join(homedir(), dir)),
    '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/bin', '/usr/sbin', '/sbin'
  ]);
  for (const dir of dirs) {
    const path = join(dir, 'codex');
    try {
      await access(path, constants.X_OK);
      const file = await stat(path);
      if (file.isFile()) return [file.dev, file.ino, file.mtimeMs, file.size].join(':');
    } catch {
      continue;
    }
  }
}

export function localResetSource(): Promise<string | undefined> {
  return new Promise(resolve => {
    execFile(deviceCLI(), ['identity'], { timeout: 5_000, maxBuffer: 1024 }, (error, stdout) => {
      const source = stdout.trim();
      resolve(!error && isDeviceID(source) ? source : undefined);
    });
  });
}

// Never propagate child process errors or JSON parse errors. Both can include CLI output.
export function runReset(request: ResetRequest): Promise<ResetResponse> {
  const submit = 'confirmed' in request;
  const command = submit ? '_codex-reset-submit' : '_codex-reset-query';
  const timeout = submit ? 75_000 : request.action === 'prepare' || request.refresh ? 45_000 : 15_000;
  const input = JSON.stringify(request);
  const failed: ResetResponse = { status: submit ? 'uncertain' : 'unavailable' };
  if (Buffer.byteLength(input) > 4096) return Promise.resolve(failed);
  return new Promise(resolve => {
    const child = execFile(deviceCLI(), [command], { timeout, killSignal: 'SIGKILL', maxBuffer: 512 * 1024 }, (error, stdout, stderr) => {
      if (error) {
        resolve(!submit && stderr.trim() === 'token-meter: invalid command; see token-meter --help'
          ? { status: 'unsupportedSource' } : failed);
        return;
      }
      try {
        resolve(decode(JSON.parse(stdout)));
      } catch {
        resolve(failed);
      }
    });
    child.stdin?.on('error', () => resolve(failed));
    child.stdin?.end(input);
  });
}
