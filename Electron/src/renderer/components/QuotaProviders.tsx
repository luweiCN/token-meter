import { ArrowRight, KeyRound, RefreshCw, Settings2 } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useEffect, useId, useMemo, useRef, useState } from 'react';

import type { WindowAccount, WindowDevice, WindowPreferencePatch } from '../api.js';
import { QUOTA_PROVIDERS, quotaProviderLabel, type QuotaProvider } from '../providers.js';
import { settingsStore, useSettings } from '../stores/settingsStore.js';
import { useSettingsSave } from '../stores/useSettingsSave.js';
import { DetailDialog } from './DetailDialog.js';
import { ProviderBrandMark } from './ProviderBrandMark.js';
import { Input } from './ui/input.js';
import './quotaProviders.css';

type SaveAccount = (patch: WindowPreferencePatch) => Promise<void>;
export type QuotaRefreshError = string | { providerId?: string; message: string } | null;

export interface QuotaProviderManagerProps {
  accounts: WindowAccount[];
  initialProviderId?: string;
  refreshing?: boolean;
  refreshError?: QuotaRefreshError;
  onRefresh?: (providerId?: string) => Promise<void> | void;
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
  return (
    <Dialog.Root open={open} onOpenChange={onOpenChange}>
      <Dialog.Trigger asChild>
        <button className="btn quota-manage" type="button"><Settings2 size={15} aria-hidden="true" />管理供应商</button>
      </Dialog.Trigger>
      <DetailDialog title="管理供应商" wide>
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
  onSaveAccount,
  onOpenMenubar
}: QuotaProviderManagerProps) {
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

  const entries = useMemo<ProviderListEntry[]>(() => {
    const map = new Map<string, { id: string; name: string; provider?: QuotaProvider }>(
      QUOTA_PROVIDERS.map((provider) => [provider.id, { id: provider.id, name: provider.name, provider }])
    );
    for (const account of accounts) {
      if (!map.has(account.provider) && (account.windows.length > 0 || (account.balances ?? []).length > 0)) {
        map.set(account.provider, { id: account.provider, name: quotaProviderLabel(account.provider) });
      }
    }
    return [...map.values()].map((item) => {
      const override = settings.providerOverrides.find((candidate) => candidate.providerId === item.id);
      const displayName = quotaProviderLabel(item.id, override?.displayName);
      const enabled = override?.enabled ?? item.id !== 'antigravity';
      const hasData = accounts.some((account) => account.provider === item.id &&
        (account.windows.length > 0 || (account.balances ?? []).length > 0));
      const inMenubar = Boolean(item.provider?.menuWindows) && (override?.showInMenuBar ?? true);
      return { ...item, displayName, enabled, hasData, inMenubar };
    });
  }, [accounts, settings.providerOverrides]);

  const enabledEntries = entries.filter((entry) => entry.enabled);
  const disabledEntries = entries.filter((entry) => !entry.enabled);
  const orderedEntries = [...enabledEntries, ...disabledEntries];

  const [selectedId, setSelectedId] = useState<string>(() => {
    if (initialProviderId && entries.some((entry) => entry.id === initialProviderId)) return initialProviderId;
    return orderedEntries[0]?.id ?? QUOTA_PROVIDERS[0].id;
  });

  useEffect(() => {
    if (initialProviderId && entries.some((entry) => entry.id === initialProviderId)) {
      setSelectedId(initialProviderId);
    }
  }, [initialProviderId, entries]);

  const active = entries.find((entry) => entry.id === selectedId) ?? orderedEntries[0];
  const activeAccounts = useMemo(
    () => (active ? accounts.filter((account) => account.provider === active.id) : []),
    [accounts, active]
  );
  const devices = useMemo(() => {
    if (!active) return [];
    return [...new Map(
      activeAccounts
        .flatMap((account) => account.devices.filter((device) => device.id !== '').map((device) => [device.id, device] as const))
    ).values()];
  }, [active, activeAccounts]);

  function statusFor(entry: ProviderListEntry): { label: string; tone: 'ok' | 'warn' | 'muted' } {
    if (!entry.enabled) return { label: '已停用', tone: 'muted' };
    if (entry.hasData) return { label: '有额度记录', tone: 'ok' };
    if (entry.provider?.keyed && credStates[entry.id] === false) return { label: '待配置 Key', tone: 'warn' };
    if (entry.provider?.login && goConfigured === false) return { label: '待登录', tone: 'warn' };
    if (entry.provider?.keyed && credStates[entry.id] === true) return { label: '已配置 Key', tone: 'ok' };
    if (entry.provider?.login && goConfigured === true) return { label: '已登录', tone: 'ok' };
    return { label: '已启用', tone: 'ok' };
  }

  const renderGroup = (title: string, items: ProviderListEntry[]) => {
    if (items.length === 0) return null;
    return (
      <div className="qp-group">
        <div className="qp-group-head">
          <span>{title}</span>
          <span className="num">{items.length}</span>
        </div>
        <ul className="qp-list" aria-label={`${title}供应商`}>
          {items.map((entry) => {
            const status = statusFor(entry);
            const selected = active?.id === entry.id;
            return (
              <li key={entry.id}>
                <button
                  type="button"
                  className={selected ? 'qp-item active' : 'qp-item'}
                  aria-current={selected ? 'true' : undefined}
                  aria-label={`选择 ${entry.displayName}`}
                  onClick={() => setSelectedId(entry.id)}
                >
                  <span className="qp-item-mark"><ProviderBrandMark providerId={entry.id} /></span>
                  <span className="qp-item-body">
                    <span className="qp-item-name">{entry.displayName}</span>
                    <span className="qp-item-meta">{status.label}</span>
                  </span>
                  <span className={`qp-dot ${status.tone}`} aria-hidden="true" />
                </button>
              </li>
            );
          })}
        </ul>
      </div>
    );
  };

  return (
    <div className="qp-layout">
      <aside className="qp-sidebar" aria-label="供应商列表">
        {renderGroup('已启用', enabledEntries)}
        {renderGroup('未启用', disabledEntries)}
      </aside>
      <div className="qp-pane">
        {active ? (
          <ProviderDetailPane
            key={active.id}
            entry={active}
            accounts={activeAccounts}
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
  devices,
  credStored,
  onCredChange,
  goConfigured,
  onGoChange,
  refreshing,
  refreshError,
  onRefresh,
  onSaveAccount,
  onOpenMenubar
}: {
  entry: ProviderListEntry;
  accounts: WindowAccount[];
  devices: WindowDevice[];
  credStored: boolean | null;
  onCredChange: (stored: boolean) => void;
  goConfigured: boolean | null;
  onGoChange: (configured: boolean) => void;
  refreshing: boolean;
  refreshError: string | null;
  onRefresh?: (providerId?: string) => Promise<void> | void;
  onSaveAccount: SaveAccount;
  onOpenMenubar?: () => void;
}) {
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
    const chips: string[] = [];
    for (const account of accounts) {
      for (const w of account.windows) {
        if (w.remainingPercent !== undefined) {
          chips.push(`${w.label} 剩 ${Math.round(w.remainingPercent)}%`);
        }
      }
      for (const b of account.balances ?? []) {
        if (b.amount && b.amount !== '0' && b.amount !== '0.00') {
          chips.push(`${b.label} ${b.amount}${b.unit ? ` ${b.unit}` : ''}`);
        }
      }
    }
    return chips.slice(0, 4);
  }, [accounts]);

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
            {provider ? <p className="detail-note">{provider.how}</p> : null}
          </div>
        </div>
        <div className="qp-hero-actions">
          {onRefresh ? (
            <button type="button" className="btn qp-refresh-btn" disabled={refreshing} onClick={() => void onRefresh(id)}>
              <RefreshCw size={13} className={refreshing ? 'spin' : undefined} aria-hidden="true" />
              {refreshing ? '刷新中' : '刷新'}
            </button>
          ) : null}
          {provider ? (
            <label className="qp-enable-toggle">
              <span>读取额度</span>
              <button
                type="button"
                className={enabled ? 'sw on' : 'sw'}
                aria-label={`启用 ${provider.name}`}
                aria-pressed={enabled}
                disabled={saving}
                onClick={() => apply((current) => {
                  const item = current.providerOverrides.find((candidate) => candidate.providerId === id);
                  const isEnabled = item?.enabled ?? id !== 'antigravity';
                  return { providerEnabled: { [id]: !isEnabled } };
                })}
              />
            </label>
          ) : null}
        </div>
      </header>

      {refreshError ? <p role="status" className="status-error">额度刷新失败：{refreshError}</p> : null}

      {summaryChips.length > 0 ? (
        <div className="qp-live-strip" aria-label="当前额度摘要">
          <span className="qp-live-label">当前读数</span>
          <div className="qp-live-chips">
            {summaryChips.map((chip) => <span key={chip} className="qp-chip num">{chip}</span>)}
          </div>
        </div>
      ) : null}

      {provider ? (
        <fieldset className="detail-fields" disabled={saving}>
          {provider.keyed || provider.login ? (
            <section className="qp-card" aria-label="连接凭证">
              <div className="qp-card-head">
                <h3><KeyRound size={14} aria-hidden="true" />连接凭证</h3>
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

          <section className="qp-card" aria-label="显示与菜单栏">
            <div className="qp-card-head">
              <h3>显示与菜单栏</h3>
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
                <label htmlFor={nameId}>显示名</label>
                {nameSaved && nameDraft === null
                  ? <p className="detail-note provider-saved" role="status">已保存</p>
                  : <p className="detail-note">用于菜单栏与额度页面中的展示名称。</p>}
              </div>
              <div className="detail-control">
                <Input
                  id={nameId}
                  className="provider-input"
                  aria-label={`${provider.name} 显示名`}
                  value={nameDraft ?? displayName}
                  placeholder={provider.shortName ?? provider.name}
                  onChange={(event) => { setNameDraft(event.target.value); setNameSaved(false); }}
                />
                <button className="btn" type="submit" disabled={nameDraft === null || nameDraft.trim() === displayName}>保存</button>
                {hasCustomName ? (
                  <button
                    className="btn ghost"
                    type="button"
                    onClick={() => void save({ providerDisplayNames: { [id]: '' } }).then((ok) => {
                      if (ok) {
                        setNameDraft(null);
                        setNameSaved(true);
                      }
                    })}
                  >
                    恢复默认
                  </button>
                ) : null}
              </div>
            </form>

            {provider.menuWindows ? (
              <div className="detail-row">
                <div>
                  <span>在菜单栏显示</span>
                  <p className="detail-note">
                    {provider.menuWindows.length > 1
                      ? '图形与数字窗口可在「菜单栏外观」中结合实时预览调整。'
                      : '控制该供应商是否显示在顶部菜单栏。'}
                  </p>
                </div>
                <div className="detail-control">
                  {onOpenMenubar && provider.menuWindows.length > 1 ? (
                    <button type="button" className="qp-inline-link" onClick={onOpenMenubar}>
                      菜单栏窗口 <ArrowRight size={13} aria-hidden="true" />
                    </button>
                  ) : null}
                  <button
                    type="button"
                    className={visibleInMenubar ? 'sw on' : 'sw'}
                    aria-pressed={visibleInMenubar}
                    aria-label={`${provider.name} 菜单栏显示`}
                    onClick={() => apply((current) => {
                      const item = current.providerOverrides.find((candidate) => candidate.providerId === id);
                      const isVisible = item?.showInMenuBar ?? true;
                      return { providerMenubarVisible: { [id]: !isVisible } };
                    })}
                  />
                </div>
              </div>
            ) : null}
          </section>

          {id === 'codex' ? (
            <CodexResetSettings
              providerEnabled={enabled}
              onChange={() => apply((current) => ({ codexResetAutoRedeemEnabled: !current.codexResetAutoRedeemEnabled }))}
            />
          ) : null}

          {saveError ? <p role="status" className="status-error">设置保存失败：{saveError}</p> : null}
        </fieldset>
      ) : null}

      {devices.length > 0 ? (
        <section className="qp-card" aria-label="设备账号">
          <div className="qp-card-head">
            <h3>设备账号</h3>
            <span className="entry-meta">{devices.length} 台</span>
          </div>
          <p className="detail-note qp-devices-note">为不同设备填写相同账号名可将它们合并到同一额度窗口；留空则自动识别。</p>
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
      setStatus({ error: true, message: error instanceof Error ? error.message : '操作失败' });
    } finally {
      setPending(false);
    }
  }

  const saveKey = (token: string) => run(async () => {
    const stored = await window.tokenMeter.credentials.set(provider.id, token);
    if (stored !== Boolean(token)) throw new Error(token ? 'API Key 保存失败' : 'API Key 清除失败');
    onKeyChange(stored);
    setKeyDraft('');
    return stored ? 'API Key 已存入钥匙串' : 'API Key 已清除';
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
              <span className={hasKey ? 'qp-badge ok' : 'qp-badge'}>{hasKey ? '已存入钥匙串' : '未配置'}</span>
            ) : null}
          </div>
          <div className="qp-cred-inputs">
            <Input
              id={keyId}
              className="qp-cred-input"
              type="password"
              aria-label={`${provider.name} API Key`}
              value={keyDraft}
              placeholder={hasKey ? '输入新 API Key 以覆盖' : '输入 API Key'}
              disabled={pending}
              onChange={(event) => setKeyDraft(event.target.value)}
            />
            <button className="btn" type="submit" disabled={pending || keyDraft.trim() === ''}>存入钥匙串</button>
            {hasKey ? (
              <button className="btn ghost" type="button" disabled={pending} onClick={() => void saveKey('')}>清除</button>
            ) : null}
          </div>
        </form>
      ) : null}
      {provider.login ? (
        <div className="detail-row">
          <div className="qp-cred-label-inline">
            <span>OpenCode 账号</span>
            {goConfigured !== null ? (
              <span className={goConfigured ? 'qp-badge ok' : 'qp-badge'}>{goConfigured ? '应用内已登录' : '未登录'}</span>
            ) : null}
          </div>
          <div className="detail-control">
            <button
              className="btn"
              type="button"
              disabled={pending}
              onClick={() => void run(async () => {
                const result = await window.tokenMeter.opencodeGo.login();
                if (!result.ok) {
                  if (result.reason === 'missing-cookie') throw new Error('请完成登录并停留在用量页。');
                  return '登录已取消';
                }
                onGoChange(true);
                return result.swiftRefresh === false ? '已登录。额度将在下次刷新时更新。' : '已登录 OpenCode Go';
              })}
            >
              {goConfigured ? '重新登录' : '登录 OpenCode Go'}
            </button>
            {goConfigured ? (
              <button
                className="btn ghost"
                type="button"
                disabled={pending}
                onClick={() => void run(async () => {
                  await window.tokenMeter.opencodeGo.logout();
                  onGoChange(false);
                  return '已退出 OpenCode Go';
                })}
              >
                退出
              </button>
            ) : null}
          </div>
        </div>
      ) : null}
      {status ? <p className={status.error ? 'status-error' : 'detail-note provider-saved'} role="status">{status.message}</p> : null}
    </>
  );
}

function CodexResetSettings({ providerEnabled, onChange }: {
  providerEnabled: boolean;
  onChange: (enabled: boolean) => void;
}) {
  const settings = useSettings();
  const enabled = settings.codexResetAutoRedeemEnabled;
  useEffect(() => {
    if (!enabled || !providerEnabled) return;
    const timer = window.setInterval(() => { void settingsStore.load().catch(() => {}); }, 30_000);
    return () => window.clearInterval(timer);
  }, [enabled, providerEnabled]);
  return (
    <section className="qp-card" aria-label="重置卡">
      <div className="qp-card-head">
        <h3>重置卡</h3>
      </div>
      <div className="detail-row">
        <div>
          <span>到期前自动使用</span>
          <p className="detail-note">到期前 1 小时内尝试使用，需保持 TokenMeter 运行并联网。</p>
        </div>
        <button
          type="button"
          className={enabled ? 'sw on' : 'sw'}
          aria-label="重置卡到期前自动使用"
          aria-pressed={enabled}
          onClick={() => onChange(!enabled)}
        />
      </div>
      {enabled ? (
        <p className="detail-note" role="status">
          {!providerEnabled ? 'Codex 已停用，自动使用已暂停' : settings.codexResetAutoRedeemStatus ?? '等待检查重置卡'}
        </p>
      ) : null}
    </section>
  );
}

function DeviceAccount({ device, provider, onSave }: {
  device: WindowDevice;
  provider: string;
  onSave: SaveAccount;
}) {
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
      setError(failure instanceof Error ? failure.message : '设备账号保存失败');
    } finally {
      setSaving(false);
    }
  }

  return (
    <>
      <div className="detail-row">
        <div>
          <label htmlFor={fieldId}>{name}</label>
          {justSaved && !dirty ? <p className="detail-note provider-saved" role="status">已保存</p> : null}
        </div>
        <div className="detail-control">
          <Input
            id={fieldId}
            className="provider-input"
            aria-label={`${name} 的登录账号`}
            value={draft}
            placeholder="自动识别"
            disabled={saving}
            aria-invalid={!!error}
            aria-describedby={error ? `${fieldId}-error` : undefined}
            onChange={(event) => { setDraft(event.target.value); setJustSaved(false); }}
            onKeyDown={(event) => { if (event.key === 'Enter') void commit(); }}
            onBlur={() => void commit()}
          />
          <button
            className="btn"
            type="button"
            disabled={saving || !dirty}
            onMouseDown={(event) => event.preventDefault()}
            onClick={() => void commit()}
          >
            保存
          </button>
        </div>
      </div>
      {error ? <p className="status-error" role="status" id={`${fieldId}-error`}>{error}</p> : null}
    </>
  );
}
