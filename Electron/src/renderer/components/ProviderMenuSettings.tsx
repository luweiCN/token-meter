import type { MenubarWindowChoice, SettingsPatch } from '../api.js';
import { quotaWindowLabel } from '../providers.js';
import { useSettings } from '../stores/settingsStore.js';
import { menuWindowDisabled } from './MenubarAppearance.js';

export function selectedMenuWindows(all: readonly string[], saved?: string[], choice?: MenubarWindowChoice): readonly string[] {
  const valid = saved?.filter((label) => all.includes(label));
  if (valid?.length) return valid;
  if (choice === 'short') return [all[0]];
  if (choice === 'long') return [all[all.length - 1]];
  if (choice === 'both') return [all[0], all[all.length - 1]];
  return all;
}

export function ProviderMenuSettings({ provider, onApply }: {
  provider: { id: string; name: string; menuWindows: readonly string[] };
  onApply: (patch: SettingsPatch) => void;
}) {
  const settings = useSettings();
  const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
  const visible = override?.showInMenuBar ?? true;
  const disabled = menuWindowDisabled(settings.menubarAppearance);
  const all = provider.menuWindows;
  const glyph = selectedMenuWindows(all, override?.menubarGlyphWindows, override?.menubarGlyphWindow);
  const number = selectedMenuWindows(all, override?.menubarNumberWindows, override?.menubarNumberWindow);

  return (
    <section className="detail-section" aria-label="菜单栏">
      <h3>菜单栏</h3>
      <div className="detail-row">
        <span>在菜单栏显示</span>
        <button
          type="button"
          className={visible ? 'sw on' : 'sw'}
          aria-pressed={visible}
          aria-label={`${provider.name} 菜单栏显示`}
          onClick={() => onApply({ providerMenubarVisible: { [provider.id]: !visible } })}
        />
      </div>
      {visible && all.length > 1 ? (
        <>
          <WindowChoices title="图形窗口" windows={all} selected={glyph} disabled={disabled.glyph}
            onChange={(labels) => onApply({ providerGlyphWindows: { [provider.id]: labels } })} />
          <WindowChoices title="数字窗口" windows={all} selected={number} disabled={disabled.number}
            onChange={(labels) => onApply({ providerNumberWindows: { [provider.id]: labels } })} />
        </>
      ) : null}
    </section>
  );
}

function WindowChoices({ title, windows, selected, disabled, onChange }: {
  title: string;
  windows: readonly string[];
  selected: readonly string[];
  disabled: boolean;
  onChange: (value: string[]) => void;
}) {
  return (
    <div className="detail-row">
      <span>{title}</span>
      {disabled ? <span className="entry-meta">当前样式未显示</span> : (
        <div className="seg" role="group" aria-label={title}>
          {windows.map((label) => {
            const on = selected.includes(label);
            return (
              <button key={label} type="button" className={on ? 'on' : ''} aria-pressed={on}
                disabled={on && selected.length === 1}
                onClick={() => onChange(on ? selected.filter((item) => item !== label) : [...selected, label])}>
                {quotaWindowLabel(label)}
              </button>
            );
          })}
        </div>
      )}
    </div>
  );
}
