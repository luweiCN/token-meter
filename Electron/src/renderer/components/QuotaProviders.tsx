import type { ReactNode } from 'react';
import { useEffect, useState } from 'react';

import { Input } from './ui/input.js';
import { showToast } from './toast.js';
import { QUOTA_PROVIDERS, quotaProviderLabel } from '../providers.js';
import { settingsStore, useSettings } from '../stores/settingsStore.js';
import type { SettingsApplyRequest } from '../stores/settingsStore.js';

/// 显示名、启停、应用内密钥和 Codex 重置卡。仍写入 provider_config_overrides 与原有设置项。
export function QuotaProviders() {
  const settings = useSettings();
  const [savedTick, setSavedTick] = useState(false);
  const apply = (patch: Promise<SettingsApplyRequest>) => {
    void patch.then((result) => {
      if (result.status === 'failed') {
        showToast('error', `设置保存失败：${result.error?.message ?? '未知设置错误'}`);
        return;
      }
      showToast('ok', '已保存');
      setSavedTick(true);
      window.setTimeout(() => setSavedTick(false), 2000);
    }).catch((error: unknown) => {
      showToast('error', `设置保存失败：${error instanceof Error ? error.message : '未知设置错误'}`);
    });
  };

  return (
    <div className="card" aria-label="供应商额度接入">
      <div className="chead">
        <div>
          <h2>供应商额度接入</h2>
        </div>
        <span className={savedTick ? 'savetick show' : 'savetick'}>已保存 ✓</span>
      </div>
      <div>
        {QUOTA_PROVIDERS.map((provider) => {
          const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
          const enabled = override?.enabled ?? (provider.id !== 'antigravity');
          return (
            <QuotaProviderRow
              key={provider.id}
              provider={provider}
              savedName={quotaProviderLabel(provider.id, override?.displayName)}
              enabled={enabled}
              onSave={(name) => {
                apply(settingsStore.applyPatch({ providerDisplayNames: { [provider.id]: name } }));
              }}
              onToggle={() => {
                apply(settingsStore.applyPatch({ providerEnabled: { [provider.id]: !enabled } }));
              }}
            >
              {provider.id === 'codex' ? (
                <CodexResetSettings
                  providerEnabled={enabled}
                  onChange={(value) => apply(settingsStore.applyPatch({ codexResetAutoRedeemEnabled: value }))}
                />
              ) : null}
            </QuotaProviderRow>
          );
        })}
      </div>
    </div>
  );
}

function QuotaProviderRow({
  children,
  provider,
  savedName,
  enabled,
  onSave,
  onToggle
}: {
  children?: ReactNode;
  provider: { id: string; name: string; pill: string; how: string; src: string; keyed?: boolean; login?: boolean };
  savedName: string;
  enabled: boolean;
  onSave: (name: string) => void;
  onToggle: () => void;
}) {
  const [draft, setDraft] = useState(savedName);
  useEffect(() => {
    setDraft(savedName);
  }, [savedName]);
  const dirty = draft.trim() !== savedName;
  const [hasKey, setHasKey] = useState<boolean | null>(null);
  const [keyDraft, setKeyDraft] = useState('');
  useEffect(() => {
    if (!provider.keyed) return;
    void window.tokenMeter.credentials.state(provider.id).then(setHasKey).catch(() => setHasKey(null));
  }, [provider.id, provider.keyed]);
  const [goConfigured, setGoConfigured] = useState<boolean | null>(null);
  useEffect(() => {
    if (!provider.login) return;
    void window.tokenMeter.opencodeGo.status().then((state) => setGoConfigured(state.configured))
      .catch(() => setGoConfigured(null));
  }, [provider.id, provider.login]);

  const startGoLogin = () => {
    void window.tokenMeter.opencodeGo.login()
      .then((result) => {
        if (result.ok) {
          setGoConfigured(true);
          showToast('ok', 'OpenCode Go 已登录，用量已刷新');
        } else if (result.reason === 'missing-cookie') {
          showToast('error', '登录态未捕获：请在弹窗中完成登录并停留在用量页');
        } else {
          showToast('error', '登录已取消');
        }
      })
      .catch((error: unknown) => {
        showToast('error', `登录失败：${error instanceof Error ? error.message : '未知错误'}`);
      });
  };
  const logoutGo = () => {
    void window.tokenMeter.opencodeGo.logout()
      .then(() => {
        setGoConfigured(false);
        showToast('ok', '已退出 OpenCode Go');
      })
      .catch(() => setGoConfigured(false));
  };
  const saveKey = (token: string) => {
    void window.tokenMeter.credentials.set(provider.id, token)
      .then((stored) => {
        setHasKey(stored);
        setKeyDraft('');
        showToast('ok', stored ? 'API Key 已存入钥匙串' : 'API Key 已清除');
      })
      .catch((error: unknown) => {
        showToast('error', `API Key 保存失败：${error instanceof Error ? error.message : '未知错误'}`);
      });
  };

  return (
    <div className="qprov" data-state={enabled ? 'ok' : 'none'}>
      <div className="setrow">
        <button
          type="button"
          className={enabled ? 'sw on' : 'sw'}
          aria-pressed={enabled}
          aria-label={`启用 ${provider.name}`}
          onClick={onToggle}
        />
        <b className="qname">{savedName}</b>
        <span className="pill">{!enabled ? '已停用' : provider.keyed && hasKey ? '钥匙串' : provider.pill}</span>
        <div className="grow" />
        <input
          type="text"
          value={draft}
          aria-label={`${provider.name} 显示名`}
          placeholder={provider.name}
          onChange={(event) => setDraft(event.target.value)}
        />
        <button className="btn savebtn" type="button" disabled={!dirty} onClick={() => onSave(draft.trim())}>
          保存
        </button>
      </div>
      <div className="qbody">
        <div className="qcred">
          <span>{provider.how}</span>
          <span className="qsrc num">{provider.src}</span>
        </div>
        {children}
        {provider.keyed ? (
          <div className="qcred qkeyrow">
            <Input
              type="password"
              value={keyDraft}
              aria-label={`${provider.name} API Key`}
              placeholder={hasKey ? '已配置（输入新 Key 可覆盖）' : '在此粘贴 API Key'}
              onChange={(event) => setKeyDraft(event.target.value)}
            />
            <button className="btn savebtn" type="button" disabled={keyDraft.trim() === ''} onClick={() => saveKey(keyDraft.trim())}>
              存入钥匙串
            </button>
            {hasKey ? <button className="btn" type="button" onClick={() => saveKey('')}>清除</button> : null}
          </div>
        ) : null}
        {provider.login ? (
          <div className="qcred qkeyrow">
            <button className="btn savebtn" type="button" onClick={startGoLogin}>登录 OpenCode Go</button>
            {goConfigured === true ? (
              <>
                <span className="pill">已配置</span>
                <button className="btn" type="button" onClick={logoutGo}>退出</button>
              </>
            ) : goConfigured === false ? <span className="pill">未配置</span> : null}
          </div>
        ) : null}
      </div>
    </div>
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
    <div className="qreset">
      <div className="setrow">
        <button
          type="button"
          className={enabled ? 'sw on' : 'sw'}
          aria-pressed={enabled}
          aria-label="重置卡到期前自动使用"
          aria-describedby="codex-reset-description"
          onClick={() => onChange(!enabled)}
        />
        <span>重置卡到期前自动使用</span>
      </div>
      <p id="codex-reset-description">到期前 1 小时内尝试使用。需要 TokenMeter 运行且联网，是否可重置由 Codex 判断。</p>
      {enabled ? <p role="status">{!providerEnabled ? 'Codex 已停用，自动使用已暂停' : settings.codexResetAutoRedeemStatus ?? '等待检查重置卡'}</p> : null}
    </div>
  );
}
