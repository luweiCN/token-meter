import { Search } from 'lucide-react';
import { useEffect, useMemo, useState } from 'react';
import type { RouteName } from '../components/Layout.js';
import { Choice } from '../components/ui/choice.js';
import { DateTimeRangePicker, presetRange, usageBounds } from '../components/ui/date-time-range.js';
import { Input } from '../components/ui/input.js';
import { TabList, Tabs } from '../components/ui/tabs.js';
import { useI18n } from '../i18n/index.js';
import { PROVIDERS } from '../providers.js';
import { AnalyticsOverview } from './AnalyticsOverview.js';
import { Models } from './Models.js';
import { Projects } from './Projects.js';
import { Sessions } from './Sessions.js';
import type { DeviceInventory } from './overviewScopes.js';
import './analytics.css';

const views = ['analysis', 'models', 'projects', 'sessions'] as const;
export type AnalyticsView = typeof views[number];

export function Analytics({ route, onRoute, inventory }: {
  route: AnalyticsView; onRoute: (route: RouteName) => void; inventory: DeviceInventory;
}) {
  const { t } = useI18n();
  const [range, setRange] = useState(() => presetRange('lastThirty'));
  const [scope, setScope] = useState('all');
  const [agent, setAgent] = useState('all');
  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    const timer = window.setTimeout(() => setQuery(search.trim()), 150);
    return () => clearTimeout(timer);
  }, [search]);
  useEffect(() => window.tokenMeter.overview.onInvalidate(() => setRevision((value) => value + 1)), []);
  const devices = inventory?.report.devices ?? [];
  const multi = devices.length > 1;
  const selected = !multi || scope !== 'all' && scope !== 'local' && !devices.some(({ id }) => id === scope) ? 'local' : scope;
  const filter = useMemo(() => ({
    ...usageBounds(range), providerId: agent === 'all' ? undefined : agent, search: query || undefined,
  }), [range, agent, query]);
  const context = { range, filter, scope: selected, local: selected === 'local', multi, inventory, revision };
  function open(view: 'models' | 'projects', name?: string) {
    if (name !== undefined) { setSearch(name); setQuery(name); }
    onRoute(view);
  }
  return <Tabs.Root value={route} onValueChange={(value) => onRoute(value as AnalyticsView)}>
    <header className="tm-topbar tm-analysis-top">
      <h1>{t('analytics')}</h1>
      <TabList label={t('analytics')} options={views.map((value) => ({ value, label: t(value === 'analysis' ? 'overview' : value) }))} />
    </header>
    <div className="tm-content tm-analysis">
      <div className="tm-analysis-filters">
        <DateTimeRangePicker value={range} onChange={setRange} />
        {multi && <Choice label={t('deviceScope')} value={selected} onChange={setScope} options={[
          { value: 'all', label: t('allDevices', { count: devices.length }) },
          { value: 'local', label: t('localOnly') },
          ...devices.filter((device) => !device.local).map(({ id, name }) => ({ value: id, label: name })),
        ]} />}
        <Choice label={t('allAgents')} value={agent} onChange={setAgent} options={[
          { value: 'all', label: t('allAgents') }, ...PROVIDERS.map(({ id, label }) => ({ value: id, label })),
        ]} />
        <label className="tm-analysis-search"><Search size={14} /><Input type="search" aria-label={t('searchUsage')}
          placeholder={t('searchUsage')} value={search} onChange={(event) => setSearch(event.target.value)} /></label>
      </div>
      <Tabs.Content value={route} className="tm-analysis-pane tm-view-in" key={route}>
        {route === 'analysis' && <AnalyticsOverview context={context} onOpen={open} />}
        {route === 'models' && <Models context={context} />}
        {route === 'projects' && <Projects context={context} />}
        {route === 'sessions' && <Sessions context={context} />}
      </Tabs.Content>
    </div>
  </Tabs.Root>;
}
