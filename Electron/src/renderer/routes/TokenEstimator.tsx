import { Plus, X } from 'lucide-react';
import { useState, type FormEvent } from 'react';
import type { TokenPlanAllocation, TokenPlanEstimate, TokenPlanPreview } from '../api.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { Button } from '../components/ui/button.js';
import { Choice } from '../components/ui/choice.js';
import { Input } from '../components/ui/input.js';
import { ProviderDot } from './ProviderQuotaCard.js';
import { usePlanPreview } from '../hooks/usePlanPreview.js';
import { formatMoneyValue } from '../format.js';
import { useI18n } from '../i18n/index.js';
import { quotaWindowLabel } from '../providers.js';
import { scopeIsCurrent, type ProviderQuota } from './quotaData.js';
import {
  parseBudgetShare, parseTokenCount, percentOfBudget, planInput, TOKEN_MILLION, usesFullBudget,
  type TokenEstimatorScope, type TokenPlan, type TokenPlanEntry, type TokenQuotaPool,
} from './tokenEstimate.js';
import type { ProviderTokenPlans, TokenPlanChange } from './tokenPlanStore.js';

export type PlanSelection = { provider: string; id?: string };
interface Draft extends TokenPlanEntry { key: string; }

export function TokenEstimator({ quotas, saved, selection, onSelect, onChange, saving, now }: {
  quotas: ProviderQuota[]; saved: ReadonlyMap<string, ProviderTokenPlans>;
  selection: PlanSelection | null; onSelect: (value: PlanSelection | null) => void;
  onChange: (provider: string, change: TokenPlanChange) => Promise<boolean>; saving: boolean;
  now?: number;
}) {
  const i18n = useI18n();
  const [search, setSearch] = useState('');
  const currentNow = Math.max(now ?? 0, Date.now());
  const currentScopes = (scopes: readonly TokenEstimatorScope[]) => scopes.filter((scope) => scopeIsCurrent(scope, currentNow));
  const query = search.trim().toLocaleLowerCase(i18n.locale);
  const available = quotas.filter((quota) => currentScopes(quota.scopes).some((scope) => scope.models.length));
  const visible = quotas.flatMap((quota) => {
    const plans = (saved.get(quota.id)?.plans ?? []).filter((plan) =>
      (plan.name + ' ' + quota.name).toLocaleLowerCase(i18n.locale).includes(query));
    return plans.length ? [{ quota, plans }] : [];
  });
  const selected = selection ?? (visible[0] ? { provider: visible[0].quota.id, id: visible[0].plans[0].id } : null);
  const quota = quotas.find(({ id }) => id === selected?.provider);
  const activeScopes = quota ? currentScopes(quota.scopes) : [];
  const collection = quota ? saved.get(quota.id) : undefined;
  const plan = collection?.plans.find(({ id }) => id === selected?.id);

  return <div className="tm-plans-layout">
    <aside className="tm-plans-list">
      <Input type="search" aria-label={i18n.t('searchPlans')} placeholder={i18n.t('searchPlans')}
        value={search} onChange={(event) => setSearch(event.target.value)} />
      {visible.map(({ quota: group, plans }) => <section key={group.id}>
        <h3 className="tm-inline"><ProviderDot provider={group.id} />{group.name}</h3>
        {plans.map((item) => <Button variant="outline" className="tm-plan-entry" key={item.id}
          data-selected={item.id === selected?.id && group.id === selected.provider}
          onClick={() => onSelect({ provider: group.id, id: item.id })}>
          <strong className="truncate" title={item.name}>{item.name}</strong>
          {saved.get(group.id)?.activeId === item.id && <span className="tm-badge" data-tone="ok">{i18n.t('defaultBadge')}</span>}
        </Button>)}
      </section>)}
      {!visible.length && <p className="tm-muted">{i18n.t('noPlan')}</p>}
    </aside>
    <div className="tm-plans-main">
      {selected && !selected.id && <Choice label={i18n.t('chooseProvider')} value={selected.provider || undefined}
        options={available.map(({ id, name }) => ({ value: id, label: name }))}
        onChange={(provider) => onSelect({ provider })} />}
      {quota && (activeScopes.length > 0 || plan) ? (
        <PlanEditor key={quota.id + ':' + (plan?.id ?? '')} scopes={activeScopes} plan={plan} now={currentNow}
          provider={quota.name} active={Boolean(plan && collection?.activeId === plan.id)} saving={saving}
          onSave={async (next) => {
            const ok = await onChange(quota.id, { type: 'save', plan: next });
            if (ok) onSelect({ provider: quota.id, id: next.id });
            return ok;
          }}
          onDefault={(id) => onChange(quota.id, { type: 'select', id })}
          onDelete={async (id) => {
            const ok = await onChange(quota.id, { type: 'delete', id });
            if (ok) onSelect(null);
            return ok;
          }} />
      ) : !selected && <p className="tm-muted">{i18n.t('noPlan')}</p>}
    </div>
  </div>;
}

function preferredScope(scopes: TokenEstimatorScope[]) {
  return scopes.reduce((best, item) => (item.models.length ? item.budgetMicros ?? -1 : -2) >
    (best.models.length ? best.budgetMicros ?? -1 : -2) ? item : best);
}

function newEntry(scope: TokenEstimatorScope, entries: Draft[]): Draft {
  const available = scope.models.filter((model) => !entries.some((entry) => entry.modelId === model.id));
  const model = available.find((item) => (item.usdPerMillion ?? 0) > 0) ?? available[0];
  const used = entries.reduce((total, entry) => total + (entry.mode === 'share' ? parseBudgetShare(entry.value) ?? 0 : 0), 0);
  const mode = entries[0]?.mode ?? (scope.budgetMicros === undefined ? 'tokens' : 'share');
  return {
    key: crypto.randomUUID(), modelId: model?.id ?? '', pool: scope.pool, mode,
    value: mode === 'tokens' ? '' : String(Math.max(0, (10_000 - used) / 100)),
  };
}

function scopeGroups(scopes: readonly TokenEstimatorScope[]) {
  const groups = new Map<TokenQuotaPool, TokenEstimatorScope[]>();
  for (const scope of scopes) {
    const pool = scope.pool ?? '';
    const matches = groups.get(pool) ?? [];
    matches.push(scope);
    groups.set(pool, matches);
  }
  return groups;
}

function PlanEditor({ scopes, plan, now, provider, active, saving, onSave, onDefault, onDelete }: {
  scopes: TokenEstimatorScope[]; plan?: TokenPlan; now: number; provider: string; active: boolean; saving: boolean;
  onSave: (value: TokenPlan) => Promise<boolean>;
  onDefault: (id: string) => Promise<boolean>; onDelete: (id: string) => Promise<boolean>;
}) {
  const i18n = useI18n();
  const currentNow = Math.max(now, Date.now());
  const groups = scopeGroups(scopes.filter((scope) => scopeIsCurrent(scope, currentNow)));
  const [name, setName] = useState(plan?.name ?? '');
  const [scopeIds, setScopeIds] = useState(plan?.referenceScopes ?? {});
  const [confirm, setConfirm] = useState(false);
  const [failure, setFailure] = useState(false);
  const [draft, setDraft] = useState<Draft[]>(() => plan
    ? plan.entries.map((entry) => ({
        ...entry, key: crypto.randomUUID(),
        value: entry.mode === 'tokens' ? String((parseTokenCount(entry.value) ?? 0) / TOKEN_MILLION) : entry.value,
      }))
    : [...groups.values()].filter((scope) => preferredScope(scope).models.length > 0)
      .map((scope) => newEntry(preferredScope(scope), [])));

  const sections = [...groups].map(([pool, choices]) => {
    const scope = choices.find(({ id }) => id === scopeIds[pool]) ?? preferredScope(choices);
    return { pool, choices, scope, rows: draft.filter((row) => (row.pool ?? '') === pool) };
  });
  const referenceScopes = Object.fromEntries(sections.map(({ pool, scope }) => [pool, scope.id]));
  const normalized = draft.map(({ modelId, mode, value, pool }): TokenPlanEntry => ({
    modelId, mode, pool, value: mode === 'tokens' ? String(parseTokenCount(value, true) ?? '') : value.trim(),
  }));
  const requests = sections.map(({ pool, scope }): TokenPlanPreview => ({
    scope: { budgetMicros: scope.budgetMicros, models: scope.models },
    entries: normalized.filter((entry) => (entry.pool ?? '') === pool).map(planInput),
  }));
  const preview = usePlanPreview(requests);
  const previewReady = Boolean(preview?.items && sections.every(({ rows }, index) =>
    !rows.length || (preview.items?.[index] && !preview.items[index].error && !preview.items[index].allocations.some((item) => item.issue))));
  const validInputs = normalized.length > 0 && normalized.every((entry) =>
    sections.some(({ pool, scope }) => pool === (entry.pool ?? '') && scope.models.some(({ id }) => id === entry.modelId)) &&
    planInput(entry).quantity !== undefined);
  const fullWindows = validInputs && previewReady && sections.every(({ scope, rows }, index) =>
    !rows.length || ((scope.budgetSource === 'window' || scope.budgetSource === 'historicalWindow') &&
      usesFullBudget(preview?.items?.[index], scope.budgetMicros) && rows.every(row => row.mode === 'share')));
  const results = sections.flatMap(({ scope, rows }, index) => {
    const estimate = preview?.items?.[index];
    return estimate && rows.length ? [{ estimate, name: scope.pool === '3p' ? 'C/G' : scope.poolLabel }] : [];
  });
  const canSave = name.trim() !== '' && previewReady && validInputs && !saving;

  function patch(key: string, fields: Partial<Draft>) {
    setDraft((old) => old.map((row) => row.key === key ? { ...row, ...fields } : row));
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!canSave) return;
    setFailure(!await onSave({ id: plan?.id ?? crypto.randomUUID(), name: name.trim(), entries: normalized, referenceScopes }));
  }

  return <form className="tm-plan-editor" onSubmit={save}>
    <header className="tm-plan-header">
      <Input aria-label={i18n.t('planName')} placeholder={i18n.t('planNameExample')} value={name}
        required maxLength={60} onChange={(event) => setName(event.target.value)} />
      <span className="tm-badge" data-tone="info">{provider}</span>
      {active && <span className="tm-badge" data-tone="ok">{i18n.t('defaultPlan')}</span>}
      <div className="grow" />
      {plan && !active && <Button type="button" variant="ghost" size="sm" disabled={saving}
        onClick={async () => setFailure(!await onDefault(plan.id))}>{i18n.t('setDefault')}</Button>}
      {plan && <Button type="button" variant="outline" size="sm" disabled={saving}
        onClick={async () => setFailure(!await onSave({ ...plan, id: crypto.randomUUID(), name: i18n.t('copyName', { name: plan.name }) }))}>
        {i18n.t('duplicate')}
      </Button>}
      {plan && <Button type="button" variant="outline" size="sm" className="tm-danger" disabled={saving}
        onClick={() => setConfirm(true)}>{i18n.t('delete')}</Button>}
      <Button type="submit" size="sm" disabled={!canSave}>{i18n.t('save')}</Button>
    </header>
    {confirm && plan && <div className="tm-inline" role="status">{i18n.t('confirmDelete', { name: plan.name })}
      <Button type="button" size="xs" variant="ghost" onClick={() => setConfirm(false)}>{i18n.t('cancel')}</Button>
      <Button type="button" size="xs" variant="destructive" disabled={saving}
        onClick={async () => setFailure(!await onDelete(plan.id))}>{i18n.t('delete')}</Button>
    </div>}
    {failure && <p className="tm-danger" role="alert">{i18n.t('saveFailed')}</p>}
    <div className="tm-editor-columns">
      <div className="tm-editor-pools">{sections.map(({ pool, choices, scope, rows }, index) => {
        const estimate = preview?.items?.[index];
        const mode = rows[0]?.mode ?? 'share';
        const share = rows.reduce((sum, row) => sum + (row.mode === 'share' ? parseBudgetShare(row.value) ?? 0 : 0), 0);
        const label = scope.poolLabel || (pool === 'other' ? i18n.t('otherPool') : i18n.t('models'));
        const seeScope = (item: TokenEstimatorScope) => {
          if (item.providerOnly) return i18n.t('providerModels');
          if (item.budgetSource === 'credits') return [item.label, i18n.t('credits')].filter(Boolean).join(' · ');
          if (i18n.locale !== 'zh-CN') return item.label;
          return item.label.replace(/\b\d+[hd]$/, part => quotaWindowLabel(part, i18n.locale));
        };
        const usesBudget = rows.some(row => row.mode === 'share');
        const budgetLabel = scope.budgetSource === 'credits' ? 'creditBudget' :
          scope.budgetSource === 'historicalWindow' ? 'historicalBudget' : 'fullWindowBudget';

        function changeMode(value: TokenPlanEntry['mode']) {
          setDraft((old) => old.map((entry) => {
            if ((entry.pool ?? '') !== pool || entry.mode === value) return entry;
            const allocation = estimate?.allocations.find((item) => item.modelId === entry.modelId);
            const percent = allocation?.costMicros === undefined ? undefined : percentOfBudget(allocation.costMicros, scope.budgetMicros);
            const suggested = value === 'tokens' ? (allocation?.tokens === undefined ? undefined : allocation.tokens / TOKEN_MILLION) : percent;
            return { ...entry, mode: value, value: suggested === undefined ? '' : String(Number(suggested.toFixed(4))) };
          }));
        }

        return <section className="tm-panel tm-editor-pool" key={pool}>
          <header className="tm-inline">
            <h3>{label}</h3><div className="grow" />
            <div className="tm-inline">
              <Button type="button" variant="ghost" size="xs" aria-pressed={mode === 'share'}
                disabled={scope.budgetMicros === undefined || !rows.length} onClick={() => changeMode('share')}>{i18n.t('budget')}</Button>
              <Button type="button" variant="ghost" size="xs" aria-pressed={mode === 'tokens'}
                disabled={!rows.length} onClick={() => changeMode('tokens')}>{i18n.t('target')}</Button>
            </div>
          </header>
          <div className="tm-inline tm-reference">
            {!scope.providerOnly && <span>{i18n.t('referenceWindow')}</span>}
            {choices.length > 1 ? <Choice label={i18n.t('referenceWindow')} value={scope.id}
              options={choices.map((item) => ({ value: item.id, label: seeScope(item) }))}
              onChange={(id) => setScopeIds((old) => ({ ...old, [pool]: id }))} /> : <span>{seeScope(scope)}</span>}
            {usesBudget && <span className="tm-budget">{scope.budgetMicros === undefined ? i18n.t('noBudget') :
              i18n.t(budgetLabel, { value: i18n.money(scope.budgetMicros, true) })}</span>}
          </div>
          {rows.map((row) => {
            const allocation = estimate?.allocations.find(({ modelId }) => modelId === row.modelId);
            const model = scope.models.find(({ id }) => id === row.modelId);
            const options = scope.models.filter(({ id }) => id === row.modelId || !rows.some((item) => item.modelId === id));
            return <div className="tm-editor-row" key={row.key}>
              <Choice label={i18n.t('model')} value={model?.id} options={options.map((item) => ({ value: item.id, label: item.label }))}
                onChange={(modelId) => patch(row.key, { modelId })} />
              <div className="tm-quantity">
                <Input aria-label={i18n.t(row.mode === 'share' ? 'budget' : 'target')} inputMode="decimal"
                  value={row.value} onChange={(event) => patch(row.key, { value: event.target.value })} />
                <small>{row.mode === 'share' ? '%' : 'M'}</small>
              </div>
              <AnimatedMetric className="tm-token tm-mono" value={allocation?.tokens}
                format={value => i18n.t('estimate', { amount: i18n.tokens(value) })} />
              <Button type="button" size="icon-xs" variant="ghost" aria-label={i18n.t('removeModel', { model: model?.label ?? row.modelId })}
                onClick={() => setDraft((old) => old.filter((item) => item.key !== row.key))}><X /></Button>
              {allocation?.issue && <span className="tm-warn">{i18n.t(model?.unavailable === 'price' ? 'noPrice' :
                model?.unavailable === 'usage' ? 'noUsageMix' : 'planUnavailable')}</span>}
            </div>;
          })}
          <footer className="tm-inline">
            {mode === 'share' && rows.length > 0 && <span className="tm-badge" data-tone={share === 10_000 ? 'ok' : 'muted'}>
              {i18n.t('budgetTotal', { value: i18n.percent(share / 10_000) })}
            </span>}
            {rows.length > 0 && estimate?.error && <span className="tm-warn" role="status">{i18n.t('planUnavailable')}</span>}
            <div className="grow" />
            <Button type="button" size="xs" variant="outline" disabled={rows.length >= scope.models.length}
              onClick={() => setDraft((old) => [...old, newEntry(scope, rows)])}><Plus />{i18n.t('addModel')}</Button>
          </footer>
        </section>;
      })}</div>
      <PlanResult results={results} fullWindows={fullWindows} />
    </div>
  </form>;
}

function total(estimates: TokenPlanEstimate[], key: 'totalCostMicros' | 'totalTokens') {
  if (!estimates.length || estimates.some((item) => item[key] === undefined || item.error)) return undefined;
  return estimates.reduce((sum, item) => sum + (item[key] ?? 0), 0);
}

function PlanResult({ results, fullWindows }: {
  results: { estimate: TokenPlanEstimate; name?: string }[]; fullWindows: boolean;
}) {
  const estimates = results.map(result => result.estimate);
  const i18n = useI18n();
  const price = (value?: number) => value === undefined ? i18n.t('dash') : formatMoneyValue(value, 'USD', i18n.locale, 0, 4);
  const list = estimates.flatMap((item) => item.allocations);
  const days = list.flatMap(({ promptCache }) => promptCache ? [promptCache.days] : []);
  const period = days.length ? [...new Set([Math.min(...days), Math.max(...days)])].map(i18n.n).join('–') : undefined;
  return <section className="tm-panel tm-plan-result">
    <header className="tm-inline flex-wrap">
      <h3>{i18n.t('planResult')}</h3>
      {period && <span className="tm-badge">{i18n.t('cacheObservation', { days: period })}</span>}
    </header>
    <div className="tm-result-hero">
      <span className="tm-muted">{i18n.t(fullWindows ? 'estimatedFullTokens' : 'planTotalTokens')}</span>
      <AnimatedMetric className="tm-hero-number tm-token tm-mono" value={total(estimates, 'totalTokens')} format={i18n.tokens} />
      <div className="tm-inline tm-mono flex-wrap">
        <span className="tm-cost">{i18n.t('estimatePrice')} <AnimatedMetric value={total(estimates, 'totalCostMicros')}
          format={(value) => i18n.t('estimate', { amount: i18n.money(value) })} /></span>
        {results.length > 1 && results.every(({ name, estimate }) => name && estimate.totalTokens !== undefined && !estimate.error) &&
          <small>{results.map(({ name, estimate }) => name + ' ' + i18n.tokens(estimate.totalTokens!)).join(' · ')}</small>}
      </div>
    </div>
    {list.length > 0 && <section className="tm-detail-section">
      <h3>{i18n.t('modelCost')}</h3>
      <div className="tm-table-frame"><table>
        <colgroup><col /><col className="w-[66px]" /><col className="w-[62px]" /><col className="w-[75px]" /></colgroup>
        <thead><tr><th>{i18n.t('model')}</th><th>{i18n.t('apiPrice')}</th><th>{i18n.t('cacheHit')}</th><th>{i18n.t('effectivePrice')}</th></tr></thead>
        <tbody>{list.map((row: TokenPlanAllocation, index) => <tr key={row.modelId + ':' + index}>
          <td className="truncate" title={row.label}>{row.label}</td>
          <td title={row.apiPrice && i18n.t('officialRateDetails', {
            input: price(row.apiPrice.inputPerMTok), output: price(row.apiPrice.outputPerMTok),
            read: price(row.apiPrice.cacheReadPerMTok), write: price(row.apiPrice.cacheWritePerMTok),
          })}>{price(row.apiPrice?.inputPerMTok)}/{price(row.apiPrice?.outputPerMTok)}</td>
          <td className="tm-ok" title={row.promptCache && i18n.t('observationDays', { count: row.promptCache.days })}>
            {row.promptCache ? i18n.percent(row.promptCache.medianHitRate) : i18n.t('dash')}
          </td>
          <td className="tm-cost">{row.usdPerMillion === undefined ? i18n.t('dash') : i18n.usd(row.usdPerMillion, 4)}</td>
        </tr>)}</tbody>
      </table></div>
    </section>}
    <p className="tm-plan-note">{i18n.t('planEstimateNote')}</p>
  </section>;
}
