import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, unlink, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { promisify } from 'node:util';

import type {
  ActiveTokenPlan, ModelDevicesResult, TokenPlanEstimate, TokenPlanPreview, WindowPreferencePatch,
  WindowPreferences, WindowReport,
} from '../renderer/api.js';
import { deviceCLI } from './deviceUsage.js';

const exec = promisify(execFile);

export interface WindowQuery {
  fromEpochMs?: number;
  toEpochMs?: number;
  device?: string;
  model?: string;
  provider?: string;
}

/// 只把毫秒时间换成 CLI 的时刻参数。模型页的搜索是子串，不能当成 --model 精确匹配。
export function windowCLIArgs(query: WindowQuery, includeModel: boolean): string[] {
  const args = ['windows', '--json'];
  const from = instant(query.fromEpochMs);
  const to = instant(query.toEpochMs);
  if (from) args.push('--from', from);
  if (to) args.push('--to', to);
  const device = textFlag('设备', query.device);
  if (device) {
    if (device !== 'local' && !/^[0-9a-f]{64}$/.test(device)) throw new Error('设备 ID 无效');
    args.push('--device', device);
  }
  if (includeModel) {
    const model = textFlag('模型', query.model);
    if (model) args.push('--model', model);
  }
  const provider = textFlag('供应商', query.provider);
  if (provider) args.push('--provider', provider);
  return args;
}

async function readWindowReport(query: WindowQuery, command: 'windows' | '_quota-report'): Promise<WindowReport> {
  const args = windowCLIArgs(query, true);
  args[0] = command;
  const result = await exec(deviceCLI(), args, { timeout: 20_000, maxBuffer: 32 * 1024 * 1024 });
  return JSON.parse(result.stdout) as WindowReport;
}

function runTokenPlanCommand<T>(args: string[], input: unknown): Promise<T> {
  return new Promise((resolve, reject) => {
    const child = execFile(deviceCLI(), args, { timeout: 5_000, maxBuffer: 512 * 1024 }, (error, stdout) => {
      if (error) {
        reject(error);
        return;
      }
      try {
        resolve(JSON.parse(stdout) as T);
      } catch (failure) {
        reject(failure);
      }
    });
    child.stdin?.on('error', reject);
    child.stdin?.end(JSON.stringify(input));
  });
}

export function previewTokenPlans(requests: TokenPlanPreview[]): Promise<TokenPlanEstimate[]> {
  return runTokenPlanCommand(['_token-plan-preview'], requests);
}

let activePlanWrites = Promise.resolve();

export function saveActiveTokenPlan(provider: string, plan: ActiveTokenPlan | null): Promise<boolean> {
  const next = activePlanWrites.then(() => runTokenPlanCommand<boolean>(['_active-token-plan', provider], plan));
  activePlanWrites = next.then(() => {}, () => {});
  return next;
}

export function quotaRefreshCLIArgs(provider?: string): string[] {
  const args = ['quota-refresh'];
  const clean = textFlag('供应商', provider);
  if (clean) args.push(clean);
  return args;
}

export async function refreshWindowQuota(provider?: string): Promise<void> {
  const args = quotaRefreshCLIArgs(provider);
  try {
    await exec(deviceCLI(), args, { timeout: 45_000, maxBuffer: 4 * 1024 * 1024 });
  } catch (error) {
    throw new Error(commandError(error));
  }
}

export async function queryWindowReport(query: WindowQuery): Promise<WindowReport> {
  try {
    return await readWindowReport(query, '_quota-report');
  } catch (error) {
    if (!commandError(error).includes('invalid command; see token-meter --help')) throw error;
    return readWindowReport(query, 'windows');
  }
}

/// 模型页只要其他设备的行。命令行失败时保留错误，调用方退回本机 models.query。
export async function queryModelDevices(query: WindowQuery): Promise<ModelDevicesResult> {
  try {
    const report = await readWindowReport({ fromEpochMs: query.fromEpochMs, toEpochMs: query.toEpochMs }, 'windows');
    return {
      localDevice: report.localDevice,
      models: report.models.filter((row) => row.deviceId !== report.localDevice),
      note: report.note
    };
  } catch (error) {
    return { localDevice: '', models: [], error: commandError(error) };
  }
}

function instant(value: number | undefined): string | undefined {
  if (value === undefined) return undefined;
  if (!Number.isFinite(value)) throw new Error('时间无效');
  return new Date(value).toISOString();
}

function textFlag(name: string, value: string | undefined): string | undefined {
  if (value === undefined || value === '') return undefined;
  if (value.length > 256 || /[\u0000-\u001f]/.test(value) || value.startsWith('-')) throw new Error(`${name}无效`);
  return value;
}

function commandError(error: unknown): string {
  const stderr = typeof error === 'object' && error !== null && 'stderr' in error ? String(error.stderr).trim() : '';
  if (stderr) return stderr;
  return error instanceof Error ? error.message : '额度窗口查询失败';
}

export function emptyWindowPreferences(): WindowPreferences {
  return { deviceAccounts: {}, creditUsdPerPoint: {} };
}

function cleanKey(value: string, max: number): string {
  const text = value.trim();
  if (text === '' || [...text].length > max || /[\u0000-\u001f]/.test(text)) return '';
  return text;
}

/// 机器账号和积分汇率都写在同一个文件里。空名称或 0 汇率表示删掉。
export function applyWindowPreference(current: WindowPreferences, patch: WindowPreferencePatch): WindowPreferences {
  const next: WindowPreferences = {
    deviceAccounts: structuredClone(current.deviceAccounts),
    creditUsdPerPoint: structuredClone(current.creditUsdPerPoint)
  };
  if (patch.deviceAccount) {
    const provider = cleanKey(patch.deviceAccount.provider, 64);
    const device = cleanKey(patch.deviceAccount.device, 128);
    if (provider === '' || device === '') throw new Error('机器账号无效');
    const account = patch.deviceAccount.account.trim();
    if ([...account].length > 80 || /[\u0000-\u001f]/.test(account)) throw new Error('账号名称无效');
    const devices = { ...(next.deviceAccounts[provider] ?? {}) };
    if (account === '') delete devices[device];
    else devices[device] = account;
    if (Object.keys(devices).length === 0) delete next.deviceAccounts[provider];
    else next.deviceAccounts[provider] = devices;
  }
  if (patch.creditUsdPerPoint) {
    const provider = cleanKey(patch.creditUsdPerPoint.provider, 64);
    const account = cleanKey(patch.creditUsdPerPoint.account, 80);
    if (provider === '' || account === '') throw new Error('积分汇率无效');
    const usd = patch.creditUsdPerPoint.usd;
    const rates = { ...(next.creditUsdPerPoint[provider] ?? {}) };
    if (usd === null || usd === 0) delete rates[account];
    else if (typeof usd !== 'number' || !Number.isFinite(usd) || usd < 0 || usd > 1_000_000) throw new Error('积分汇率无效');
    else rates[account] = usd;
    if (Object.keys(rates).length === 0) delete next.creditUsdPerPoint[provider];
    else next.creditUsdPerPoint[provider] = rates;
  }
  return next;
}

function normalizePreferences(value: unknown): WindowPreferences {
  let next = emptyWindowPreferences();
  if (typeof value !== 'object' || value === null) return next;
  const body = value as { deviceAccounts?: unknown; creditUsdPerPoint?: unknown };
  if (typeof body.deviceAccounts === 'object' && body.deviceAccounts !== null) {
    for (const [provider, devices] of Object.entries(body.deviceAccounts)) {
      if (typeof devices !== 'object' || devices === null) continue;
      for (const [device, account] of Object.entries(devices)) {
        if (typeof account !== 'string' || account.trim() === '') continue;
        try {
          next = applyWindowPreference(next, { deviceAccount: { provider, device, account } });
        } catch {
          // 坏行留在文件里也没有用，读的时候丢掉。
        }
      }
    }
  }
  if (typeof body.creditUsdPerPoint === 'object' && body.creditUsdPerPoint !== null) {
    for (const [provider, rates] of Object.entries(body.creditUsdPerPoint)) {
      if (typeof rates !== 'object' || rates === null) continue;
      for (const [account, usd] of Object.entries(rates)) {
        if (typeof usd !== 'number') continue;
        try {
          next = applyWindowPreference(next, { creditUsdPerPoint: { provider, account, usd } });
        } catch {
          // 同样丢掉无法使用的汇率。
        }
      }
    }
  }
  return next;
}

function preferencesFile(): string {
  return join(homedir(), '.token-meter', 'window-accounts.json');
}

export async function readWindowPreferences(): Promise<WindowPreferences> {
  try {
    return normalizePreferences(JSON.parse(await readFile(preferencesFile(), 'utf8')));
  } catch {
    return emptyWindowPreferences();
  }
}

let savePreferencesQueue: Promise<unknown> = Promise.resolve();

export async function saveWindowPreferences(patch: WindowPreferencePatch): Promise<WindowPreferences> {
  const run = async (): Promise<WindowPreferences> => {
    const next = applyWindowPreference(await readWindowPreferences(), patch);
    const path = preferencesFile();
    await mkdir(dirname(path), { recursive: true });
    const temporary = `${path}.${process.pid}.${randomUUID()}.tmp`;
    try {
      await writeFile(temporary, JSON.stringify(next), { mode: 0o600 });
      await rename(temporary, path);
    } catch (error) {
      await unlink(temporary).catch(() => {});
      throw error;
    }
    return next;
  };
  const task = savePreferencesQueue.then(run, run);
  savePreferencesQueue = task.then(() => {}, () => {});
  return task;
}
