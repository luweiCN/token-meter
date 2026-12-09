import { ChevronRight, Filter, Search } from 'lucide-react';
import { Checkbox } from 'radix-ui';
import { useCallback, useEffect, useState } from 'react';
import type { SessionItem, SessionsFilter } from '../api.js';
import { AnimatedMetric } from '../components/AnimatedMetric.js';
import { ProviderBrandMark } from '../components/ProviderBrandMark.js';
import { Button } from '../components/ui/button.js';
import { Choice } from '../components/ui/choice.js';
import { Input } from '../components/ui/input.js';
import { Pagination } from '../components/ui/pagination.js';
import { Popover, PopoverContent, PopoverTrigger } from '../components/ui/popover.js';
import { Sheet } from '../components/ui/sheet.js';
import { formatCredits } from '../format.js';
import { useI18n } from '../i18n/index.js';
import { providerLabel } from '../providers.js';
import { useAnalyticsData, type AnalyticsScope } from './analyticsScope.js';

const PAGE_SIZE = 15;
type Sort = NonNullable<SessionsFilter['sortBy']>;

export function Sessions({ context }: { context: AnalyticsScope }) {
  return <SessionList context={context} />;
}

export function SessionList({ context, projectIds }: { context: AnalyticsScope; projectIds?: number[] }) {
  const { t, tokens, money, n, time, duration } = useI18n();
  const { filter, multi, scope, revision } = context;
  const [selection, setSelection] = useState<number[]>([]);
  const [page, setPage] = useState(0);
  const [sort, setSort] = useState<Sort>('start');
  const [selected, setSelected] = useState<SessionItem>();
  useEffect(() => { setPage(0); }, [filter, projectIds, scope]);
  const ids = projectIds ?? selection;
  const supported = scope === 'all' || scope === 'local';
  const query = useCallback(() => !supported ? Promise.resolve({ items: [], total: 0 }) : window.tokenMeter.sessions.query({
    ...filter, projectIds: ids, limit: PAGE_SIZE, offset: page * PAGE_SIZE, sortBy: sort,
  }), [filter, supported, ids, page, sort]);
  const listProjects = useCallback(() => !projectIds && supported ? window.tokenMeter.sessions.projects() : Promise.resolve([]), [projectIds, supported]);
  const { value, failed } = useAnalyticsData(query, revision);
  const currentPage = value ? Math.min(page, Math.max(0, Math.ceil(value.total / PAGE_SIZE) - 1)) : page;
  useEffect(() => { if (currentPage !== page) setPage(currentPage); }, [currentPage, page]);
  const { value: options } = useAnalyticsData(listProjects, revision);
  const title = (session: SessionItem) => [session.projectDisplayName || t('unknownProject'), session.title || session.modelName].filter(Boolean).join(' · ');
  return <section className="tm-panel" aria-label={t('sessionHistory')}>
    <div className="tm-section-head"><h2>{t('sessionHistory')}</h2>
      {multi && <span className="tm-badge">{t('localOnly')}</span>}
      <div className="tm-spacer" />
      {!projectIds && supported && <Popover>
        <PopoverTrigger asChild><Button variant="outline" size="sm"><Filter />{t('projectFilter')}{selection.length > 0 ? ' · ' + n(selection.length) : ''}</Button></PopoverTrigger>
        <PopoverContent className="tm-project-filter" align="end">
          <Button variant="ghost" size="sm" onClick={() => { setSelection([]); setPage(0); }}>{t('allProjects')}</Button>
          {options?.map((option) => <label key={option.id} className="tm-inline">
            <Checkbox.Root className="tm-checkbox" checked={selection.includes(option.id)} onCheckedChange={(checked) => {
              setSelection((current) => checked === true ? [...current, option.id] : current.filter((id) => id !== option.id));
              setPage(0);
            }}><Checkbox.Indicator>✓</Checkbox.Indicator></Checkbox.Root>
            <span className="truncate" title={option.displayName}>{option.displayName}</span>
            <small className="tm-muted">{n(option.sessionsCount)}</small>
          </label>)}
        </PopoverContent>
      </Popover>}
    </div>
    {failed && <p role="status" className="tm-state tm-warn">{t('loadFailed')}</p>}
    {!failed && !value && <p role="status" className="tm-state">{t('loading')}</p>}
    {value?.items.length ? <div className="tm-table-frame tm-analysis-table tm-session-table">
      <table>
        <thead><tr>
          <th>{t('sessionTitle')}</th><th>{t('agentModel')}</th>
          <th><Button variant="ghost" size="sm" aria-pressed={sort === 'tokens'} onClick={() => { setSort('tokens'); setPage(0); }}>{t('tokens')}</Button></th>
          <th><Button variant="ghost" size="sm" aria-pressed={sort === 'cost'} onClick={() => { setSort('cost'); setPage(0); }}>{t('spend')}</Button></th>
          <th>{t('sessionDuration')}</th><th>{t('subagentCount')}</th><th>{t('sessionAction')}</th>
        </tr></thead>
        <tbody>{value.items.map((session) => <tr key={session.id}>
          <td>
            <button type="button" className="tm-table-title" title={title(session)} onClick={() => setSelected(session)}>{title(session)}</button>
            <span className="tm-session-caption">
              <time dateTime={new Date(session.firstEventEpochMs).toISOString()}>{time(session.firstEventEpochMs)}</time>
              <span>{duration(session.lastEventEpochMs - session.firstEventEpochMs)}</span>
              <code title={session.sessionKey}>{t('sessionReference', { id: session.sessionKey.slice(0, 8) })}</code>
            </span>
          </td>
          <td><span className="tm-inline"><ProviderBrandMark providerId={session.providerId ?? session.sourceKind} />{providerLabel(session.providerId ?? session.sourceKind)}</span>
            {session.modelName && <span className="tm-table-caption" title={session.modelName}>{session.modelName}</span>}
          </td>
          <td title={session.tokenUnreportedEvents ? t('unknownTokens', { count: session.tokenUnreportedEvents }) : undefined}>
            {session.tokensTotal || !session.tokenUnreportedEvents ? tokens(session.tokensTotal) : t('dash')}{session.tokenUnreportedEvents ? ' †' : ''}
          </td>
          <td title={session.costUnknownEvents ? t('unknownPrice', { count: session.costUnknownEvents }) : undefined}>
            {session.costUsdMicros || !session.costUnknownEvents ? money(session.costUsdMicros) : t('dash')}{session.costUnknownEvents ? ' †' : ''}
          </td>
          <td>{duration(session.lastEventEpochMs - session.firstEventEpochMs)}</td>
          <td>{session.subagentCount ? <span className="tm-badge">{n(session.subagentCount)}</span> : t('dash')}</td>
          <td><Button type="button" variant="ghost" size="xs" onClick={() => setSelected(session)}>
            {t('details')}<ChevronRight aria-hidden="true" />
          </Button></td>
        </tr>)}</tbody>
      </table>
    </div> : value && <p className="tm-state">{t(supported ? 'noSessions' : 'coverageLocal')}</p>}
    {value && <Pagination page={currentPage} pageSize={PAGE_SIZE} total={value.total} onPageChange={setPage} />}
    {selected && <SessionDetail key={selected.id} session={selected} onBack={() => setSelected(undefined)} />}
  </section>;
}

export function SessionDetail({ session, onBack }: { session: SessionItem; onBack: () => void }) {
  const { t, tokens, money, n, time, duration } = useI18n();
  const { id, projectDisplayName, title, modelName } = session;
  const query = useCallback(() => window.tokenMeter.overview.subagentBreakdown(id), [id]);
  const { value: rows, failed } = useAnalyticsData(query, 0);
  const [search, setSearch] = useState('');
  const [order, setOrder] = useState<'tokens' | 'costUsdMicros' | 'lastEventMs'>('tokens');
  const visible = rows?.filter((row) => (row.label + ' ' + (row.model ?? '')).toLowerCase().includes(search.trim().toLowerCase()))
    .sort((a, b) => b[order] - a[order]);
  const totals = new Map<string, number>();
  for (const row of rows ?? []) {
    const model = row.model ?? t('dash');
    totals.set(model, (totals.get(model) ?? 0) + row.tokens);
  }
  const maximum = Math.max(1, ...totals.values());
  return <Sheet open onClose={onBack} title={t('subagentDetails')}
    description={[projectDisplayName, title || modelName, time(session.firstEventEpochMs)].filter(Boolean).join(' · ')}>
    <div className="tm-detail-metrics tm-session-metrics">
      <div className="tm-panel"><small>{t('tokens')}</small><strong><AnimatedMetric value={session.tokensTotal || !session.tokenUnreportedEvents ? session.tokensTotal : undefined} format={tokens} /></strong>
        {!!session.tokenUnreportedEvents && <small className="tm-warn">{t('unknownTokens', { count: session.tokenUnreportedEvents })}</small>}</div>
      <div className="tm-panel"><small>{t('spend')}</small><strong>{session.costUsdMicros || !session.costUnknownEvents ? money(session.costUsdMicros) : t('dash')}</strong>
        {!!session.costUnknownEvents && <small className="tm-warn">{t('unknownPrice', { count: session.costUnknownEvents })}</small>}</div>
      <div className="tm-panel"><small>{t('subagentCount')}</small><strong>{n(session.subagentCount)}</strong></div>
      <div className="tm-panel"><small>{t('sessionDuration')}</small><strong>{duration(session.lastEventEpochMs - session.firstEventEpochMs)}</strong></div>
    </div>
    <p className="tm-muted"><code title={session.sessionKey}>{t('sessionReference', { id: session.sessionKey.slice(0, 8) })}</code> · {t('events')} {n(session.eventsCount)}
      {session.creditEvents > 0 ? ' · ' + t('credits') + ' ' + formatCredits(session.creditsPicos) : ''}</p>
    {failed && <p role="status" className="tm-warn">{t('loadFailed')}</p>}
    {!failed && !rows && <p role="status">{t('loading')}</p>}
    {rows?.length === 0 && <p className="tm-state">{t('noSubagents')}</p>}
    {rows && rows.length > 0 && <>
      <section className="tm-panel">
        <h3>{t('subagentDistribution')}</h3>
        {[...totals].sort((a, b) => b[1] - a[1]).map(([model, total]) => <div className="tm-rank-row" key={model}>
          <span title={model} className="truncate">{model}</span>
          <span className="tm-share"><span style={{ transform: 'scaleX(' + total / maximum + ')' }} /></span>
          <strong>{tokens(total)}</strong>
        </div>)}
      </section>
      <div className="tm-section-head">
        <label className="tm-analysis-search"><Search size={14} /><Input type="search" aria-label={t('searchSubagents')}
          placeholder={t('searchSubagents')} value={search} onChange={(event) => setSearch(event.target.value)} /></label>
        <Choice label={t('sortBy')} value={order} onChange={(value) => setOrder(value as typeof order)}
          options={[{ value: 'tokens', label: t('tokens') }, { value: 'costUsdMicros', label: t('spend') }, { value: 'lastEventMs', label: t('lastUsed') }]} />
      </div>
      <div className="tm-table-frame"><table>
        <thead><tr><th>{t('subagentCount')}</th><th>{t('model')}</th><th>{t('tokens')}</th><th>{t('spend')}</th></tr></thead>
        <tbody>{visible?.map((row, index) => <tr key={row.label + row.lastEventMs + index}>
          <td className="truncate" title={row.label}>{row.label}</td>
          <td className="truncate" title={row.model ?? undefined}>{row.model ?? t('dash')}</td>
          <td title={row.tokenUnreportedEvents ? t('unknownTokens', { count: row.tokenUnreportedEvents }) : undefined}>
            {row.tokens || !row.tokenUnreportedEvents ? tokens(row.tokens) : t('dash')}{row.tokenUnreportedEvents ? ' †' : ''}</td>
          <td title={row.costUnknownEvents ? t('unknownPrice', { count: row.costUnknownEvents }) : undefined}>
            {row.costUsdMicros || !row.costUnknownEvents ? money(row.costUsdMicros) : t('dash')}{row.costUnknownEvents ? ' †' : ''}</td>
        </tr>)}</tbody>
      </table></div>
    </>}
  </Sheet>;
}
