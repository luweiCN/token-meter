import { Activity, Gauge, LayoutGrid, MonitorSmartphone, PanelLeftClose, PanelLeftOpen, RefreshCw, Settings, TrendingUp } from 'lucide-react';
import { useEffect, useState, type ReactNode } from 'react';
import { useI18n } from '../i18n/index.js';
import { applyThemePref, storedThemePref, watchSystemTheme } from '../theme.js';
import { Button } from './ui/button.js';
import { ControlTooltip, TooltipProvider } from './ui/tooltip.js';
import { ToastHost } from './toast.js';

export type RouteName = 'dashboard' | 'analysis' | 'projects' | 'sessions' | 'models' | 'providers' | 'devices' | 'settings';

const nav = [
  { route: 'dashboard', label: 'overview', icon: LayoutGrid },
  { route: 'providers', label: 'quotas', icon: Gauge },
  { route: 'analysis', label: 'analytics', icon: TrendingUp },
  { route: 'devices', label: 'devices', icon: MonitorSmartphone },
  { route: 'settings', label: 'settings', icon: Settings },
] as const;
const sidebarPreference = 'tm-sidebar';
const narrowSidebar = '(width < 960px)';

export function Layout({ route, onRoute, lastScanEpochMs, isScanning, refresh, refreshing, deviceCount, quotaAlert, children }: {
  route: RouteName; onRoute: (route: RouteName) => void; lastScanEpochMs: number | null;
  isScanning: boolean; refresh: () => void; refreshing: boolean; deviceCount: number; quotaAlert: boolean; children: ReactNode;
}) {
  const i18n = useI18n();
  const [preferences, setPreferences] = useState<{ wide?: boolean; narrow?: boolean }>(() => {
    return {
      wide: localStorage.getItem(sidebarPreference) === 'collapsed',
      narrow: localStorage.getItem(sidebarPreference + '-narrow') !== 'expanded',
    };
  });
  const [narrow, setNarrow] = useState(() => window.matchMedia?.(narrowSidebar).matches ?? false);
  const collapsed = narrow ? preferences.narrow ?? true : preferences.wide ?? false;
  const sidebarAction = i18n.t(collapsed ? 'expandSidebar' : 'collapseSidebar');
  const section = route === 'models' || route === 'projects' || route === 'sessions' ? 'analysis' : route;
  const age = lastScanEpochMs === null ? null : Date.now() - lastScanEpochMs;

  useEffect(() => {
    applyThemePref(storedThemePref());
    return watchSystemTheme();
  }, []);
  useEffect(() => { document.documentElement.lang = i18n.locale; }, [i18n.locale]);
  useEffect(() => {
    const media = window.matchMedia?.(narrowSidebar);
    const onChange = (event: MediaQueryListEvent) => setNarrow(event.matches);
    media?.addEventListener?.('change', onChange);
    return () => media?.removeEventListener?.('change', onChange);
  }, []);

  function toggleSidebar() {
    localStorage.setItem(sidebarPreference + (narrow ? '-narrow' : ''), collapsed ? 'expanded' : 'collapsed');
    setPreferences({ ...preferences, [narrow ? 'narrow' : 'wide']: !collapsed });
  }

  return <TooltipProvider delayDuration={250}>
    <div className="tm-app">
      <ToastHost />
      <aside className="tm-sidebar" data-collapsed={collapsed}>
        <div className="tm-brand">
          <span className="tm-logo"><Activity size={16} aria-hidden="true" /></span><b>TokenMeter</b>
        </div>
        <nav id="tm-main-navigation" aria-label={i18n.t('navigation')}>
          {nav.map(({ route: target, label, icon: Icon }) => {
            const active = target === section;
            const badge = target === 'providers' && quotaAlert ? i18n.t('alert')
              : target === 'devices' && deviceCount > 1 ? i18n.n(deviceCount) : undefined;
            const button = <Button key={target} variant="ghost" type="button" className="tm-nav-item" aria-label={i18n.t(label)}
                aria-current={active ? 'page' : undefined}
                aria-description={badge} onClick={() => onRoute(target)}>
                <Icon size={16} aria-hidden="true" /><span className="tm-nav-label">{i18n.t(label)}</span>
                {badge && <span data-tone={target === 'providers' ? 'warn' : 'muted'} className="tm-badge">{badge}</span>}
              </Button>;
            return collapsed ? <ControlTooltip key={target} label={i18n.t(label)}>{button}</ControlTooltip> : button;
          })}
        </nav>
        <div className="tm-sidebar-footer">
          <ControlTooltip label={sidebarAction}>
            <Button type="button" variant="ghost" size="icon-xs" className="tm-sidebar-toggle" aria-label={sidebarAction}
              aria-controls="tm-main-navigation" aria-expanded={!collapsed} onClick={toggleSidebar}>
              {collapsed ? <PanelLeftOpen aria-hidden="true" /> : <PanelLeftClose aria-hidden="true" />}
            </Button>
          </ControlTooltip>
          <div className="tm-side-status">
            <div className="tm-side-reading min-w-0">
              <strong><i className="tm-status-dot" data-state={isScanning ? 'working' : age === null ? 'ended' : 'working'} />
                <span role={isScanning ? "status" : undefined} aria-label={isScanning ? i18n.t("scanning") : undefined}>{i18n.t(isScanning ? 'scanning' : 'live')}</span></strong>
              <small>{age === null ? i18n.t('waitingSync') : age < 60_000 ? i18n.t('synced')
                : i18n.t('lastSync', { time: i18n.relative(-age) })}</small>
            </div>
            <ControlTooltip label={i18n.t('refresh')}>
              <Button variant="ghost" size="icon-xs" type="button" aria-label={i18n.t('refresh')}
                disabled={refreshing} onClick={refresh}><RefreshCw className={refreshing ? 'tm-spin' : ''} /></Button>
            </ControlTooltip>
          </div>
        </div>
      </aside>
      <main className="tm-main"><div key={section} className="tm-route tm-enter">{children}</div></main>
    </div>
  </TooltipProvider>;
}
