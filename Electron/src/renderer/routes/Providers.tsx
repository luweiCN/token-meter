import { useEffect, useMemo, useState } from 'react';

import type { WindowAccount, WindowPreferencePatch, WindowPreferences, WindowPrice, WindowReport, WindowView } from '../api.js';
import { ProviderMenuCard } from '../components/ProviderMenuCard.js';
import { QuotaProviders } from '../components/QuotaProviders.js';
import { formatTokens, formatUsdMicros, moneyInputFromMicros, moneyInputToUsdMicros } from '../format.js';
import { QUOTA_PROVIDERS, quotaProviderLabel } from '../providers.js';
import { useSettings } from '../stores/settingsStore.js';
import { mixFromTokens, tokensForShare, type TokenMix } from './usageEstimate.js';
import './providers.css';

const emptyPreferences: WindowPreferences = { deviceAccounts: {}, creditUsdPerPoint: {} };

/// 供应商页：接入、这一窗大约值多少钱、按模型估 Token，然后是菜单栏设置。
export function Providers() {
  const settings = useSettings();
  const [report, setReport] = useState<WindowReport | null>(null);
  const [preferences, setPreferences] = useState<WindowPreferences>(emptyPreferences);
  const [error, setError] = useState<string | null>(null);
  const [reload, setReload] = useState(0);

  useEffect(() => {
    let cancelled = false;
    void window.tokenMeter.windows.report({})
      .then((next) => {
        if (cancelled) return;
        setReport(next);
        setError(null);
      })
      .catch((unknownError: unknown) => {
        if (cancelled) return;
        setError(unknownError instanceof Error ? unknownError.message : '额度窗口加载失败');
      });
    void window.tokenMeter.windows.preferences()
      .then((next) => {
        if (!cancelled) setPreferences(next);
      })
      .catch(() => {
        if (!cancelled) setPreferences(emptyPreferences);
      });
    return () => { cancelled = true; };
  }, [reload]);

  const names = useMemo(() => {
    const aliases: Record<string, string> = {};
    for (const override of settings.providerOverrides) {
      if (override.displayName) aliases[override.providerId] = override.displayName;
    }
    return aliases;
  }, [settings.providerOverrides]);

  const grouped = useMemo(() => groupProviders(report), [report]);

  async function save(patch: WindowPreferencePatch, refresh: boolean) {
    const next = await window.tokenMeter.windows.savePreferences(patch);
    setPreferences(next);
    if (refresh) setReload((value) => value + 1);
  }

  return (
    <section className="view">
      <div className="vhead">
        <h1>供应商</h1>
        <span className="sub">接入账号，看这一窗大约值多少钱，再估算这些钱能用多少 Token</span>
      </div>

      <QuotaProviders />

      {report?.note ? <p className="muted" role="note">{report.note}</p> : null}
      {error ? <p className="status-error" role="status">额度窗口加载失败：{error}</p> : null}
      {report === null && !error ? <p className="muted" role="status">正在读取额度窗口…</p> : null}
      {report !== null && grouped.length === 0 && !error ? (
        <div className="card"><p className="muted">还没有额度窗口记录。成功的额度读数会从这一版开始保留。</p></div>
      ) : null}

      {grouped.map((group) => (
        <ProviderCard
          key={group.provider}
          providerName={quotaProviderLabel(group.provider, names[group.provider])}
          provider={group.provider}
          accounts={group.accounts}
          models={report?.models ?? []}
          prices={report?.prices ?? []}
          preferences={preferences}
          onSave={save}
        />
      ))}

      <ProviderMenuCard />
    </section>
  );
}

function groupProviders(report: WindowReport | null): Array<{ provider: string; accounts: WindowAccount[] }> {
  const source = Array.isArray(report?.groups) ? report.groups : report?.accounts ?? [];
  const rank = new Map(QUOTA_PROVIDERS.map((item, index) => [item.id, index]));
  const order: string[] = [];
  const byProvider = new Map<string, WindowAccount[]>();
  for (const account of source) {
    const list = byProvider.get(account.provider);
    if (list) list.push(account);
    else {
      order.push(account.provider);
      byProvider.set(account.provider, [account]);
    }
  }
  order.sort((a, b) => (rank.get(a) ?? 100) - (rank.get(b) ?? 100) || a.localeCompare(b));
  return order.filter((provider) => {
    const accounts = byProvider.get(provider) ?? [];
    if (rank.has(provider)) return true;
    return accounts.some((account) => account.windows.length > 0 || (account.balances ?? []).length > 0);
  }).map((provider) => ({ provider, accounts: byProvider.get(provider) ?? [] }));
}

function ProviderCard({ providerName, provider, accounts, models, prices, preferences, onSave }: {
  providerName: string;
  provider: string;
  accounts: WindowAccount[];
  models: WindowReport['models'];
  prices: WindowPrice[];
  preferences: WindowPreferences;
  onSave: (patch: WindowPreferencePatch, refresh: boolean) => Promise<void>;
}) {
  const [saveError, setSaveError] = useState<string | null>(null);
  async function save(patch: WindowPreferencePatch, refresh: boolean) {
    try {
      await onSave(patch, refresh);
      setSaveError(null);
    } catch (unknownError) {
      setSaveError(unknownError instanceof Error ? unknownError.message : '没有保存');
    }
  }
  return (
    <section className="card" aria-label={`${providerName} 用量估算`}>
      <div className="chead">
        <div>
          <h2>{providerName}</h2>
          <div className="desc">每台机器可以填它登录的账号。名字一样的算同一个，留空的放在一起。填错了只影响估算。</div>
        </div>
      </div>
      {saveError ? <p className="status-error" role="status">{saveError}</p> : null}
      {accounts.map((account) => (
        <AccountBlock
          key={`${account.hash ?? ''}:${account.label}`}
          provider={provider}
          account={account}
          models={models}
          prices={prices}
          preferences={preferences}
          onSave={save}
        />
      ))}
    </section>
  );
}

function AccountBlock({ provider, account, models, prices, preferences, onSave }: {
  provider: string;
  account: WindowAccount;
  models: WindowReport['models'];
  prices: WindowPrice[];
  preferences: WindowPreferences;
  onSave: (patch: WindowPreferencePatch, refresh: boolean) => Promise<void>;
}) {
  const known = account.windows.filter((window) => (window.worthSlices ?? 0) > 0 && window.worthMedianMicros !== undefined);
  const unknown = unknownLine(account.windows);
  const points = (account.balances ?? []).filter((balance) => balanceKind(balance.unit) === 'points');
  const dollars = (account.balances ?? []).filter((balance) => balanceKind(balance.unit) === 'usd');
  const accountKey = account.hash || account.label || '未指定';
  const savedRate = preferences.creditUsdPerPoint[provider]?.[accountKey];
  return (
    <div className="provider-account" aria-label={accountTitle(account.label)}>
      <div className="provider-account-name">{accountTitle(account.label)}</div>
      {account.windows.length === 0 && (account.balances ?? []).length === 0 ? <p className="muted">还没有额度读数。</p> : null}
      {known.length > 0 ? (
        <div className="stats">
          {known.map((window) => <WindowMoney key={window.id || window.label} window={window} />)}
        </div>
      ) : null}
      {unknown ? <p className="muted">{unknown}</p> : null}
      {(account.balances ?? []).map((balance) => (
        <p key={`${balance.label}:${balance.unit ?? ''}`} className="muted">
          {balance.label} {balance.amount}{balance.unit ? ` ${balance.unit}` : ''}
        </p>
      ))}
      {points.length > 0 ? (
        <label className="provider-rate">
          1 积分大约等于
          <RateInput
            saved={savedRate}
            onCommit={(usd) => onSave({ creditUsdPerPoint: { provider, account: accountKey, usd } }, false)}
          />
          美元
        </label>
      ) : null}
      <UsageEstimator
        provider={provider}
        account={account}
        models={models}
        prices={prices}
        known={known}
        pointBalances={points.map((balance) => Number(balance.amount)).filter((value) => Number.isFinite(value) && value > 0)}
        dollarBalances={dollars.map((balance) => Number(balance.amount)).filter((value) => Number.isFinite(value) && value > 0)}
        usdPerPoint={savedRate ?? 0}
      />
      {account.devices.length > 0 ? (
        <div className="provider-machines">
          {account.devices.map((device) => (
            <label key={device.id || device.name}>
              {device.name || device.id || '未命名机器'}
              <input
                key={`${device.id}:${device.account ?? ''}`}
                aria-label={`${device.name || device.id || '机器'} 的登录账号`}
                defaultValue={device.account ?? ''}
                placeholder="留空就和没填的机器放在一起"
                disabled={device.id === ''}
                onBlur={(event) => {
                  if (device.id === '') return;
                  const next = event.target.value.trim();
                  if (next === (device.account ?? '')) return;
                  void onSave({ deviceAccount: { provider, device: device.id, account: next } }, true);
                }}
              />
            </label>
          ))}
        </div>
      ) : null}
    </div>
  );
}

function accountTitle(label: string): string {
  if (label === '' || label === '未指定') return '还没分开的机器';
  return label;
}

function unknownLine(windows: WindowView[]): string | null {
  const labels = [...new Set(
    windows
      .filter((window) => !((window.worthSlices ?? 0) > 0 && window.worthMedianMicros !== undefined))
      .map((window) => window.label)
  )];
  if (labels.length === 0) return null;
  return `${labels.join('、')}还估不出。这一窗记下的用量还太少。`;
}

function WindowMoney({ window }: { window: WindowView }) {
  const median = window.worthMedianMicros ?? 0;
  const mean = window.worthMeanMicros;
  const slices = window.worthSlices ?? 0;
  let note = `按 ${slices} 段估算`;
  if (slices <= 1) note = '只记下一段，多走几段会更稳';
  else if (mean !== undefined && mean !== median) note = `按 ${slices} 段估算，平均 ${formatUsdMicros(mean)}`;
  return (
    <div className="stat" aria-label={window.label}>
      <div className="lb">{window.label}</div>
      <div className="v">{formatUsdMicros(median)}</div>
      <div className="sb">{note}</div>
    </div>
  );
}

function balanceKind(unit: string | undefined): 'usd' | 'points' | 'other' {
  const text = (unit ?? '').trim().toLowerCase();
  if (text === 'usd' || text === 'dollar' || text === 'dollars' || text === '$') return 'usd';
  if (text === '' || text === 'credits' || text === 'credit' || text === 'points' || text === 'point' || unit?.trim() === '积分') return 'points';
  return 'other';
}

function RateInput({ saved, onCommit }: { saved: number | undefined; onCommit: (usd: number | null) => Promise<void> }) {
  const [draft, setDraft] = useState<string | null>(null);
  const shown = draft ?? (saved === undefined ? '' : String(saved));
  return (
    <input
      aria-label="1 积分大约等于多少美元"
      inputMode="decimal"
      value={shown}
      placeholder="不填就不折算"
      onChange={(event) => setDraft(event.target.value)}
      onBlur={() => {
        const text = (draft ?? shown).trim();
        setDraft(null);
        if (text === '') {
          if (saved !== undefined) void onCommit(null);
          return;
        }
        const usd = Number(text);
        if (!Number.isFinite(usd) || usd < 0 || usd === saved) return;
        void onCommit(usd);
      }}
    />
  );
}

function UsageEstimator({ provider, account, models, prices, known, pointBalances, dollarBalances, usdPerPoint }: {
  provider: string;
  account: WindowAccount;
  models: WindowReport['models'];
  prices: WindowPrice[];
  known: WindowView[];
  pointBalances: number[];
  dollarBalances: number[];
  usdPerPoint: number;
}) {
  const options = useMemo(() => {
    const names = models
      .filter((row) => row.provider === undefined || row.provider === provider)
      .map((row) => row.model)
      .filter((model) => model !== '');
    return [...new Set(names)].sort();
  }, [models, provider]);
  const [windowId, setWindowId] = useState(known[0]?.id ?? '');
  const [amountText, setAmountText] = useState<string | null>(null);
  const [includeUsd, setIncludeUsd] = useState(false);
  const [rows, setRows] = useState<Array<{ key: number; model: string; percent: number }>>([
    { key: 1, model: options[0] ?? '', percent: 100 }
  ]);
  const [nextKey, setNextKey] = useState(2);
  const recorded = (account.inputTokens ?? 0) + (account.outputTokens ?? 0) + (account.cacheReadTokens ?? 0) + (account.cacheWriteTokens ?? 0);
  const [mix, setMix] = useState<TokenMix>(() => mixFromTokens(
    account.inputTokens ?? 0, account.outputTokens ?? 0, account.cacheReadTokens ?? 0, account.cacheWriteTokens ?? 0
  ));
  const selected = known.find((window) => window.id === windowId) ?? known[0];
  const suggested = selected?.worthMedianMicros;
  const text = amountText ?? (suggested !== undefined ? moneyInputFromMicros(suggested) : '');
  const typed = moneyInputToUsdMicros(text);
  const pointMicros = usdPerPoint > 0 ? Math.round(pointBalances.reduce((sum, value) => sum + value, 0) * usdPerPoint * 1_000_000) : 0;
  const dollarMicros = includeUsd ? Math.round(dollarBalances.reduce((sum, value) => sum + value, 0) * 1_000_000) : 0;
  const budget = typed === null ? null : typed + pointMicros + dollarMicros;
  const priceByModel = useMemo(() => new Map(prices.map((price) => [price.model, price])), [prices]);
  const modelSum = rows.reduce((sum, row) => sum + (Number.isFinite(row.percent) ? row.percent : 0), 0);
  const mixSum = mix.input + mix.output + mix.cacheRead + mix.cacheWrite;
  const listId = `models-${provider}-${account.hash ?? account.label}`;

  return (
    <div className="provider-estimate">
      <h3>用量估算</h3>
      <div className="provider-budget">
        {known.length > 1 ? (
          <label>
            用哪一窗
            <select aria-label="用哪一窗的金额" value={selected?.id ?? ''} onChange={(event) => {
              setWindowId(event.target.value);
              setAmountText(null);
            }}>
              {known.map((window) => <option key={window.id || window.label} value={window.id}>{window.label}</option>)}
            </select>
          </label>
        ) : null}
        <label>
          估算金额
          <input
            aria-label="估算金额"
            inputMode="decimal"
            value={text}
            placeholder="自己填一个金额"
            onChange={(event) => setAmountText(event.target.value)}
          />
        </label>
        {dollarBalances.length > 0 ? (
          <label>
            <input type="checkbox" checked={includeUsd} onChange={(event) => setIncludeUsd(event.target.checked)} />
            把美元余额加进去
          </label>
        ) : null}
      </div>
      <div className="provider-mix" aria-label="日常比例">
        <MixField label="输入" value={mix.input} onChange={(input) => setMix({ ...mix, input })} />
        <MixField label="输出" value={mix.output} onChange={(output) => setMix({ ...mix, output })} />
        <MixField label="缓存读取" value={mix.cacheRead} onChange={(cacheRead) => setMix({ ...mix, cacheRead })} />
        <MixField label="缓存写入" value={mix.cacheWrite} onChange={(cacheWrite) => setMix({ ...mix, cacheWrite })} />
      </div>
      <p className="muted">{recorded > 0 ? '比例来自已经记下的用量，可以改。' : '还没有用量比例，先用一组日常比例，可以改。'}</p>
      {mixSum !== 100 ? <p className="muted">输入、输出和缓存加起来要是 100%。</p> : null}
      <div className="provider-models">
        {rows.map((row) => (
          <div key={row.key} className="provider-model-row">
            <input
              aria-label="模型"
              list={listId}
              value={row.model}
              placeholder="模型"
              onChange={(event) => setRows(rows.map((item) => item.key === row.key ? { ...item, model: event.target.value } : item))}
            />
            <input
              aria-label="模型比例"
              type="number"
              min={0}
              max={100}
              value={row.percent}
              onChange={(event) => {
                const percent = Number(event.target.value);
                setRows(rows.map((item) => item.key === row.key ? { ...item, percent: Number.isFinite(percent) ? percent : 0 } : item));
              }}
            />
            <span>%</span>
            {rows.length > 1 ? (
              <button type="button" className="btn" onClick={() => setRows(rows.filter((item) => item.key !== row.key))}>移除</button>
            ) : null}
          </div>
        ))}
        <datalist id={listId}>
          {options.map((model) => <option key={model} value={model} />)}
        </datalist>
        <button type="button" className="btn" onClick={() => {
          setRows([...rows, { key: nextKey, model: '', percent: 0 }]);
          setNextKey(nextKey + 1);
        }}>再加一个模型</button>
      </div>
      {modelSum !== 100 ? <p className="muted">这几个模型加起来是 {modelSum}%，不是全部金额。</p> : null}
      <div className="hscroll">
        <table aria-label="用量估算">
          <thead>
            <tr><th>模型</th><th className="r">大约 Token</th></tr>
          </thead>
          <tbody>
            {rows.map((row) => {
              const price = priceByModel.get(row.model);
              const tokens = budget === null || mixSum !== 100 || price === undefined
                ? null
                : tokensForShare(budget, row.percent, mix, price);
              let text = '—';
              if (row.model === '') text = '先填模型';
              else if (price === undefined) text = '没有牌价';
              else if (mixSum !== 100 || budget === null) text = '—';
              else if (tokens === null) text = '没有这档的牌价';
              else text = formatTokens(tokens);
              return (
                <tr key={row.key}>
                  <td>{row.model || '未选模型'}</td>
                  <td className="r num">{text}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </div>
  );
}

function MixField({ label, value, onChange }: { label: string; value: number; onChange: (value: number) => void }) {
  return (
    <label>
      {label}
      <input
        type="number"
        min={0}
        max={100}
        value={value}
        onChange={(event) => {
          const next = Number(event.target.value);
          onChange(Number.isFinite(next) ? next : 0);
        }}
      />
    </label>
  );
}
