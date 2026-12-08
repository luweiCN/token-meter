import { ChevronLeft } from 'lucide-react';
import { useCallback, useMemo, useState, type CSSProperties } from 'react';
import { Button } from '../components/ui/button.js';
import { Switch } from '../components/ui/switch.js';
import { ControlTooltip } from '../components/ui/tooltip.js';
import { UsageStack } from '../charts/UsageStack.js';
import { useI18n } from '../i18n/index.js';
import { providerLabel } from '../providers.js';
import { useAnalyticsData, type AnalyticsScope } from './analyticsScope.js';
import { projectGroups, type ProjectGroup } from './projectGroups.js';
import { SessionList } from './Sessions.js';

export function Projects({ context }: { context: AnalyticsScope }) {
  const i18n = useI18n();
  const { t, tokens, money, n } = i18n;
  const { filter, scope, multi, revision } = context;
  const [merge, setMerge] = useState(true);
  const [selected, setSelected] = useState<ProjectGroup>();
  const [sort, setSort] = useState<'tokensTotal' | 'costUsdMicros' | 'sessionsCount'>('tokensTotal');
  const supported = scope === 'local' || scope === 'all';
  const filtersWithoutSearch = useMemo(() => ({ ...filter, search: undefined }), [filter]);
  const query = useCallback(() => supported ? window.tokenMeter.projects.list(filtersWithoutSearch) : Promise.resolve([]), [filtersWithoutSearch, supported]);
  const { value, failed } = useAnalyticsData(query, revision);
  const search = filter.search?.toLowerCase();
  const groups = projectGroups(value ?? [], merge).filter((row) => !search ||
    (row.pathLabel + ' ' + row.displayName).toLowerCase().includes(search) ||
    value?.some((project) => row.members.includes(project.id) &&
      (project.pathLabel + ' ' + project.displayName).toLowerCase().includes(search)))
    .sort((a, b) => b[sort] - a[sort]);
  if (selected && supported) return <ProjectDetails item={selected} context={context} onBack={() => setSelected(undefined)} />;
  return <section className="tm-panel">
    <div className="tm-section-head"><h2>{t('projects')}</h2>
      {multi && <span className="tm-badge">{t('localOnly')}</span>}
      <div className="tm-spacer" />
      <label className="tm-inline"><Switch checked={merge} onCheckedChange={setMerge} />{t('groupWorktrees')}</label>
    </div>
    {failed && <p role="status" className="tm-state tm-warn">{t('loadFailed')}</p>}
    {!failed && groups.length === 0 && <p className="tm-state">{!value ? t('loading') : t('noProjects')}</p>}
    {!!groups.length && <div className="tm-table-frame tm-analysis-table">
      <table>
        <thead><tr>
          <th>{t('projectLabel')}</th><th>{t('recentTrend')}</th>
          {([{ sort: 'sessionsCount', label: 'sessions' }, { sort: 'tokensTotal', label: 'tokens' }, { sort: 'costUsdMicros', label: 'spend' }] as const)
            .map((item) => <th key={item.sort}><Button size="sm" variant="ghost" aria-pressed={sort === item.sort}
              onClick={() => setSort(item.sort)}>{t(item.label)}</Button></th>)}
        </tr></thead>
        <tbody>{groups.map((item) => <tr key={item.id}>
          <td><button type="button" className="tm-table-title" title={item.displayName} onClick={() => setSelected(item)}>{item.displayName}</button>
            <span className="tm-table-caption truncate" title={item.pathLabel}>{item.pathLabel}</span>
            {!!item.worktrees && <span className="tm-badge">{t('worktreesMerged', { count: item.worktrees })}</span>}
          </td>
          <td><Sparkline values={item.spark} /></td>
          <td>{n(item.sessionsCount)}</td>
          <td title={item.tokenUnreportedEvents ? t('unknownTokens', { count: item.tokenUnreportedEvents }) : undefined}>
            {item.tokensTotal || !item.tokenUnreportedEvents ? tokens(item.tokensTotal) : t('dash')}{item.tokenUnreportedEvents ? ' †' : ''}</td>
          <td title={item.costUnknownEvents ? t('unknownPrice', { count: item.costUnknownEvents }) : undefined}>
            {item.costUsdMicros || !item.costUnknownEvents ? money(item.costUsdMicros) : t('dash')}{item.costUnknownEvents ? ' †' : ''}</td>
        </tr>)}</tbody>
      </table>
    </div>}
  </section>;
}

function Sparkline({ values }: { values: number[] }) {
  const { t, money } = useI18n();
  const max = Math.max(1, ...values);
  return <span className="tm-sparkline" aria-label={t('recentTrend')}>
    {values.map((value, index) => <ControlTooltip key={index} label={money(value)} side="top">
      <i style={{ height: Math.max(6, Math.round(value / max * 100)) + '%', '--bar-stagger': index * 5 + 'ms' } as CSSProperties} />
    </ControlTooltip>)}
  </span>;
}

function ProjectDetails({ item, context, onBack }: { item: ProjectGroup; context: AnalyticsScope; onBack: () => void }) {
  const { t, n, money, tokens } = useI18n();
  const { filter, revision } = context;
  const scope = useMemo(() => ({ ...filter, search: undefined }), [filter]);
  const load = useCallback(() => window.tokenMeter.projects.detail(item.id, scope, item.members), [item, scope]);
  const { value, failed } = useAnalyticsData(load, revision);
  return <div className="tm-analysis-pane">
    <div className="tm-inline">
      <Button variant="ghost" size="sm" onClick={onBack}><ChevronLeft />{t('earlier')}</Button>
      <h2 className="truncate" title={item.pathLabel}>{item.displayName}</h2>
      {!!item.worktrees && <span className="tm-badge">{t('worktreesMerged', { count: item.worktrees })}</span>}
    </div>
    {failed && <p role="status" className="tm-warn">{t('loadFailed')}</p>}
    {value && <>
      <div className="tm-analysis-kpis">
        <section className="tm-panel"><small>{t('tokens')}</small><strong>{value.tokensTotal || !value.tokenUnreportedEvents ? tokens(value.tokensTotal) : t('dash')}</strong>
          {!!value.tokenUnreportedEvents && <small className="tm-warn">{t('unknownTokens', { count: value.tokenUnreportedEvents })}</small>}</section>
        <section className="tm-panel"><small>{t('spend')}</small><strong>{value.costUsdMicros || !value.costUnknownEvents ? money(value.costUsdMicros) : t('dash')}</strong>
          {!!value.costUnknownEvents && <small className="tm-warn">{t('unknownPrice', { count: value.costUnknownEvents })}</small>}</section>
        <section className="tm-panel"><small>{t('sessions')}</small><strong>{n(value.sessionsCount)}</strong></section>
        <section className="tm-panel"><small>{t('activeDays')}</small><strong>{n(value.activeDays)}</strong></section>
      </div>
      <section className="tm-panel"><h2>{t('recentTrend')}</h2>
        <UsageStack label={t('recentTrend')} buckets={value.dailyCost.map(({ date }) => date)}
          rows={value.dailyCost.map(({ date, costUsdMicros }) => ({ bucket: date, series: 'cost', value: costUsdMicros }))}
          series={[{ id: 'cost', label: t('spend'), color: 'var(--accent)' }]} format={money} />
      </section>
      <div className="tm-analysis-ranks">
        <section className="tm-panel"><h2>{t('models')}</h2>{value.models.map(({ model, tokens: total, tokenUnreportedEvents }) =>
          <div className="tm-rank-row" key={model}><span className="truncate" title={model}>{model}</span>
            <strong>{total || !tokenUnreportedEvents ? tokens(total) : t('dash')}{tokenUnreportedEvents ? ' †' : ''}</strong></div>)}</section>
        <section className="tm-panel"><h2>Agent</h2>{value.agents.map(({ providerId, tokens: total, tokenUnreportedEvents }) =>
          <div className="tm-rank-row" key={providerId}><span>{providerLabel(providerId)}</span>
            <strong>{total || !tokenUnreportedEvents ? tokens(total) : t('dash')}{tokenUnreportedEvents ? ' †' : ''}</strong></div>)}</section>
      </div>
    </>}
    <SessionList context={{ ...context, filter: scope }} projectIds={item.members} />
  </div>;
}
