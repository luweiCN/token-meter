import { useMemo, type CSSProperties } from 'react';
import { useI18n } from '../i18n/index.js';
import { ControlTooltip } from '../components/ui/tooltip.js';

type Datum = { bucket: string; series: string; value: number };
type Series = { id: string; label: string; color: string };

export function UsageStack({ buckets, rows, series, format, label }: {
  buckets: string[]; rows: Datum[]; series: Series[];
  format: (value: number) => string; label: string;
}) {
  const { date } = useI18n();
  const bars = useMemo(() => {
    const groups = new Map<string, Map<string, number>>();
    for (const { bucket, series, value } of rows) {
      const group = groups.get(bucket) ?? new Map<string, number>();
      group.set(series, (group.get(series) ?? 0) + value);
      groups.set(bucket, group);
    }
    return buckets.map((bucket) => {
      const parts = series.map((item) => ({ ...item, value: groups.get(bucket)?.get(item.id) ?? 0 })).filter((part) => part.value > 0);
      return { bucket, parts, total: parts.reduce((total, part) => total + part.value, 0) };
    });
  }, [buckets, rows, series]);
  const maximum = Math.max(1, ...bars.map(({ total }) => total));
  const ticks = Math.ceil(buckets.length / 7);
  const day = (bucket: string) => date(new Date(bucket + 'T12:00:00'));

  return <figure className="tm-usage-chart" aria-label={label}>
    <div className="tm-usage-plot">
      <div className="tm-usage-axis" aria-hidden="true">{[1, 0.75, 0.5, 0.25, 0].map((scale) =>
        <span key={scale}>{format(maximum * scale)}</span>)}</div>
      <div className="tm-usage-scroll">
      <div className="tm-usage-grid" style={{ minWidth: bars.length * 11 }} key={label + buckets.join()}>
        {bars.map(({ bucket, total, parts }, index) => {
          const title = day(bucket) + ' · ' + format(total);
          return <div className="tm-usage-column" key={bucket}>
            <ControlTooltip side="top" label={<div>
              <strong>{title}</strong>
              {parts.map(({ id, label, color, value }) => <div className="tm-inline" key={id}>
                <span className="tm-chart-dot" style={{ background: color }} />{label} · {format(value)}
              </div>)}
            </div>}>
              <button type="button" aria-label={title} className="tm-usage-target" tabIndex={bars.length > 60 && index % ticks ? -1 : 0}>
                <span className="tm-usage-bar" style={{
                  height: (total / maximum * 100) + '%', '--bar-stagger': Math.min(85, index * 9) + 'ms',
                } as CSSProperties}>
                  {parts.map(({ id, value, color }) => <span key={id} style={{ flexGrow: value, backgroundColor: color }} />)}
                </span>
              </button>
            </ControlTooltip>
            <span className="tm-usage-tick">{index % ticks === 0 ? day(bucket) : ''}</span>
          </div>;
        })}
      </div>
      </div>
    </div>
    <figcaption className="tm-usage-legend">
      {series.map(({ id, label, color }) => <span key={id} className="tm-inline">
        <i className="tm-chart-dot" style={{ background: color }} />{label}
      </span>)}
    </figcaption>
  </figure>;
}
