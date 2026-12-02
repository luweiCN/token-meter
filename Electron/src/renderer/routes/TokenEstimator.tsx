import { Pencil, Plus, X } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useId, useRef, useState, type FormEvent } from 'react';

import type { QuotaPlannerModel } from '../api.js';
import { DetailDialog } from '../components/DetailDialog.js';
import { Button } from '../components/ui.js';
import { Input } from '../components/ui/input.js';
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '../components/ui/select.js';
import { formatTokens } from '../format.js';
import { QuotaMoney } from './QuotaMoney.js';
import {
  estimateTokenPlan, modelEstimateIssue, parseBudgetShare, parseTokenCount, percentOfBudget, planPoolEntries, TOKEN_MILLION,
  type TokenEstimatorScope, type TokenPlan, type TokenPlanEntry, type TokenQuotaPool
} from './tokenEstimate.js';
import type { ProviderTokenPlans, TokenPlanChange } from './tokenPlanStore.js';
import './tokenEstimator.css';

interface DraftEntry extends TokenPlanEntry {
  key: string;
}

const percentLabel = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2, useGrouping: false });
const defaultPlanValue = 'default';

function PlanSelect({ label, value, options, onChange }: {
  label: string;
  value: string;
  options: readonly { value: string; label: string; configured?: boolean }[];
  onChange: (value: string) => void;
}) {
  return (
    <Select value={value} onValueChange={onChange}>
      <SelectTrigger aria-label={label} className="token-plan-select" size="sm">
        <SelectValue placeholder="请选择" />
      </SelectTrigger>
      <SelectContent className="token-plan-select-menu" position="popper" align="start">
        {options.map((item) => (
          <SelectItem key={item.value} value={item.value}>
            {item.label}
            {item.configured ? <span className="token-pool-dot" aria-hidden="true" title="已配置模型" /> : null}
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

function startScope(scopes: readonly TokenEstimatorScope[], plan?: TokenPlan): TokenEstimatorScope {
  const withinPlan = scopes.filter((scope) => plan && planPoolEntries(plan.entries, scope.pool).length > 0);
  const choices = withinPlan.length ? withinPlan : scopes;
  return choices.reduce((best, next) =>
    (next.models.length ? next.budgetMicros ?? -1 : -2) > (best.models.length ? best.budgetMicros ?? -1 : -2)
      ? next : best);
}

function blankEntry(scope: TokenEstimatorScope, entries: readonly DraftEntry[]): DraftEntry {
  const models = scope.models.filter((model) => !entries.some((entry) => entry.modelId === model.id));
  const model = models.find((item) => (item.usdPerMillion ?? 0) > 0) ?? models[0];
  const usedShares = entries.reduce((total, entry) =>
    total + (entry.mode === 'share' ? parseBudgetShare(entry.value) ?? 0 : 0), 0);
  return {
    key: crypto.randomUUID(), modelId: model?.id ?? '', pool: scope.pool,
    mode: 'share', value: String(Math.max(0, (10_000 - usedShares) / 100)),
  };
}

function draftEntry(entry: TokenPlanEntry): DraftEntry {
  const tokens = entry.mode === 'tokens' ? parseTokenCount(entry.value) : undefined;
  return { ...entry, key: crypto.randomUUID(), value: tokens === undefined ? entry.value : String(tokens / TOKEN_MILLION) };
}

function normalizeEntry({ modelId, mode, value, pool }: DraftEntry): TokenPlanEntry {
  const tokens = mode === 'tokens' ? parseTokenCount(value, true) : undefined;
  return { modelId, mode, pool, value: mode === 'tokens' ? String(tokens ?? '') : value.trim() };
}

export function TokenEstimator({ providerName, scopes, saved, onChange }: {
  providerName: string;
  scopes: readonly TokenEstimatorScope[];
  saved: ProviderTokenPlans;
  onChange: (change: TokenPlanChange) => boolean;
}) {
  const [open, setOpen] = useState(false);
  const [editing, setEditing] = useState<TokenPlan>();
  const [status, setStatus] = useState('');
  const add = useRef<HTMLButtonElement>(null);
  const edit = useRef<HTMLButtonElement>(null);
  const active = saved.plans.find((plan) => plan.id === saved.activeId);
  if (!scopes.length) return null;

  return (
    <Dialog.Root open={open} onOpenChange={setOpen}>
      <div className="quota-token-actions">
        {saved.plans.length > 0 ? (
          <PlanSelect label={providerName + ' Token 方案'} value={active?.id ?? defaultPlanValue}
            options={[{ value: defaultPlanValue, label: '未应用方案' }, ...saved.plans.map((plan) => ({ value: plan.id, label: plan.name }))]}
            onChange={(value) => setStatus(onChange({ type: 'select', id: value === defaultPlanValue ? null : value })
              ? '' : '无法切换方案，请检查本地存储权限。')} />
        ) : null}
        {active ? (
          <Button ref={edit} variant="ghost" className="token-plan-edit" aria-label="编辑当前 Token 方案" title="编辑方案"
            aria-haspopup="dialog" onClick={() => { setEditing(active); setOpen(true); }}>
            <Pencil size={14} aria-hidden="true" />
          </Button>
        ) : null}
        <Dialog.Trigger asChild>
          <Button ref={add} onClick={() => setEditing(undefined)}>
            <Plus size={14} aria-hidden="true" />添加 Token 方案
          </Button>
        </Dialog.Trigger>
        {status ? <span className="token-estimator-error" role="status">{status}</span> : null}
      </div>
      <DetailDialog title={providerName + (editing ? ' · 编辑 Token 方案' : ' · 添加 Token 方案')} wide preventOutsideClose
        className="token-estimator-dialog"
        onCloseAutoFocus={(event) => {
          event.preventDefault();
          (editing ? edit.current ?? add.current : add.current)?.focus();
        }}>
        <PlanEditor scopes={scopes} plan={editing} suggestedName={'方案 ' + (saved.plans.length + 1)}
          onChange={onChange} onDone={() => setOpen(false)} />
      </DetailDialog>
    </Dialog.Root>
  );
}

function PlanEditor({ scopes, plan, suggestedName, onChange, onDone }: {
  scopes: readonly TokenEstimatorScope[];
  plan?: TokenPlan;
  suggestedName: string;
  onChange: (change: TokenPlanChange) => boolean;
  onDone: () => void;
}) {
  const [scopeId, setScopeId] = useState(() => startScope(scopes, plan).id);
  const [name, setName] = useState(plan?.name ?? suggestedName);
  const [entries, setEntries] = useState<DraftEntry[]>(() => {
    if (plan) return plan.entries.map(draftEntry);
    const scope = startScope(scopes);
    return scope.models.length ? [blankEntry(scope, [])] : [];
  });
  const [status, setStatus] = useState('');
  const [confirmRemove, setConfirmRemove] = useState(false);
  const nameId = useId();
  const errorId = useId();
  const scope = scopes.find((item) => item.id === scopeId) ?? startScope(scopes, plan);
  const rows = entries.filter((entry) => (entry.pool ?? '') === (scope.pool ?? ''));
  const normalized = entries.map(normalizeEntry);
  const current = planPoolEntries(normalized, scope.pool);
  const estimate = estimateTokenPlan(current, scope);
  const canAdd = scope.models.some((model) => !rows.some((row) => row.modelId === model.id));
  const problems = new Map<TokenQuotaPool, string>();
  for (const pool of new Set(normalized.map((entry) => entry.pool ?? ''))) {
    const preview = pool === (scope.pool ?? '') ? scope : scopes.find((item) => (item.pool ?? '') === pool);
    const error = preview === scope ? estimate.error : estimateTokenPlan(
      planPoolEntries(normalized, pool), preview ?? { id: pool, label: '', models: [] }
    ).error;
    if (error) problems.set(pool, error);
  }
  const error = problems.get(scope.pool ?? '') ?? (problems.size ? '请检查其他额度池的模型分配。' : undefined);
  const difference = estimate.differenceMicros;
  const shortage = difference !== undefined && difference < 0;

  function patchRow(key: string, patch: Partial<TokenPlanEntry>) {
    setEntries((previous) => previous.map((entry) => entry.key === key ? { ...entry, ...patch } : entry));
  }

  function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (error || !normalized.length || !name.trim()) return;
    const saved = { id: plan?.id ?? crypto.randomUUID(), name: name.trim(), entries: normalized };
    if (onChange({ type: 'save', plan: saved })) onDone();
    else setStatus('无法保存方案，请检查本地存储权限。');
  }

  function remove(id: string) {
    if (onChange({ type: 'delete', id })) onDone();
    else setStatus('无法删除方案，请检查本地存储权限。');
  }

  const multiPool = new Set(scopes.map((item) => item.pool ?? '')).size > 1;
  const scopeOptions = scopes.map((item) => ({
    value: item.id,
    label: item.label,
    configured: multiPool && planPoolEntries(normalized, item.pool).length > 0,
  }));

  return (
    <form className="token-estimator" onSubmit={save}>
      <div className="token-estimator-body">
        <div className="token-estimator-plan">
          <label htmlFor={nameId}>
            <span>方案名称</span>
            <Input id={nameId} placeholder="例如日常开发" value={name} required maxLength={60}
              onChange={(event) => setName(event.target.value)} />
          </label>
          <div className="token-estimator-field">
            <span>试算额度</span>
            <PlanSelect label="试算额度" value={scope.id} options={scopeOptions} onChange={setScopeId} />
          </div>
        </div>
        <div className="token-estimator-budget">
          <div>
            <span>{scope.label} · API 等值预算</span>
            <strong>{scope.budgetMicros === undefined ? '等待额度样本' : <QuotaMoney micros={scope.budgetMicros} approximate />}</strong>
          </div>
          {difference !== undefined && difference !== 0 ? (
            <div data-shortage={shortage}>
              <span>{shortage ? '预算缺口' : '未分配预算'}</span>
              <strong><QuotaMoney micros={Math.abs(difference)} approximate /></strong>
            </div>
          ) : null}
        </div>
        {rows.length === 0 ? (
          <p className="token-estimator-empty">{scope.models.length ? '这个额度池还没有配置模型。' : '等待这个额度池的模型列表。'}</p>
        ) : null}
        <div className="token-estimator-rows">
          {rows.map((entry, index) => {
            const model = scope.models.find((item) => item.id === entry.modelId);
            const allocation = estimate.allocations[index];
            const auto = index === estimate.autoShareIndex;
            const fixed = entry.mode === 'tokens';
            const otherModels = scope.models.filter((item) => item.id === entry.modelId || !rows.some((row) => row.modelId === item.id));
            const models = otherModels.map((item) => ({ value: item.id, label: item.label }));
            if (!model && entry.modelId) models.unshift({ value: entry.modelId, label: entry.modelId });
            const fullPercent = allocation?.costMicros === undefined ? undefined : percentOfBudget(allocation.costMicros, scope.budgetMicros);
            const shareLeft = Math.max(0, 10_000 - rows.reduce((sum, row, rowIndex) =>
              sum + (row.key !== entry.key && rowIndex !== estimate.autoShareIndex && row.mode === 'share'
                ? parseBudgetShare(row.value) ?? 0 : 0), 0));
            const field = fixed ? 'Token 数量（百万）' : auto ? '自动分配占比' : estimate.hasFixed ? '余量比例 %' : '比例 %';
            const invalidValue = !auto && entry.value !== '' &&
              (fixed ? parseTokenCount(entry.value, true) : parseBudgetShare(entry.value)) === undefined;
            return (
              <section className="token-estimator-row" key={entry.key} aria-label={'模型 ' + (index + 1)}>
                <div className="token-estimator-controls">
                  <div className="token-estimator-field">
                    <span>模型</span>
                    <PlanSelect label="模型" value={entry.modelId} options={models} onChange={(modelId) => patchRow(entry.key, { modelId })} />
                  </div>
                  <div className="token-estimator-field">
                    <span>分配方式</span>
                    <PlanSelect label="分配方式" value={entry.mode}
                      options={[{ value: 'share', label: '预算比例' }, { value: 'tokens', label: '固定 Token' }]}
                      onChange={(value) => patchRow(entry.key, {
                        mode: value === 'tokens' ? 'tokens' : 'share',
                        value: value === 'tokens' ? '' : String(shareLeft / 100),
                      })} />
                  </div>
                  <label>
                    <span>{field}</span>
                    <span className="token-estimator-quantity" data-unit={fixed ? 'tokens' : 'percent'}>
                      <Input aria-label={field} inputMode="decimal" maxLength={40} readOnly={auto}
                        aria-invalid={invalidValue || undefined} aria-describedby={invalidValue && error ? errorId : undefined}
                        value={auto ? (fullPercent === undefined ? '' : percentLabel.format(fullPercent)) : entry.value}
                        placeholder={auto ? '待估算' : fixed ? '如 70,000' : '50'}
                        onChange={(event) => patchRow(entry.key, { value: event.target.value })}
                        onBlur={auto ? undefined : () => {
                          if (fixed) {
                            const tokens = parseTokenCount(entry.value, true);
                            if (tokens !== undefined) patchRow(entry.key, { value: String(tokens / TOKEN_MILLION) });
                          } else if (estimate.hasFixed && (parseBudgetShare(entry.value) ?? 0) > shareLeft) {
                            patchRow(entry.key, { value: String(shareLeft / 100) });
                          }
                        }} />
                      <span aria-hidden="true">{fixed ? 'M Token' : '%'}</span>
                    </span>
                  </label>
                  <Button variant="ghost" className="token-estimator-remove" aria-label={'移除模型 ' + (index + 1)}
                    onClick={() => setEntries((previous) => previous.filter((row) => row.key !== entry.key))}>
                    <X size={15} aria-hidden="true" />
                  </Button>
                </div>
                {model ? <ModelMix model={model} /> : null}
                {allocation ? (
                  <div className="token-estimator-allocation">
                    {allocation.tokens !== undefined ? <strong>{fixed ? '目标 ' : '可用 '}{formatTokens(allocation.tokens)} Token</strong> : null}
                    {allocation.costMicros !== undefined ? <span>API <QuotaMoney micros={allocation.costMicros} /></span> : null}
                    {fullPercent !== undefined && !auto ? <span>占预算 {percentLabel.format(fullPercent)}%</span> : null}
                    {allocation.issue ? <span className="token-estimator-pending">{allocation.issue}</span> : null}
                  </div>
                ) : null}
              </section>
            );
          })}
        </div>
        <div className="token-estimator-distribution">
          <Button disabled={!canAdd} onClick={() => setEntries((previous) => [...previous, blankEntry(scope, rows)])}>
            <Plus size={14} aria-hidden="true" />添加模型
          </Button>
          {estimate.hasShares && !estimate.hasFixed ? (
            <span data-valid={estimate.shareTotal === 10_000}>比例合计 {percentLabel.format(estimate.shareTotal / 100)}%</span>
          ) : null}
        </div>
        {estimate.hasFixed && estimate.hasShares ? <p className="token-estimator-note">先扣固定用量，再把余量分配给比例模型。最后一个比例模型自动用完剩余预算。</p> : null}
        {error ? <p className="token-estimator-error" role="status" id={errorId}>{error}</p> : null}
        {status ? <p className="token-estimator-error" role="status">{status}</p> : null}
      </div>
      <footer className="token-estimator-actions">
        {plan && confirmRemove ? (
          <>
            <span className="token-estimator-confirm">确认删除「{plan.name}」？</span>
            <Button variant="ghost" onClick={() => setConfirmRemove(false)}>取消</Button>
            <Button variant="danger" onClick={() => remove(plan.id)}>确认删除</Button>
          </>
        ) : (
          <>
            {plan ? <Button variant="ghost" onClick={() => setConfirmRemove(true)}>删除方案</Button> : null}
            <div className="token-estimator-submit">
              <Button variant="ghost" onClick={onDone}>取消</Button>
              <Button type="submit" variant="primary" disabled={Boolean(error) || !normalized.length || !name.trim()}>保存并应用</Button>
            </div>
          </>
        )}
      </footer>
    </form>
  );
}

function ModelCacheHit({ model }: { model: QuotaPlannerModel }) {
  const mix = model.mix;
  if (!mix) return null;
  const totalInput = mix.input + mix.cacheRead + mix.cacheWrite;
  const hitRate = totalInput > 0 ? percentLabel.format(mix.cacheRead / totalInput * 100) + '%' : '暂无输入数据';
  const pool = model.mixSource === 'pool';
  return (
    <span className="token-estimator-cache-hit" title={pool ? '近 21 天同额度池用量' : '近 21 天该模型用量'}>
      缓存命中率 {hitRate}{pool ? '（同池）' : ''}
    </span>
  );
}

function ModelMix({ model }: { model: QuotaPlannerModel }) {
  const mix = model.mix;
  if (!mix) return null;
  const total = mix.input + mix.output + mix.cacheRead + mix.cacheWrite;
  if (!total) return null;
  const percents = [
    ['输入', mix.input], ['输出', mix.output], ['缓存读', mix.cacheRead], ['缓存写', mix.cacheWrite],
  ] as const;
  return (
    <span className="token-estimator-mix">
      近 21 天 · <ModelCacheHit model={model} /> · <span title="各项占全部 Token 的比例">
        {percents.filter(([, count]) => count > 0).map(([label, count]) =>
          label + ' ' + percentLabel.format(count / total * 100) + '%').join(' · ')}
      </span>
      {model.usdPerMillion !== undefined ? <> · 每百万 <QuotaMoney micros={Math.round(model.usdPerMillion * TOKEN_MILLION)} /></> : null}
    </span>
  );
}

export function PlanSummary({ entries, scope, credits }: {
  entries: readonly TokenPlanEntry[];
  scope: TokenEstimatorScope;
  credits?: boolean;
}) {
  const estimate = estimateTokenPlan(entries, scope);
  const difference = estimate.differenceMicros;
  const shortage = difference !== undefined && difference < 0;
  return (
    <div className="quota-plan-summary" role="group" aria-label={credits ? '积分方案' : '整窗方案'}>
      <header>方案预估</header>
      {estimate.error ? <p>{estimate.error}</p> : (
        <>
          {scope.budgetMicros === undefined ? <p>{credits ? '等待积分折合金额' : '等待整窗估算'}</p> : null}
          <ul>
            {estimate.allocations.map((item) => (
              <li key={item.modelId}>
                <span>{item.model?.label ?? item.modelId}</span>
                {item.tokens !== undefined && (item.mode === 'share' || !item.issue) ? (
                  <strong>{item.mode === 'tokens' ? '目标 ' : ''}{formatTokens(item.tokens)} Token</strong>
                ) : null}
                {item.model && !item.issue ? <ModelCacheHit model={item.model} /> : null}
                {item.issue ? <span className="token-estimator-pending">{item.issue}</span> : null}
              </li>
            ))}
          </ul>
          {difference !== undefined && difference !== 0 ? (
            <p data-shortage={shortage}>{shortage ? '超出预算 ' : '余下预算 '}
              <QuotaMoney micros={Math.abs(difference)} approximate />
            </p>
          ) : null}
        </>
      )}
    </div>
  );
}
