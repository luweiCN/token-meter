import { Switch } from './ui/switch.js';
import { Button } from './ui/button.js';
import { useI18n } from '../i18n/index.js';
import { ArrowRight, KeyRound, RefreshCw, Settings2 } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useEffect, useId, useMemo, useRef, useState } from 'react';

import type { WindowAccount, WindowDevice, WindowPreferencePatch } from '../api.js';
import { QUOTA_PROVIDERS, quotaWindowLabel, quotaProviderLabel, type QuotaProvider } from '../providers.js';
import {
  displayedBalances, hasCurrentWindow, isCurrentBalanceForAccount,
  isExpiredWindow, remainingPercent, selectProviderQuotaAccounts
} from '../routes/quotaData.js';
import { useSettings } from '../stores/settingsStore.js';
import { useSettingsSave } from '../stores/useSettingsSave.js';
import { DetailDialog } from './DetailDialog.js';
import { CodexResetAction } from './CodexResetAction.js';
import { CodexAutoSettings } from './CodexAutoSettings.js';
import { useCodexReset } from '../hooks/useCodexReset.js';
import { ProviderBrandMark } from './ProviderBrandMark.js';
import { Input } from './ui/input.js';


type SaveAccount = (patch: WindowPreferencePatch) => Promise<void>;
export type QuotaRefreshError = string | { providerId?: string; message: string } | null;

const EMPTY_ACCOUNTS: WindowAccount[] = [];
const EMPTY_DEVICES: WindowDevice[] = [];

export interface QuotaProviderManagerProps {
  accounts: WindowAccount[];
  initialProviderId?: string;
  refreshing?: boolean;
  refreshError?: QuotaRefreshError;
  onRefresh?: (providerId?: string) => Promise<void> | void;
  onReadingsChanged?: () => Promise<void>;
  onSaveAccount: SaveAccount;
  onOpenMenubar?: () => void;
}

interface ProviderListEntry {
  id: string;
  name: string;
  displayName: string;
  provider?: QuotaProvider;
  enabled: boolean;
  hasData: boolean;
  inMenubar: boolean;
}

export function QuotaProviders({ accounts, open, onOpenChange, refreshing, refreshError, onSaveAccount, onRefresh, onOpenMenubar }: {
  accounts: WindowAccount[];
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  refreshing?: boolean;
  refreshError?: QuotaRefreshError;
  onSaveAccount: SaveAccount;
  onRefresh?: (providerId?: string) => Promise<void> | void;
  onOpenMenubar?: () => void;
}) {
  const { t } = useI18n();
  return (
    <Dialog.Root open={open} onOpenChange={onOpenChange}>
      <Dialog.Trigger asChild>
        <Button variant="outline" size="sm" className="quota-manage" type="button"><Settings2 size={15} aria-hidden="true" />{t('manageProviders')}</Button>
      </Dialog.Trigger>
      <DetailDialog title={t('manageProviders')} wide>
        <QuotaProviderManager
          accounts={accounts}
          refreshing={refreshing}
          refreshError={refreshError}
          onSaveAccount={onSaveAccount}
          onRefresh={onRefresh}
          onOpenMenubar={onOpenMenubar}
        />
      </DetailDialog>
    </Dialog.Root>
  );
}

export function QuotaProviderManager({
  accounts,
  initialProviderId,
  refreshing = false,
  refreshError = null,
  onRefresh,
  onReadingsChanged,
  onSaveAccount,
  onOpenMenubar
}: QuotaProviderManagerProps) {
  const { t } = useI18n();
  const settings = useSettings();
  const [credStates, setCredStates] = useState<Record<string, boolean | null>>({});
  const [goConfigured, setGoConfigured] = useState<boolean | null>(null);

  useEffect(() => {
    let active = true;
    const credsApi = window.tokenMeter?.credentials;
    if (credsApi?.state) {
      for (const item of QUOTA_PROVIDERS) {
        if (!item.keyed) continue;
        void credsApi.state(item.id)
          .then((stored) => {
            if (active) setCredStates((prev) => ({ ...prev, [item.id]: stored }));
          })
          .catch(() => {});
      }
    }
    const goApi = window.tokenMeter?.opencodeGo;
    if (goApi?.status) {
      void goApi.status()
        .then((state) => {
          if (active) setGoConfigured(state.configured);
        })
        .catch(() => {});
    }
    return () => { active = false; };
  }, []);

  const providerViews = useMemo(() => {
    const now = Date.now();
    const byProvider = new Map<string, WindowAccount[]>();
    for (const account of accounts) {
      const list = byProvider.get(account.provider) ?? [];
      list.push(account);
      byProvider.set(account.provider, list);
    }
    const views = new Map<string, {
      current: WindowAccount[];
      hasData: boolean;
      providerHasCurrentWindow: boolean;
      devices: WindowDevice[];
    }>();
    for (const [provider, list] of byProvider) {
      const selection = selectProviderQuotaAccounts(provider, list, now);
      const seen = new Map<string, WindowDevice>();
      for (const account of [...selection.settingsCurrent, ...list]) {
        for (const device of account.devices) {
          if (device.id !== '' && !seen.has(device.id)) seen.set(device.id, device);
        }
      }
      views.set(provider, {
        current: selection.settingsCurrent,
        hasData: selection.primary.length > 0 || selection.other.length > 0,
        providerHasCurrentWindow: selection.providerHasCurrentWindow,
        devices: [...seen.values()]
      });
    }
    return views;
  }, [accounts]);

  const entries = useMemo<ProviderListEntry[]>(() => {
    const map = new Map<string, { id: string; name: string; provider?: QuotaProvider }>(
      QUOTA_PROVIDERS.map((provider) => [provider.id, { id: provider.id, name: provider.name, provider }])
    );
    for (const [providerId, view] of providerViews) {
      if (!map.has(providerId) && view.hasData) {
        map.set(providerId, { id: providerId, name: quotaProviderLabel(providerId) });
      }
    }
    return [...map.values()].map((item) => {
      const override = settings.providerOverrides.find((candidate) => candidate.providerId === item.id);
      const displayName = quotaProviderLabel(item.id, override?.displayName);
      const enabled = override?.enabled ?? item.id !== 'antigravity';
      const hasData = providerViews.get(item.id)?.hasData ?? false;
      const inMenubar = Boolean(item.provider?.menuWindows) && (override?.showInMenuBar ?? true);
      return { ...item, displayName, enabled, hasData, inMenubar };
    });
  }, [providerViews, settings.providerOverrides]);

  const enabledEntries = entries.filter((entry) => entry.enabled);
  const disabledEntries = entries.filter((entry) => !entry.enabled);
  const orderedEntries = [...enabledEntries, ...disabledEntries];

  const requestedId = entries.find(entry => entry.id === initialProviderId)?.id;
  const [selectedId, setSelectedId] = useState(requestedId ?? orderedEntries[0]?.id ?? QUOTA_PROVIDERS[0].id);

  useEffect(() => {
    if (requestedId) setSelectedId(requestedId);
  }, [requestedId]);

  const active = entries.find((entry) => entry.id === selectedId) ?? orderedEntries[0];
  const activeView = active ? providerViews.get(active.id) : undefined;
  const activeAccounts = activeView?.current ?? EMPTY_ACCOUNTS;
  const devices = activeView?.devices ?? EMPTY_DEVICES;

  function statusFor(entry: ProviderListEntry): { label: string; tone: 'ok' | 'warn' | 'muted' } {
    if (!entry.enabled) return { label: t('inactive'), tone: 'muted' };
    if (entry.hasData) return { label: t('quotaRecorded'), tone: 'ok' };
    if (entry.provider?.keyed && credStates[entry.id] === false) return { label: t('apiKeyNeeded'), tone: 'warn' };
    if (entry.provider?.login && goConfigured === false) return { label: t('loginNeeded'), tone: 'warn' };
    if (entry.provider?.keyed && credStates[entry.id] === true) return { label: t('apiKeyStored'), tone: 'ok' };
    if (entry.provider?.login && goConfigured === true) return { label: t('signedIn'), tone: 'ok' };
    return { label: t('enabled'), tone: 'ok' };
  }

  const renderGroup = (title: string, items: ProviderListEntry[]) => {
    if (items.length === 0) return null;
    return (
      <div className="qp-group">
        <div className="qp-group-head">
          <span>{title}</span>
          <span className="num">{items.length}</span>
        </div>
        <ul className="qp-list" aria-label={title}>
          {items.map((entry) => {
            const status = statusFor(entry);
            const selected = active?.id === entry.id;
            return (
              <li key={entry.id}>
                <Button variant="ghost" size="sm"
                  type="button"
                  className={selected ? 'qp-item active' : 'qp-item'}
                  aria-current={selected ? 'true' : undefined}
                  aria-label={t('chooseNamed', { name: entry.displayName })}
                  onClick={() => setSelectedId(entry.id)}
                >
                  <span className="qp-item-mark"><ProviderBrandMark providerId={entry.id} /></span>
                  <span className="qp-item-body">
                    <span className="qp-item-name">{entry.displayName}</span>
                    <span className="qp-item-meta">{status.label}</span>
                  </span>
                  <span className={`qp-dot ${status.tone}`} aria-hidden="true" />
                </Button>
              </li>
            );
          })}
        </ul>
      </div>
    );
  };

  return (
    <div className="qp-layout">
      <aside className="qp-sidebar" aria-label={t('providerList')}>
        {renderGroup(t('enabled'), enabledEntries)}
        {renderGroup(t('disabled'), disabledEntries)}
      </aside>
      <div className="qp-pane">
        {active ? (
          <ProviderDetailPane
            key={active.id}
            entry={active}
            accounts={activeAccounts}
            providerHasCurrentWindow={activeView?.providerHasCurrentWindow ?? false}
            devices={devices}
            credStored={credStates[active.id] ?? null}
            onCredChange={(stored) => setCredStates((prev) => ({ ...prev, [active.id]: stored }))}
            goConfigured={goConfigured}
            onGoChange={setGoConfigured}
            refreshing={refreshing}
            refreshError={
              typeof refreshError === 'string'
                ? refreshError
                : refreshError && (!refreshError.providerId || refreshError.providerId === active.id)
                  ? refreshError.message
                  : null
            }
            onRefresh={onRefresh}
            onReadingsChanged={onReadingsChanged}
            onSaveAccount={onSaveAccount}
            onOpenMenubar={onOpenMenubar}
          />
        ) : null}
      </div>
    </div>
  );
}

function ProviderDetailPane({
  entry,
  accounts,
  providerHasCurrentWindow,
  devices,
  credStored,
  onCredChange,
  goConfigured,
  onGoChange,
  refreshing,
  refreshError,
  onRefresh,
  onReadingsChanged,
  onSaveAccount,
  onOpenMenubar
}: {
  entry: ProviderListEntry;
  accounts: WindowAccount[];
  providerHasCurrentWindow: boolean;
  devices: WindowDevice[];
  credStored: boolean | null;
  onCredChange: (stored: boolean) => void;
  goConfigured: boolean | null;
  onGoChange: (configured: boolean) => void;
  refreshing: boolean;
  refreshError: string | null;
  onRefresh?: (providerId?: string) => Promise<void> | void;
  onReadingsChanged?: () => Promise<void>;
  onSaveAccount: SaveAccount;
  onOpenMenubar?: () => void;
}) {
  const { t, percent, locale } = useI18n();
  const settings = useSettings();
  const { save, saving, saveError } = useSettingsSave();
  const { id, provider, displayName, enabled } = entry;
  const override = settings.providerOverrides.find((item) => item.providerId === id);
  const [nameDraft, setNameDraft] = useState<string | null>(null);
  const [nameSaved, setNameSaved] = useState(false);
  const nameId = useId();
  const visibleInMenubar = override?.showInMenuBar ?? true;
  const hasCustomName = Boolean(override?.displayName && provider && override.displayName !== provider.name);
  const apply = (patch: Parameters<typeof save>[0]) => { void save(patch); };

  const summaryChips = useMemo(() => {
    const now = Date.now();
    const chips: { key: string; text: string }[] = [];
    for (const [accountIndex, account] of accounts.entries()) {
      const accountKey = `${account.hash || account.label || 'account'}:${accountIndex}`;
      const accountHasCurrentWindow = hasCurrentWindow(account, now);
      for (const [windowIndex, w] of account.windows.entries()) {
        if (isExpiredWindow(w, now)) {
          if (!accountHasCurrentWindow && providerHasCurrentWindow) continue;
          chips.push({
            key: `${accountKey}:w:${w.id}:${windowIndex}`,
            text: quotaWindowLabel(w.label, locale) + ' · ' + t('noReset')
          });
          continue;
        }
        if (w.conflict) {
          chips.push({
            key: `${accountKey}:w:${w.id}:${windowIndex}`,
            text: quotaWindowLabel(w.label, locale) + ' · ' + t('conflict')
          });
          continue;
        }
        const remaining = remainingPercent(w);
        if (remaining !== undefined) {
          chips.push({
            key: `${accountKey}:w:${w.id}:${windowIndex}`,
            text: quotaWindowLabel(w.label, locale) + ' · ' + t('remaining', { value: percent(remaining / 100) })
          });
        }
      }
      for (const [balanceIndex, b] of displayedBalances(account).entries()) {
        if (isCurrentBalanceForAccount(account, b, providerHasCurrentWindow, now)) {
          chips.push({
            key: `${accountKey}:b:${b.label}:${b.unit ?? ''}:${balanceIndex}`,
            text: `${b.label} ${b.amount}${b.unit ? ` ${b.unit}` : ''}`
          });
        }
      }
    }
    return chips.slice(0, 4);
  }, [accounts, providerHasCurrentWindow, percent, t, locale]);

  return (
    <div className="qp-detail" aria-label={displayName}>
      <header className="qp-hero">
        <div className="qp-hero-id">
          <span className="qp-hero-mark"><ProviderBrandMark providerId={id} /></span>
          <div className="qp-hero-text">
            <div className="qp-hero-title">
              <h2>{displayName}</h2>
              {provider && displayName !== provider.name ? <span className="qp-origin">{provider.name}</span> : null}
            </div>
            {provider ? <p className="detail-note">{t(provider.login ? 'providerSignInInfo' : provider.keyed ? 'providerKeyInfo' : 'providerCredentialsInfo')}</p> : null}
          </div>
        </div>
        <div className="qp-hero-actions">
          {onRefresh ? (
            <Button type="button" variant="outline" size="sm" className="qp-refresh-btn" disabled={refreshing} onClick={() => void onRefresh(id)}>
              <RefreshCw size={13} className={refreshing ? 'spin' : undefined} aria-hidden="true" />
              {refreshing ? t('refreshing') : t('refresh')}
            </Button>
          ) : null}
          {provider ? (
            <label className="qp-enable-toggle">
              <span>{t('readQuotas')}</span>
              <Switch
                aria-label={t('enableNamed', { name: provider.name })}
                checked={enabled}
                disabled={saving}
                onCheckedChange={() => apply((current) => {
                  const item = current.providerOverrides.find((candidate) => candidate.providerId === id);
                  const isEnabled = item?.enabled ?? id !== 'antigravity';
                  return { providerEnabled: { [id]: !isEnabled } };
                })}
              />
            </label>
          ) : null}
        </div>
      </header>

      {refreshError ? <p role="status" className="status-error">{t('loadFailed')}</p> : null}

      {summaryChips.length > 0 ? (
        <div className="qp-live-strip" aria-label={t('currentQuota')}>
          <span className="qp-live-label">{t('currentReading')}</span>
          <div className="qp-live-chips">
            {summaryChips.map((chip) => <span key={chip.key} className="qp-chip num">{chip.text}</span>)}
          </div>
        </div>
      ) : null}

      {provider ? (
        <fieldset className="detail-fields" disabled={saving}>
          {provider.keyed || provider.login ? (
            <section className="qp-card" aria-label={t('connectionCredentials')}>
              <div className="qp-card-head">
                <h3><KeyRound size={14} aria-hidden="true" />{t('connectionCredentials')}</h3>
              </div>
              <Credentials
                provider={provider}
                hasKey={credStored}
                onKeyChange={onCredChange}
                goConfigured={goConfigured}
                onGoChange={onGoChange}
              />
            </section>
          ) : null}

          <section className="qp-card" aria-label={t('displayAndMenu')}>
            <div className="qp-card-head">
              <h3>{t('displayAndMenu')}</h3>
            </div>
            <form className="detail-row" onSubmit={(event) => {
              event.preventDefault();
              if (nameDraft === null || nameDraft.trim() === displayName) return;
              void save({ providerDisplayNames: { [id]: nameDraft.trim() } }).then((ok) => {
                if (ok) {
                  setNameDraft(null);
                  setNameSaved(true);
                }
              });
            }}>
              <div>
                <label htmlFor={nameId}>{t('displayName')}</label>
                {nameSaved && nameDraft === null
                  ? <p className="detail-note provider-saved" role="status">{t('saved')}</p>
                  : <p className="detail-note">{t('displayNameHelp')}</p>}
              </div>
              <div className="detail-control">
                <Input
                  id={nameId}
                  className="provider-input"
                  aria-label={t('namedDisplayName', { name: provider.name })}
                  value={nameDraft ?? displayName}
                  placeholder={provider.shortName ?? provider.name}
                  onChange={(event) => { setNameDraft(event.target.value); setNameSaved(false); }}
                />
                <Button variant="outline" size="sm" type="submit" disabled={nameDraft === null || nameDraft.trim() === displayName}>{t('save')}</Button>
                {hasCustomName ? (
                  <Button
                    variant="ghost" size="sm"
                    type="button"
                    onClick={() => void save({ providerDisplayNames: { [id]: '' } }).then((ok) => {
                      if (ok) {
                        setNameDraft(null);
                        setNameSaved(true);
                      }
                    })}
                  >
                    {t('restoreDefault')}</Button>
                ) : null}
              </div>
            </form>

            {provider.menuWindows ? (
              <div className="detail-row">
                <div>
                  <span>{t('showInMenuBar')}</span>
                  <p className="detail-note">
                    {provider.menuWindows.length > 1
                      ? t('providerMenuEditHelp')
                      : t('providerMenuShowHelp')}
                  </p>
                </div>
                <div className="detail-control">
                  {onOpenMenubar && provider.menuWindows.length > 1 ? (
                    <Button variant="ghost" size="sm" type="button" className="qp-inline-link" onClick={onOpenMenubar}>
                      {t('menuBarWindows')}<ArrowRight size={13} aria-hidden="true" />
                    </Button>
                  ) : null}
                  <Switch
                    checked={visibleInMenubar}
                    aria-label={t('namedMenuBarShow', { name: provider.name })}
                    onCheckedChange={() => apply((current) => {
                      const item = current.providerOverrides.find((candidate) => candidate.providerId === id);
                      const isVisible = item?.showInMenuBar ?? true;
                      return { providerMenubarVisible: { [id]: !isVisible } };
                    })}
                  />
                </div>
              </div>
            ) : null}
          </section>

          {saveError ? <p role="status" className="status-error">{t('saveFailed')}</p> : null}
        </fieldset>
      ) : null}

      {id === 'codex' && <CodexResetSettings providerEnabled={enabled}
        busy={saving || refreshing} onReadingsChanged={onReadingsChanged} />}

      {devices.length > 0 ? (
        <section className="qp-card" aria-label={t('deviceAccounts')}>
          <div className="qp-card-head">
            <h3>{t('deviceAccounts')}</h3>
            <span className="entry-meta">{t('deviceCount', { count: devices.length })}</span>
          </div>
          <p className="detail-note qp-devices-note">{t('deviceAccountHelp')}</p>
          {devices.map((device) => (
            <DeviceAccount
              device={device}
              provider={id}
              key={device.id}
              onSave={onSaveAccount}
            />
          ))}
        </section>
      ) : null}
    </div>
  );
}

function Credentials({
  provider,
  hasKey,
  onKeyChange,
  goConfigured,
  onGoChange
}: {
  provider: QuotaProvider;
  hasKey: boolean | null;
  onKeyChange: (stored: boolean) => void;
  goConfigured: boolean | null;
  onGoChange: (configured: boolean) => void;
}) {
  const { t } = useI18n();
  const [keyDraft, setKeyDraft] = useState('');
  const [pending, setPending] = useState(false);
  const [status, setStatus] = useState<{ error: boolean; message: string } | null>(null);
  const keyId = useId();

  async function run(action: () => Promise<string>) {
    setPending(true);
    setStatus(null);
    try {
      setStatus({ error: false, message: await action() });
    } catch (error) {
      setStatus({ error: true, message: error instanceof Error ? error.message : t('operationFailed') });
    } finally {
      setPending(false);
    }
  }

  const saveKey = (token: string) => run(async () => {
    const stored = await window.tokenMeter.credentials.set(provider.id, token);
    if (stored !== Boolean(token)) throw new Error(token ? t('apiKeySaveFailed') : t('apiKeyClearFailed'));
    onKeyChange(stored);
    setKeyDraft('');
    return stored ? t('apiKeySaved') : t('apiKeyCleared');
  });

  return (
    <>
      {provider.keyed ? (
        <form
          className="qp-cred-block"
          onSubmit={(event) => {
            event.preventDefault();
            if (pending || keyDraft.trim() === '') return;
            void saveKey(keyDraft.trim());
          }}
        >
          <div className="qp-cred-label-row">
            <label htmlFor={keyId}>API Key</label>
            {hasKey !== null ? (
              <span className={hasKey ? 'qp-badge ok' : 'qp-badge'}>{hasKey ? t('storedInKeychain') : t('notConfigured')}</span>
            ) : null}
          </div>
          <div className="qp-cred-inputs">
            <Input
              id={keyId}
              className="qp-cred-input"
              type="password"
              aria-label={`${provider.name} API Key`}
              value={keyDraft}
              placeholder={hasKey ? t('replaceApiKey') : t('enterApiKey')}
              disabled={pending}
              onChange={(event) => setKeyDraft(event.target.value)}
            />
            <Button variant="outline" size="sm" type="submit" disabled={pending || keyDraft.trim() === ''}>{t('saveInKeychain')}</Button>
            {hasKey ? (
              <Button variant="ghost" size="sm" type="button" disabled={pending} onClick={() => void saveKey('')}>{t('clearKey')}</Button>
            ) : null}
          </div>
        </form>
      ) : null}
      {provider.login ? (
        <div className="detail-row">
          <div className="qp-cred-label-inline">
            <span>{t('openCodeAccount')}</span>
            {goConfigured !== null ? (
              <span className={goConfigured ? 'qp-badge ok' : 'qp-badge'}>{goConfigured ? t('signedInHere') : t('signedOut')}</span>
            ) : null}
          </div>
          <div className="detail-control">
            <Button
              variant="outline" size="sm"
              type="button"
              disabled={pending}
              onClick={() => void run(async () => {
                const result = await window.tokenMeter.opencodeGo.login();
                if (!result.ok) {
                  if (result.reason === 'missing-cookie') throw new Error(t('finishOpenCodeSignIn'));
                  return t('signInCancelled');
                }
                onGoChange(true);
                return result.swiftRefresh === false ? t('signedInWaitForRefresh') : t('openCodeSignedIn');
              })}
            >
              {goConfigured ? t('openCodeSignInAgain') : t('openCodeSignIn')}
            </Button>
            {goConfigured ? (
              <Button
                variant="ghost" size="sm"
                type="button"
                disabled={pending}
                onClick={() => void run(async () => {
                  await window.tokenMeter.opencodeGo.logout();
                  onGoChange(false);
                  return t('openCodeSignedOut');
                })}
              >
                {t('signOut')}</Button>
            ) : null}
          </div>
        </div>
      ) : null}
      {status ? <p className={status.error ? 'status-error' : 'detail-note provider-saved'} role="status">{status.message}</p> : null}
    </>
  );
}

function CodexResetSettings({ providerEnabled, busy, onReadingsChanged }: {
  providerEnabled: boolean;
  busy: boolean;
  onReadingsChanged?: () => Promise<void>;
}) {
  const { t } = useI18n();
  const reset = useCodexReset(providerEnabled, busy, onReadingsChanged);
  return (
    <section className="qp-card qp-reset" aria-label={t('resetCard')}>
      <CodexResetAction providerEnabled={providerEnabled} busy={busy} reset={reset} />
      <CodexAutoSettings manual={reset.view} />
    </section>
  );
}

function DeviceAccount({ device, provider, onSave }: {
  device: WindowDevice;
  provider: string;
  onSave: SaveAccount;
}) {
  const { t } = useI18n();
  const fieldId = useId();
  const externalAccount = device.account ?? '';
  const [saved, setSaved] = useState(externalAccount);
  const [draft, setDraft] = useState(externalAccount);
  const [saving, setSaving] = useState(false);
  const [justSaved, setJustSaved] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const lastExternal = useRef(externalAccount);
  const name = device.name || device.id;
  const dirty = draft.trim() !== saved;

  useEffect(() => {
    if (externalAccount === lastExternal.current) return;
    lastExternal.current = externalAccount;
    if (!dirty && !saving) {
      setSaved(externalAccount);
      setDraft(externalAccount);
    }
  }, [externalAccount, dirty, saving]);

  async function commit() {
    const account = draft.trim();
    if (account === saved || saving) return;
    setSaving(true);
    setJustSaved(false);
    setError(null);
    try {
      await onSave({ deviceAccount: { provider, device: device.id, account } });
      setSaved(account);
      setDraft(account);
      setJustSaved(true);
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : t('deviceAccountSaveFailed'));
    } finally {
      setSaving(false);
    }
  }

  return (
    <>
      <div className="detail-row">
        <div>
          <label htmlFor={fieldId}>{name}</label>
          {justSaved && !dirty ? <p className="detail-note provider-saved" role="status">{t('saved')}</p> : null}
        </div>
        <div className="detail-control">
          <Input
            id={fieldId}
            className="provider-input"
            aria-label={t('deviceAccountName', { name })}
            value={draft}
            placeholder={t('autoDetect')}
            disabled={saving}
            aria-invalid={!!error}
            aria-describedby={error ? `${fieldId}-error` : undefined}
            onChange={(event) => { setDraft(event.target.value); setJustSaved(false); }}
            onKeyDown={(event) => { if (event.key === 'Enter') void commit(); }}
            onBlur={() => void commit()}
          />
          <Button
            variant="outline" size="sm"
            type="button"
            disabled={saving || !dirty}
            onMouseDown={(event) => event.preventDefault()}
            onClick={() => void commit()}
          >
            {t('save')}</Button>
        </div>
      </div>
      {error ? <p className="status-error" role="status" id={`${fieldId}-error`}>{error}</p> : null}
    </>
  );
}
