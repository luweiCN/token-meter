import { useSyncExternalStore } from 'react';

export type { ProviderConfigOverride, SettingsApplyRequest, SettingsSnapshot } from '../api.js';
import { MENUBAR_APPEARANCE_DEFAULT } from '../api.js';
import type { SettingsApplyRequest, SettingsPatch, SettingsSnapshot } from '../api.js';
import { setMoneyDisplay } from '../format.js';

const initialSnapshot: SettingsSnapshot = {
  version: 0,
  autoRefreshSeconds: 300,
  enabledAgentKinds: [],
  providerOverrides: [],
  quotaUsedThresholdPercent: 0,
  codexResetAutoRedeemEnabled: false,
  menubarAppearance: MENUBAR_APPEARANCE_DEFAULT,
  // 加载完成前的占位：与 format.ts 的默认美元口径一致，加载后按设置切人民币。
  displayCurrency: 'usd',
  appLanguage: 'system',
  exchangeRateUsdToCny: 6.76
};

export type SettingsPatchInput = SettingsPatch | ((current: SettingsSnapshot) => SettingsPatch);

let snapshot = initialSnapshot;
let loadRequest = 0;
let listeners: Array<() => void> = [];
let writeQueue: Promise<unknown> = Promise.resolve();

export const settingsStore = {
  async load() {
    const request = ++loadRequest;
    const next = await window.tokenMeter.settings.get();
    if (request !== loadRequest) return;
    snapshot = next;
    setMoneyDisplay(snapshot.displayCurrency, snapshot.exchangeRateUsdToCny);
    emit();
  },

  async updatePrimaryProvider(providerId: string): Promise<SettingsApplyRequest> {
    return this.applyPatch({ menuBarPrimaryProviderId: providerId });
  },

  /// 开关某个 coding agent：Swift 端收到 settingsChanged 后按 enabledAgentKinds
  /// 对账 hooks 装卸，统计过滤走同一份名单。
  async updateEnabledAgentKinds(kinds: string[]): Promise<SettingsApplyRequest> {
    return this.applyPatch({ enabledAgentKinds: kinds });
  },

  async applyPatch(patchInput: SettingsPatchInput): Promise<SettingsApplyRequest> {
    const run = async (): Promise<SettingsApplyRequest> => {
      const version = snapshot.version;
      try {
        const patch = typeof patchInput === 'function' ? patchInput(snapshot) : patchInput;
        const result = await window.tokenMeter.settings.update(patch, version);
        try {
          await this.load();
        } catch (error) {
          const message = error instanceof Error ? error.message : '设置重新加载失败';
          return {
            requestedVersion: result.requestedVersion,
            status: 'failed',
            error: { requestedVersion: result.requestedVersion, message }
          };
        }
        return result;
      } catch (error) {
        const message = error instanceof Error ? error.message : '设置保存失败';
        return {
          requestedVersion: version,
          status: 'failed',
          error: { requestedVersion: version, message }
        };
      }
    };
    const task = writeQueue.then(run, run);
    writeQueue = task.then(() => {}, () => {});
    return task;
  },

  subscribe(listener: () => void) {
    listeners = [...listeners, listener];
    return () => {
      listeners = listeners.filter((item) => item !== listener);
    };
  },

  getSnapshot() {
    return snapshot;
  }
};

function emit() {
  for (const listener of listeners) listener();
}

export function useSettings() {
  return useSyncExternalStore(settingsStore.subscribe, settingsStore.getSnapshot, settingsStore.getSnapshot);
}
