import { ChevronRight, Pencil, Plus, X } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useEffect, useId, useMemo, useState, type FormEvent } from 'react';

import type { QuotaPlannerModel, TokenPlanAllocation, TokenPlanEstimate, TokenPlanPreview, TokenPlanResult } from '../api.js';
import { DetailDialog } from '../components/DetailDialog.js';
import { ProviderBrandMark } from '../components/ProviderBrandMark.js';
import { Button } from '../components/ui.js';
import { Input } from '../components/ui/input.js';
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '../components/ui/select.js';
import { formatTokens } from '../format.js';
import { QuotaMoney } from './QuotaMoney.js';
import {
  parseBudgetShare, parseTokenCount, percentOfBudget, planInput, planPoolEntries, TOKEN_MILLION,
  type TokenEstimatorScope, type TokenPlan, type TokenPlanEntry, type TokenQuotaPool
} from './tokenEstimate.js';
import type { ProviderTokenPlans, TokenPlanChange } from './tokenPlanStore.js';
import './tokenEstimator.css';

interface DraftEntry extends TokenPlanEntry {
  key: string;
}

const percentLabel = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2, useGrouping: false });
const priceLabel = new Intl.NumberFormat('en-US', { maximumFractionDigits: 4 });
const defaultPlanValue = 'default';
const missingBudgetIssue = '暂无可分配的 API 预算';

function PlanSelect({ label, value, options, onChange }: {
  label: string;
  value: string;
  options: readonly { value: string; label: string }[];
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
          </SelectItem>
        ))}
      </SelectContent>
    </Select>
  );
}

function startScope(scopes: readonly TokenEstimatorScope[]): TokenEstimatorScope {
  return scopes.reduce((best, next) =>
    (next.models.length ? next.budgetMicros ?? -1 : -2) > (best.models.length ? best.budgetMicros ?? -1 : -2)
      ? next : best);
}

function blankEntry(scope: TokenEstimatorScope, entries: readonly DraftEntry[]): DraftEntry {
  const models = scope.models.filter((model) => !entries.some((entry) => entry.modelId === model.id));
  const model = models.find((item) => (item.usdPerMillion ?? 0) > 0) ?? models[0];
  const usedShares = entries.reduce((total, entry) =>
    total + (entry.mode === 'share' ? parseBudgetShare(entry.value) ?? 0 : 0), 0);
  const fixed = scope.budgetMicros === undefined;
  return {
    key: crypto.randomUUID(), modelId: model?.id ?? '', pool: scope.pool,
    mode: fixed ? 'tokens' : 'share', value: fixed ? '' : String(Math.max(0, (10_000 - usedShares) / 100)),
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

function usePlanPreview(requests: TokenPlanPreview[]) {
  const requestKey = JSON.stringify(requests);
  const [completed, setCompleted] = useState<{ requestKey: string; results?: TokenPlanEstimate[] }>();
  useEffect(() => {
    let obsolete = false;
    const timer = window.setTimeout(() => {
      window.tokenMeter.windows.previewTokenPlans(JSON.parse(requestKey)).then((results) => {
        if (!obsolete) setCompleted({ requestKey, results });
      }).catch(() => {
        if (!obsolete) setCompleted({ requestKey });
      });
    }, 100);
    return () => {
      obsolete = true;
      window.clearTimeout(timer);
    };
  }, [requestKey]);
  return completed?.requestKey === requestKey ? completed : undefined;
}

export function AddTokenPlan({ providers, saved, onChange }: {
  providers: readonly { id: string; name: string; scopes: readonly TokenEstimatorScope[] }[];
  saved: ReadonlyMap<string, ProviderTokenPlans>;
  onChange: (provider: string, change: TokenPlanChange) => boolean;
}) {
  const [open, setOpen] = useState(false);
  const [providerId, setProviderId] = useState<string>();
  const provider = providers.find((choice) => choice.id === providerId);

  function changeOpen(value: boolean) {
    setOpen(value);
    if (!value) setProviderId(undefined);
  }

  return (
    <Dialog.Root open={open} onOpenChange={changeOpen}>
      <Dialog.Trigger asChild>
        <Button variant="primary" className="quota-action-btn" disabled={providers.length === 0}>
          <Plus size={14} aria-hidden="true" />添加 Token 方案
        </Button>
      </Dialog.Trigger>
      <DetailDialog title={provider ? provider.name + ' · 添加 Token 方案' : '选择供应商'} wide={Boolean(provider)}
        preventOutsideClose={Boolean(provider)} className={provider ? 'token-estimator-dialog' : undefined}
        back={provider ? { label: '返回供应商列表', onClick: () => setProviderId(undefined) } : undefined}>
        {provider ? (
          <PlanEditor scopes={provider.scopes} suggestedName={'方案 ' + ((saved.get(provider.id)?.plans.length ?? 0) + 1)}
            onChange={(change) => onChange(provider.id, change)} onDone={() => changeOpen(false)} />
        ) : (
          <div className="token-plan-providers">
            {providers.map((choice) => (
              <Button variant="ghost" key={choice.id} className="token-plan-provider" onClick={() => setProviderId(choice.id)}>
                <ProviderBrandMark providerId={choice.id} />
                <span>{choice.name}</span><ChevronRight size={15} aria-hidden="true" />
              </Button>
            ))}
          </div>
        )}
      </DetailDialog>
    </Dialog.Root>
  );
}

export function QuotaPlanPicker({ saved, onChange, onEdit, canEdit }: {
  saved: ProviderTokenPlans;
  onChange: (change: TokenPlanChange) => boolean;
  onEdit: (plan: TokenPlan) => void;
  canEdit: boolean;
}) {
  const [status, setStatus] = useState('');
  const active = saved.plans.find((plan) => plan.id === saved.activeId);
  return (
    <div className="quota-estimate-controls">
      <span>Token 方案</span>
      <PlanSelect label="Token 方案" value={active?.id ?? defaultPlanValue}
        options={[{ value: defaultPlanValue, label: '未应用方案' }, ...saved.plans.map((plan) => ({ value: plan.id, label: plan.name }))]}
        onChange={(value) => setStatus(onChange({ type: 'select', id: value === defaultPlanValue ? null : value })
          ? '' : '无法切换方案，请检查本地存储权限。')} />
      {active && canEdit ? (
        <Button variant="ghost" className="token-plan-edit" aria-label="编辑当前 Token 方案" title="编辑方案" onClick={() => onEdit(active)}>
          <Pencil size={14} aria-hidden="true" />
        </Button>
      ) : null}
      {status ? <span className="token-estimator-error" role="status">{status}</span> : null}
    </div>
  );
}

export function PlanEditor({ scopes, plan, suggestedName, onChange, onDone }: {
  scopes: readonly TokenEstimatorScope[];
  plan?: TokenPlan;
  suggestedName?: string;
  onChange: (change: TokenPlanChange) => boolean;
  onDone: () => void;
}) {
  const byPool = new Map<TokenQuotaPool, TokenEstimatorScope[]>();
  for (const scope of scopes) {
    const pool = scope.pool ?? '';
    const references = byPool.get(pool);
    if (references) references.push(scope);
    else byPool.set(pool, [scope]);
  }
  const [scopeIds, setScopeIds] = useState(plan?.referenceScopes ?? {});
  const [name, setName] = useState(plan?.name ?? suggestedName ?? '');
  const [entries, setEntries] = useState<DraftEntry[]>(() => {
    if (plan) return plan.entries.map(draftEntry);
    if (byPool.size > 1) return [];
    const scope = startScope(scopes);
    return scope.models.length ? [blankEntry(scope, [])] : [];
  });
  const [status, setStatus] = useState('');
  const [confirmRemove, setConfirmRemove] = useState(false);
  const nameId = useId();
  const normalized = useMemo(() => entries.map(normalizeEntry), [entries]);
  const sections = [...byPool].map(([pool, references]) => ({
    pool,
    references,
    scope: references.find((item) => item.id === scopeIds[pool]) ?? startScope(references),
    rows: entries.filter((entry) => (entry.pool ?? '') === pool),
  }));
  const requests = sections.map(({ pool, scope }): TokenPlanPreview => ({
    scope: { budgetMicros: scope.budgetMicros, models: scope.models },
    entries: planPoolEntries(normalized, pool).map(planInput),
  }));
  const preview = usePlanPreview(requests);
  const errors = sections.map(({ rows, scope }, index) => {
    if (!rows.length) return undefined;
    if (scope.models.length && rows.some((row) => !scope.models.some((model) => model.id === row.modelId))) {
      return '请选择此额度可用的模型。';
    }
    return preview?.results?.[index]?.error;
  });
  const canSave = Boolean(preview?.results && !errors.some(Boolean) && normalized.length && name.trim());

  function patchRow(key: string, patch: Partial<TokenPlanEntry>) {
    setEntries((previous) => previous.map((entry) => entry.key === key ? { ...entry, ...patch } : entry));
  }

  function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!canSave) return;
    const referenceScopes = Object.fromEntries(sections.map(({ pool, scope }) => [pool, scope.id]));
    const saved = { id: plan?.id ?? crypto.randomUUID(), name: name.trim(), entries: normalized, referenceScopes };
    if (onChange({ type: 'save', plan: saved })) onDone();
    else setStatus('无法保存方案，请检查本地存储权限。');
  }

  function remove(id: string) {
    if (onChange({ type: 'delete', id })) onDone();
    else setStatus('无法删除方案，请检查本地存储权限。');
  }

  return (
    <form className="token-estimator" onSubmit={save}>
      <div className="token-estimator-overview">
        <div className="token-estimator-plan">
          <label htmlFor={nameId}>
            <span>方案名称</span>
            <Input id={nameId} placeholder="例如日常开发" value={name} required maxLength={60}
              onChange={(event) => setName(event.target.value)} />
          </label>
        </div>
      </div>
      <div className="token-estimator-body">
        {sections.map(({ pool, references, scope, rows }, index) => (
          <PlanPoolEditor key={pool} scope={scope} references={references} rows={rows}
            estimate={preview?.results?.[index]} error={errors[index]}
            onScopeChange={(id) => setScopeIds((previous) => ({ ...previous, [pool]: id }))}
            patchRow={patchRow} onAdd={(entry) => setEntries((previous) => [...previous, entry])}
            onRemove={(key) => setEntries((previous) => previous.filter((row) => row.key !== key))} />
        ))}
        {preview && !preview.results ? <p className="token-estimator-error" role="status">暂时无法读取试算结果。</p> : null}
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
              <Button type="submit" variant="primary" disabled={!canSave}>保存并应用</Button>
            </div>
          </>
        )}
      </footer>
    </form>
  );
}

function PlanPoolEditor({ scope, references, rows, estimate, error, onScopeChange, patchRow, onAdd, onRemove }: {
  scope: TokenEstimatorScope;
  references: readonly TokenEstimatorScope[];
  rows: readonly DraftEntry[];
  estimate?: TokenPlanEstimate;
  error?: string;
  onScopeChange: (id: string) => void;
  patchRow: (key: string, patch: Partial<TokenPlanEntry>) => void;
  onAdd: (entry: DraftEntry) => void;
  onRemove: (key: string) => void;
}) {
  const errorId = useId();
  const hasFixed = rows.some((entry) => entry.mode === 'tokens');
  const lastShare = rows.map((entry) => entry.mode).lastIndexOf('share');
  const autoShareIndex = hasFixed ? lastShare : -1;
  const shareTotal = rows.reduce((sum, entry) => sum + (entry.mode === 'share' ? parseBudgetShare(entry.value) ?? 0 : 0), 0);
  const canAdd = scope.models.some((model) => !rows.some((row) => row.modelId === model.id));
  const budgetNotice = planBudgetNotice(estimate);

  return (
    <section className="token-estimator-pool" aria-label={scope.poolLabel ?? '模型分配'}>
      {scope.poolLabel || !scope.providerOnly ? (
        <div className="token-estimator-pool-heading">
          {scope.poolLabel ? <h3>{scope.poolLabel}</h3> : null}
          {!scope.providerOnly ? (
            <div className="token-estimator-field">
              <span>试算额度</span>
              <PlanSelect label="试算额度" value={scope.id} options={references.map(({ id, label }) => ({ value: id, label }))}
                onChange={onScopeChange} />
            </div>
          ) : null}
        </div>
      ) : null}
      <PlanTotals estimate={estimate} referenceBudget={scope.budgetMicros} />
      {budgetNotice ? <p className="token-estimator-note">{budgetNotice}</p> : null}
      {!scope.poolLabel || (lastShare >= 0 && !hasFixed) ? <div className="token-estimator-distribution">
        {!scope.poolLabel ? <h3>模型分配</h3> : null}
        {lastShare >= 0 && !hasFixed ? (
          <span data-valid={shareTotal === 10_000}>比例合计 {percentLabel.format(shareTotal / 100)}%</span>
        ) : null}
      </div> : null}
      {rows.length === 0 ? (
        <p className="token-estimator-empty">{scope.models.length ? '这个额度池还没有配置模型。' : '等待这个额度池的模型列表。'}</p>
      ) : null}
      <div className="token-estimator-rows">
        {rows.map((entry, index) => {
          const model = scope.models.find((item) => item.id === entry.modelId);
          const allocation = estimate?.allocations[index];
          const auto = index === autoShareIndex;
          const fixed = entry.mode === 'tokens';
          const otherModels = scope.models.filter((item) => item.id === entry.modelId || !rows.some((row) => row.modelId === item.id));
          const models = otherModels.map((item) => ({ value: item.id, label: item.label }));
          if (!model && entry.modelId) models.unshift({ value: entry.modelId, label: entry.modelId });
          const fullPercent = allocation?.costMicros === undefined ? undefined : percentOfBudget(allocation.costMicros, scope.budgetMicros);
          const shareLeft = Math.max(0, 10_000 - rows.reduce((sum, row, rowIndex) =>
            sum + (row.key !== entry.key && rowIndex !== autoShareIndex && row.mode === 'share'
              ? parseBudgetShare(row.value) ?? 0 : 0), 0));
          const field = fixed ? 'Token 数量（百万）' : auto ? '自动分配占比' : hasFixed ? '余量比例 %' : '比例 %';
          const invalidValue = !auto && entry.value !== '' &&
            (fixed ? parseTokenCount(entry.value, true) : parseBudgetShare(entry.value)) === undefined;
          return (
            <section className="token-estimator-row" key={entry.key} aria-label={'模型 ' + (index + 1)}>
              <div className="token-estimator-controls">
                <div className="token-estimator-field">
                  <span>模型</span>
                  <PlanSelect label="模型" value={entry.modelId} options={models} onChange={(modelId) => patchRow(entry.key, { modelId })} />
                </div>
                {allocation ? (
                  <div className="token-estimator-allocation">
                    <ModelEstimateMetrics allocation={allocation} />
                    {fullPercent !== undefined && !auto ? <span>占预算 {percentLabel.format(fullPercent)}%</span> : null}
                  </div>
                ) : null}
                <Button variant="ghost" className="token-estimator-remove" aria-label={'移除模型 ' + (index + 1)}
                  onClick={() => onRemove(entry.key)}>
                  <X size={15} aria-hidden="true" />
                </Button>
              </div>
              <div className="token-estimator-amount-controls">
                {!scope.providerOnly ? <div className="token-estimator-field">
                  <span>分配方式</span>
                  <PlanSelect label="分配方式" value={entry.mode}
                    options={[{ value: 'share', label: '预算比例' }, { value: 'tokens', label: '固定 Token' }]}
                    onChange={(value) => patchRow(entry.key, {
                      mode: value === 'tokens' ? 'tokens' : 'share',
                      value: value === 'tokens' ? '' : String(shareLeft / 100),
                    })} />
                </div> : null}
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
                          const display = tokens === undefined ? entry.value : String(tokens / TOKEN_MILLION);
                          if (display !== entry.value) patchRow(entry.key, { value: display });
                        } else if (hasFixed && (parseBudgetShare(entry.value) ?? 0) > shareLeft) {
                          patchRow(entry.key, { value: String(shareLeft / 100) });
                        }
                      }} />
                    <span aria-hidden="true">{fixed ? 'M Token' : '%'}</span>
                  </span>
                </label>
              </div>
              {model || allocation ? <ModelRateDetails model={model} allocation={allocation} /> : null}
              {allocation?.issue && allocation.issue !== missingBudgetIssue ? <p className="token-estimator-note">{allocation.issue}</p> : null}
            </section>
          );
        })}
      </div>
      <div className="token-estimator-distribution">
        <Button disabled={!canAdd} onClick={() => onAdd(blankEntry(scope, rows))}>
          <Plus size={14} aria-hidden="true" />添加模型
        </Button>
      </div>
      {autoShareIndex >= 0 ? <p className="token-estimator-note">预算先满足固定用量，最后一个比例模型自动用完余量。</p> : null}
      {error ? <p className="token-estimator-error" role="status" id={errorId}>{error}</p> : null}
    </section>
  );
}

function planBudgetNotice(estimate?: TokenPlanEstimate): string | undefined {
  if (!estimate?.allocations.some((allocation) => allocation.mode === 'share')) return undefined;
  if (estimate.budgetMicros === undefined) {
    return '参考额度还没有金额预估，暂时无法按比例分配。有可用单价时，可填写固定 Token 数量估算费用。';
  }
  if (estimate.differenceMicros === undefined) return '固定 Token 项还没有费用估算，暂时无法分配剩余额度。';
}

function PlanTotals({ estimate, referenceBudget }: { estimate?: TokenPlanEstimate; referenceBudget?: number }) {
  const { totalTokens, totalCostMicros, differenceMicros } = estimate ?? {};
  const shortage = differenceMicros !== undefined && differenceMicros < 0;
  if (totalTokens === undefined && totalCostMicros === undefined && referenceBudget === undefined && !differenceMicros) return null;
  return (
    <dl className="token-estimator-budget">
      {totalTokens !== undefined ? <div><dt>预计 Token</dt><dd>{formatTokens(totalTokens)}</dd></div> : null}
      {totalCostMicros !== undefined ? <div><dt>预计费用（API 等值）</dt><dd><QuotaMoney micros={totalCostMicros} approximate /></dd></div> : null}
      {referenceBudget !== undefined ? <div><dt>参考额度折算金额</dt><dd><QuotaMoney micros={referenceBudget} approximate /></dd></div> : null}
      {differenceMicros ? (
        <div data-shortage={shortage}>
          <dt>{shortage ? '超出参考额度' : '参考额度余额'}</dt>
          <dd><QuotaMoney micros={Math.abs(differenceMicros)} approximate /></dd>
        </div>
      ) : null}
    </dl>
  );
}

function ModelEstimateMetrics({ allocation }: { allocation: TokenPlanAllocation }) {
  const { tokens, costMicros, mode } = allocation;
  return (
    <>
      {tokens !== undefined ? <strong>{mode === 'tokens' ? '目标 ' : ''}{formatTokens(tokens)} Token</strong> : null}
      {costMicros !== undefined ? <span>预计费用 <QuotaMoney micros={costMicros} /></span> : null}
    </>
  );
}

function ModelRateDetails({ allocation, model }: { allocation?: TokenPlanAllocation; model?: QuotaPlannerModel }) {
  const apiPrice = allocation?.apiPrice ?? model?.apiPrice;
  const historicalPrice = allocation?.usdPerMillion ?? model?.usdPerMillion;
  const history = allocation?.promptCache ?? model?.promptCache;
  const predicted = allocation?.cacheReadTokens;
  const rates = [
    ['输入', apiPrice?.inputPerMTok], ['输出', apiPrice?.outputPerMTok],
    ['缓存读取', apiPrice?.cacheReadPerMTok], ['缓存写入', apiPrice?.cacheWritePerMTok],
  ] as const;

  return (
    <div className="token-model-details">
      {rates.some(([, rate]) => rate !== undefined) ? (
        <section aria-label="API 单价">
          <h4>API 单价 <small>每 100 万 Token</small></h4>
          <dl>
            {rates.map(([label, rate]) => rate === undefined ? null : (
              <div key={label}><dt>{label}</dt><dd>US${priceLabel.format(rate)}</dd></div>
            ))}
          </dl>
        </section>
      ) : null}
      <section aria-label="历史用量">
        <h4>历史用量</h4>
        <dl>
          {historicalPrice !== undefined ? (
            <div>
              <dt>估算单价</dt>
              <dd>US${priceLabel.format(historicalPrice)} <small>/ 100 万 Token</small></dd>
            </div>
          ) : null}
          <div>
            <dt title="按活跃日计算缓存读取量占全部输入量的比例，再取中位数。">缓存命中率</dt>
            <dd>{history ? <>{percentLabel.format(history.medianHitRate * 100)}% <small>· {history.days} 天中位数</small></> : '暂无记录'}</dd>
          </div>
          {predicted !== undefined ? <div><dt>预计缓存读取</dt><dd>{formatTokens(predicted)} Token</dd></div> : null}
        </dl>
        {historicalPrice !== undefined ? <p>{model?.mixSource === 'pool'
          ? '估算单价按同额度池的历史用量折算。' : '估算单价按历史的输入、输出和缓存比例折算。'}</p> : null}
      </section>
    </div>
  );
}

export function PlanSummary({ estimate, providerOnly }: {
  estimate: TokenPlanResult;
  providerOnly?: boolean;
}) {
  const budgetNotice = planBudgetNotice(estimate);
  return (
    <section className="quota-plan-summary" aria-label="模型方案">
      <h3 className="quota-estimate-heading">{providerOnly ? '模型用量' : estimate.name}</h3>
      {estimate.error ? <p className="token-estimator-note">{estimate.error}</p> : (
        <>
          <PlanTotals estimate={estimate} />
          {budgetNotice ? <p className="token-estimator-note">{budgetNotice}</p> : null}
          <ul>
            {estimate.allocations.map((item) => (
              <li key={item.modelId}>
                <div className="quota-plan-model">
                  <h4>{item.label}</h4>
                  <div className="token-estimator-allocation"><ModelEstimateMetrics allocation={item} /></div>
                </div>
                <ModelRateDetails allocation={item} />
                {item.issue && item.issue !== missingBudgetIssue ? <p className="token-estimator-note">{item.issue}</p> : null}
              </li>
            ))}
          </ul>
        </>
      )}
    </section>
  );
}
