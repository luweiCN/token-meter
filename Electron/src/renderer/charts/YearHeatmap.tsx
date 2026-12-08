import { useEffect, useLayoutEffect, useRef, useState, type CSSProperties } from 'react';
import { createPortal } from 'react-dom';
import type { DeviceReport, HeatmapDay } from '../api.js';
import { useI18n } from '../i18n/index.js';
import { buildCalendarGrid } from './calendar.js';
import { placeHeatmapPopover } from './heatmapPlacement.js';
import { logBucket } from './scale.js';
import { TOKEN_HEATMAP_BANDS, tokenHeatmapBand } from './tokenHeatmap.js';

export type HeatmapMetric = 'tokens' | 'costUsdMicros' | 'sessions' | 'events';
const labels = { tokens: 'tokens', costUsdMicros: 'spend', sessions: 'sessions', events: 'events' } as const;
type DayReading = Pick<HeatmapDay, HeatmapMetric | 'costUnknownEvents' | 'tokenUnreportedEvents'>;
type DetailRow = DayReading & { label: string; cacheHit?: number | null };
const emptyDay: DayReading = { tokens: 0, costUsdMicros: 0, sessions: 0, events: 0, tokenUnreportedEvents: 0 };

export function YearHeatmap({ days, lastDay, count = 365, metric = 'tokens', multi = false }: {
  days: HeatmapDay[]; lastDay: string; count?: number; metric?: HeatmapMetric; multi?: boolean;
}) {
  const i18n = useI18n();
  const { t, tokens, n, money, locale } = i18n;
  const [hover, setHover] = useState<{ date: string; cell: HTMLElement }>();
  const [detail, setDetail] = useState<{ key: string; rows: DetailRow[]; devices?: DeviceReport['devices'] }>();
  const cache = useRef(new Map<string, typeof detail>());
  const byProject = metric === 'sessions' || metric === 'events';
  const key = hover ? [hover.date, byProject, multi].join('/') : '';
  const pop = useRef<HTMLDivElement>(null);
  const [placement, setPlacement] = useState<ReturnType<typeof placeHeatmapPopover>>();
  useEffect(() => {
    if (!hover) return;
    const overview = window.tokenMeter?.overview;
    const cached = cache.current.get(key);
    const date = hover.date;
    let active = true;
    if (cached) setDetail(cached);
    else {
      const timer = window.setTimeout(() => {
        const load = byProject
          ? overview?.dayProjectBreakdown(date).then((rows) => rows.map((row) => ({ ...row, label: row.project })))
          : overview?.dayModelBreakdown(date).then((rows) => rows.map((row) => ({ ...row, label: row.model })));
        void Promise.all([
          load?.catch(() => []) ?? [],
          multi ? window.tokenMeter?.devices.query('', date, date).then((report) => report.devices).catch(() => undefined) : undefined,
        ]).then(([rows, devices]) => {
          if (!active) return;
          const found = { key, rows, devices };
          cache.current.set(key, found);
          setDetail(found);
        });
      }, 110);
      return () => { active = false; clearTimeout(timer); };
    }
  }, [hover, key, byProject, multi]);
  useEffect(() => { cache.current.clear(); }, [days]);
  useEffect(() => {
    if (!hover) return;
    const clear = () => setHover(undefined);
    window.addEventListener('scroll', clear, true);
    window.addEventListener('resize', clear);
    return () => { window.removeEventListener('scroll', clear, true); window.removeEventListener('resize', clear); };
  }, [hover]);
  useLayoutEffect(() => {
    const card = pop.current;
    if (!hover || !card) return;
    const measure = () => {
      setPlacement(placeHeatmapPopover(hover.cell.getBoundingClientRect(), card.offsetWidth, card.offsetHeight,
        window.innerWidth, window.innerHeight));
    };
    measure();
    const observer = typeof ResizeObserver === 'undefined' ? undefined : new ResizeObserver(measure);
    observer?.observe(card);
    return () => observer?.disconnect();
  }, [hover, detail]);

  const all = new Map(days.map((day) => [day.date, day]));
  const columns = buildCalendarGrid(lastDay, count);
  const max = Math.max(0, ...days.map((day) => day[metric]));
  const month = new Intl.DateTimeFormat(locale, { month: 'short' });
  const fullDate = new Intl.DateTimeFormat(locale, { dateStyle: 'long' });
  const monthColumns = columns.flatMap((column, index) => column.some(({ date }) => date?.endsWith('-01')) ? [index] : []).slice(-12);
  const day = hover ? all.get(hover.date) : undefined;
  const level = metric === 'tokens' ? tokenHeatmapBand(day?.tokens ?? 0).level : logBucket(day?.[metric] ?? 0, max);
  const minimum = TOKEN_HEATMAP_BANDS[level]?.minimumTokens ?? 0;
  const maximum = TOKEN_HEATMAP_BANDS[level + 1]?.minimumTokens;
  const band = level === 0 ? t('noActivity') : metric !== 'tokens' ? t('relativeLevel', { level })
    : maximum === undefined ? t('aboveTokenBand', { low: tokens(minimum, true) })
    : minimum === 1 ? t('belowTokenBand', { high: tokens(maximum, true) })
    : t('tokenBand', { low: tokens(minimum, true), high: tokens(maximum, true) });
  const read = (row: DayReading, name: HeatmapMetric) => {
    if (name === 'tokens') return (!row.tokens && row.tokenUnreportedEvents ? t('dash') : tokens(row.tokens, true)) + (row.tokenUnreportedEvents ? ' †' : '');
    if (name === 'costUsdMicros') return (!row.costUsdMicros && row.costUnknownEvents ? t('dash') : money(row.costUsdMicros)) + (row.costUnknownEvents ? ' †' : '');
    return n(row[name]);
  };
  const dateOf = (value: string) => new Date(value + 'T12:00:00');
  const changeCell = (date: string, cell: HTMLElement) => setHover((old) => old?.cell === cell ? old : { date, cell });

  return <>
    <div className="tm-heat-scroll">
      <div className="tm-heat-grid" style={{ '--weeks': columns.length } as CSSProperties}
        onMouseLeave={() => setHover(undefined)}>
        {columns.map((column, index) => {
          const monthStart = column.find(({ date }) => date?.endsWith('-01'))?.date;
          return <div key={index} className="tm-heat-week">
            <span className="tm-heat-month">{monthStart && monthColumns.includes(index) ? month.format(dateOf(monthStart)) : null}</span>
            {column.map(({ date }, row) => {
              const value = date ? all.get(date)?.[metric] ?? 0 : 0;
              const tokenBand = metric === 'tokens' ? tokenHeatmapBand(value) : null;
              return date ? <button key={date} type="button" className="tm-heat-cell"
                tabIndex={date === lastDay ? 0 : -1}
                aria-label={t('dateActivity', { date: fullDate.format(dateOf(date)) })}
                aria-describedby={hover?.date === date ? 'activity-reading' : undefined}
                style={{ background: tokenBand?.cssColor ?? 'var(--heat-' + logBucket(value, max) + ')' }}
                data-date={date} data-level={tokenBand?.level ?? logBucket(value, max)}
                onMouseEnter={(event) => changeCell(date, event.currentTarget)}
                onFocus={(event) => changeCell(date, event.currentTarget)}
                onBlur={() => setHover(undefined)}
                onKeyDown={(event) => {
                  if (event.key === 'Escape') return setHover(undefined);
                  const offsets: Record<string, number> = { ArrowRight: 7, ArrowLeft: -7, ArrowDown: 1, ArrowUp: -1 };
                  const delta = offsets[event.key];
                  if (delta === undefined) return;
                  event.preventDefault();
                  const next = dateOf(date);
                  next.setDate(next.getDate() + delta);
                  const key = String(next.getFullYear()) + '-' + String(next.getMonth() + 1).padStart(2, '0') + '-' + String(next.getDate()).padStart(2, '0');
                  event.currentTarget.closest('.tm-heat-grid')?.querySelector<HTMLElement>('[data-date="' + key + '"]')?.focus();
                }} /> : <span key={row} className="tm-heat-cell" />;
            })}
          </div>;
        })}
      </div>
    </div>
    {hover && createPortal(
      <div ref={pop} id="activity-reading" role="tooltip" className="tm-heat-tip"
        data-below={placement?.below} style={{
          left: placement?.left, top: placement?.top, visibility: placement ? 'visible' : 'hidden',
          '--arrow': (placement?.arrow ?? 0) + 'px',
        } as CSSProperties}>
        <div className="tm-heat-tip-body">
          <header className="tm-inline flex-wrap">
            <strong>{fullDate.format(dateOf(hover.date))}</strong>
            <span className="tm-badge">{band}</span>
            {day?.cacheHit != null && <span className="tm-muted">{t('cacheHit')} {i18n.percent(day.cacheHit)}</span>}
          </header>
          <div className="tm-heat-readings">
            {(Object.keys(labels) as HeatmapMetric[]).map((reading) => <div key={reading}>
              <small className="tm-muted">{t(labels[reading])}</small><b>{read(day ?? emptyDay, reading)}</b>
            </div>)}
          </div>
          {!!day?.costUnknownEvents && <small className="tm-warn">{t('unknownPrice', { count: day.costUnknownEvents })}</small>}
          {!!day?.tokenUnreportedEvents && <small className="tm-warn">{t('unknownTokens', { count: day.tokenUnreportedEvents })}</small>}
          {detail?.key === key && detail.rows.length > 0 && <>
            <h4>{t(byProject ? 'projects' : 'models')} {multi && <small className="tm-muted">· {t('localOnly')}</small>}</h4>
            <table><thead><tr>
              <th scope="col">{t(byProject ? 'projects' : 'model')}</th>
              {byProject ? <><td>{t('sessions')}</td><td>{t('events')}</td></>
                : <><td>{t('tokens')}</td><td>{t('spend')}</td><td>{t('cacheHit')}</td></>}
            </tr></thead><tbody>
              {[...detail.rows].sort((a, b) => b[metric] - a[metric]).slice(0, 6).map((row) => <tr key={row.label}>
                <th scope="row" title={row.label}>{row.label === '未归属项目' ? t('unknownProject') : row.label}</th>
                {byProject ? <><td>{read(row, 'sessions')}</td><td>{read(row, 'events')}</td></>
                  : <><td>{read(row, 'tokens')}</td><td>{read(row, 'costUsdMicros')}</td>
                    <td>{row.cacheHit != null ? i18n.percent(row.cacheHit) : t('dash')}</td></>}
              </tr>)}
            </tbody></table>
          </>}
          {detail?.key === key && detail.devices && detail.devices.length > 1 && <>
            <h4>{t('deviceBreakdown')}</h4>
            <table><thead><tr>
              <th scope="col">{t('devices')}</th><td>{t('tokens')}</td><td>{t('spend')}</td><td>{t('cacheHit')}</td>
            </tr></thead><tbody>{detail.devices.slice(0, 6).map((device) => {
              const eligible = device.input != null && device.cacheRead != null && device.cacheWrite != null
                ? device.input + device.cacheRead + device.cacheWrite : 0;
              return <tr key={device.id}>
                <th scope="row" title={device.name}>{device.name}</th>
                <td>{!device.tokens && device.unknownTokens ? t('dash') : tokens(device.tokens, true)}{device.unknownTokens ? ' †' : ''}</td>
                <td>{device.costMicros == null || (!device.costMicros && device.unknownCost) ? t('dash') : money(device.costMicros)}{device.unknownCost ? ' †' : ''}</td>
                <td>{eligible > 0 && device.cacheRead != null ? i18n.percent(device.cacheRead / eligible) : t('dash')}</td>
              </tr>;
            })}</tbody></table>
          </>}
        </div>
      </div>, document.body)}
  </>;
}
