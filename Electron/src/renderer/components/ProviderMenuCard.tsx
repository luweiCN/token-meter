import { useState } from 'react';

import type { SettingsPatch } from '../api.js';
import { settingsStore, useSettings } from '../stores/settingsStore.js';
import type { SettingsApplyRequest } from '../stores/settingsStore.js';
import { MENUBAR_PROVIDERS, menuWindowDisabled } from './MenubarAppearance.js';
import { showToast } from './toast.js';

/// 每家在菜单栏是否出现、图形和数字各显示哪个窗口。排序仍由已有 menu_rank 决定，这里不另做编辑器。
export function ProviderMenuCard() {
  const settings = useSettings();
  const disabled = menuWindowDisabled(settings.menubarAppearance);
  const [savedTick, setSavedTick] = useState(false);

  const apply = (patch: SettingsPatch) => {
    void settingsStore.applyPatch(patch).then((result: SettingsApplyRequest) => {
      if (result.status === 'failed') {
        showToast('error', `设置保存失败：${result.error?.message ?? '未知设置错误'}`);
        return;
      }
      setSavedTick(true);
      window.setTimeout(() => setSavedTick(false), 2000);
    }).catch((error: unknown) => {
      showToast('error', `设置保存失败：${error instanceof Error ? error.message : '未知设置错误'}`);
    });
  };

  const windowSeg = (provider: { id: string; windows?: string[] }, column: 'glyph' | 'number', segDisabled: boolean) => {
    const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
    const patchKey = column === 'glyph' ? 'providerGlyphWindows' : 'providerNumberWindows';
    const all = provider.windows ?? ['5h', '7d'];
    const saved = column === 'glyph' ? override?.menubarGlyphWindows : override?.menubarNumberWindows;
    const savedChoice = column === 'glyph' ? override?.menubarGlyphWindow : override?.menubarNumberWindow;
    const selected = (() => {
      if (saved && saved.length > 0) return saved.filter((label) => all.includes(label));
      if (savedChoice === 'short') return [all[0]];
      if (savedChoice === 'long') return [all[all.length - 1]];
      if (savedChoice === 'both') return [all[0], all[all.length - 1]];
      return all;
    })();
    const effective = selected.length > 0 ? selected : all;
    const commit = (labels: string[]) => {
      const next = labels.length === 0 ? [effective[0]] : labels;
      apply({ [patchKey]: { [provider.id]: next } } as SettingsPatch);
    };
    return (
      <div className={segDisabled ? 'seg mini dis' : 'seg mini'} role="group">
        {all.map((label) => (
          <button
            key={label}
            type="button"
            className={effective.includes(label) ? 'on' : ''}
            aria-pressed={effective.includes(label)}
            onClick={() => commit(effective.includes(label) ? effective.filter((item) => item !== label) : [...effective, label])}
          >
            {label}
          </button>
        ))}
      </div>
    );
  };

  return (
    <div className="card" aria-label="按服务商配置">
      <div className="chead">
        <div>
          <h2>菜单栏窗口</h2>
          <div className="desc">
            开关只控制菜单栏排布。图形与数字的窗口各自独立，任意交叉都成立；单窗口服务商任选均显示其唯一窗口
          </div>
        </div>
        <span className={savedTick ? 'savetick show' : 'savetick'}>已保存 ✓</span>
      </div>
      <div style={{ overflowX: 'auto' }}>
        <table style={{ minWidth: 560 }}>
          <thead>
            <tr><th>服务商</th><th>菜单栏显示</th><th>图形窗口</th><th>数字窗口</th></tr>
          </thead>
          <tbody>
            {MENUBAR_PROVIDERS.map((provider) => {
              const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
              const visible = override?.showInMenuBar ?? true;
              return (
                <tr key={provider.id}>
                  <td><b>{provider.name}</b> <span className="mbkeep">{provider.short}</span></td>
                  <td>
                    <button
                      type="button"
                      className={visible ? 'sw on' : 'sw'}
                      aria-pressed={visible}
                      aria-label={`${provider.name} 菜单栏显示`}
                      onClick={() => apply({ providerMenubarVisible: { [provider.id]: !visible } })}
                    />
                  </td>
                  <td>{windowSeg(provider, 'glyph', disabled.glyph)}</td>
                  <td>{windowSeg(provider, 'number', disabled.number)}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </div>
  );
}
