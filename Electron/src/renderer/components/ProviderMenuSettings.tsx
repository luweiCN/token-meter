import { Switch } from './ui/switch.js';
import { Button } from './ui/button.js';
import { useI18n } from '../i18n/index.js';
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
  const { t } = useI18n();
  const settings = useSettings();
  const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
  const visible = override?.showInMenuBar ?? true;
  const disabled = menuWindowDisabled(settings.menubarAppearance);
  const all = provider.menuWindows;
  const glyph = selectedMenuWindows(all, override?.menubarGlyphWindows, override?.menubarGlyphWindow);
  const number = selectedMenuWindows(all, override?.menubarNumberWindows, override?.menubarNumberWindow);

  return (
    <section className="detail-section" aria-label={t('menubar')}>
      <h3>{t('menubar')}</h3>
      <div className="detail-row">
        <span>{t('showInMenuBar')}</span>
        <Switch
          checked={visible}
          aria-label={t('namedMenuBarShow', { name: provider.name })}
          onCheckedChange={() => onApply({ providerMenubarVisible: { [provider.id]: !visible } })}
        />
      </div>
      <div className="detail-row">
        <PopoverPlanToggle provider={provider} checked={override?.showPlanInPopover ?? true} onApply={onApply} />
      </div>
      {visible && all.length > 1 ? (
        <>
          <WindowChoices title={t('menuGlyphWindow')} windows={all} selected={glyph} disabled={disabled.glyph}
            onChange={(labels) => onApply({ providerGlyphWindows: { [provider.id]: labels } })} />
          <WindowChoices title={t('menuNumberWindow')} windows={all} selected={number} disabled={disabled.number}
            onChange={(labels) => onApply({ providerNumberWindows: { [provider.id]: labels } })} />
        </>
      ) : null}
    </section>
  );
}

export function PopoverPlanToggle({ provider, checked, onApply }: {
  provider: { id: string; name: string };
  checked: boolean;
  onApply: (patch: SettingsPatch) => void;
}) {
  const { t } = useI18n();
  return <label className="mb-popover-plan">
    <span>{t('menuPopoverPlan')}</span>
    <Switch checked={checked} aria-label={t('namedMenuPopoverPlan', { name: provider.name })}
      onCheckedChange={(show) => onApply({ providerShowPlanInPopover: { [provider.id]: show } })} />
  </label>;
}

function WindowChoices({ title, windows, selected, disabled, onChange }: {
  title: string;
  windows: readonly string[];
  selected: readonly string[];
  disabled: boolean;
  onChange: (value: string[]) => void;
}) {
  const { t, locale } = useI18n();
  return (
    <div className="detail-row">
      <span>{title}</span>
      {disabled ? <span className="entry-meta">{t('notInCurrentStyle')}</span> : (
        <div className="seg" role="group" aria-label={title}>
          {windows.map((label) => {
            const on = selected.includes(label);
            return (
              <Button variant="ghost" size="sm" key={label} type="button" className={on ? 'on' : ''} aria-pressed={on}
                disabled={on && selected.length === 1}
                onClick={() => onChange(on ? selected.filter((item) => item !== label) : [...selected, label])}>
                {quotaWindowLabel(label, locale)}
              </Button>
            );
          })}
        </div>
      )}
    </div>
  );
}
