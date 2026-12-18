import { useMemo, useState, type KeyboardEvent, type PointerEvent } from 'react';

import type { EstimateContext, MeterSample, QuotaWindowBasis } from '../api.js';

import { historicalReferenceSegments, historicalRounds, pricedQuotaSegments, QUOTA_SEGMENT_PERCENT, sampleRange } from '../routes/quotaComparison.js';
import { quotaDate } from '../routes/quotaForecast.js';
import { parseUtcTimestamp } from '../format.js';
import { useI18n } from '../i18n/index.js';
import { Button } from '../components/ui/button.js';

const width = 600;
const height = 156;
const padding = 9;
const usageTicks = [0, 25, 50, 75, 100];
type PricedSegment = ReturnType<typeof pricedQuotaSegments>[number];
type Coordinate = { x: number; y: number };

const position = (sample: MeterSample) => (sample.from + sample.to) / 2;
const x = (percent: number) => padding + percent / 100 * (width - 2 * padding);
const fullWindowCost = (segmentDollars: number) => segmentDollars * (100 / QUOTA_SEGMENT_PERCENT);

function pricedRuns(samples: PricedSegment[]): PricedSegment[][] {
  const runs: PricedSegment[][] = [];
  for (const point of samples) {
    const run = runs.at(-1);
    if (run && Math.abs(run[run.length - 1].to - point.from) < 0.000001) run.push(point);
    else runs.push([point]);
  }
  return runs;
}

function smoothPath(points: Coordinate[]): string {
  const slopes = points.slice(1).map((point, index) =>
    (point.y - points[index].y) / (point.x - points[index].x));
  const tangents = points.map((_, index) => {
    const left = slopes[index - 1];
    const right = slopes[index];
    if (left === undefined || right === undefined) return left ?? right ?? 0;
    // Keep the curve within the measured values on both sides of each knot.
    return left * right > 0 ? Math.sign(left) * Math.min(Math.abs(left), Math.abs(right)) : 0;
  });
  return points.reduce((path, point, index) => {
    if (index === 0) return `M ${point.x} ${point.y}`;
    const before = points[index - 1];
    const handle = (point.x - before.x) / 3;
    return `${path} C ${before.x + handle} ${before.y + handle * tangents[index - 1]} ${point.x - handle} ${point.y - handle * tangents[index]} ${point.x} ${point.y}`;
  }, '');
}

function makePlot(basis: QuotaWindowBasis, conflict: boolean, expired: boolean) {
  const series = [conflict ? undefined : basis.current, ...historicalRounds(basis).slice(0, 3)].map((cycle, index) => {
    const priced = pricedQuotaSegments(cycle?.samples);
    const references = index > 0 || expired ? historicalReferenceSegments(cycle?.samples) : [];
    return { key: ['current', 'previous', 'earlier-2', 'earlier-3'][index], index, runs: pricedRuns(priced), references,
      segments: [...priced, ...references] };
  });
  const segments = series.flatMap(line => line.segments);
  const largest = Math.max(0.04, ...segments.map(sample => sample.costMicros / 1_000_000));
  const idealStep = largest / 4;
  const magnitude = 10 ** Math.floor(Math.log10(idealStep));
  const step = ([1, 2, 2.5, 5, 10].find(value => value * magnitude >= idealStep) ?? 10) * magnitude;
  const intervals = Math.ceil(largest / step);
  const costTicks = Array.from({ length: intervals + 1 }, (_, index) => (intervals - index) * step);
  const y = (dollars: number) => padding + (1 - dollars / costTicks[0]) * (height - 2 * padding);
  const lines = series.filter(line => line.segments.length).map(line => ({
    ...line,
    paths: line.runs.map(run => {
      if (run.length === 1) {
        const [sample] = run;
        return `M ${x(sample.from)} ${y(sample.costMicros / 1_000_000)} H ${x(sample.to)}`;
      }
      const coordinates = run.map(sample => ({ x: x(position(sample)), y: y(sample.costMicros / 1_000_000) }));
      return smoothPath(coordinates);
    }),
  }));
  return { lines, costTicks, y };
}

export function QuotaTrendChart({ basis, previous, expired = false, conflict = false, costBasis }: {
  basis: QuotaWindowBasis; previous?: EstimateContext['previous']; expired?: boolean;
  conflict?: boolean; costBasis?: MeterSample;
}) {
  const i18n = useI18n();
  const currentLast = basis.current.readings?.at(-1);
  const last = basis.previous?.readings?.at(-1);
  const label = (index: number) => {
    if (index === 0) {
      if (!expired) return i18n.t('currentRound');
      const at = currentLast?.at;
      return at && Number.isFinite(parseUtcTimestamp(at)) ? quotaDate(at, i18n.locale) : i18n.t('pastWindow');
    }
    const at = index === 1 ? last?.at : basis.earlier?.[index - 2]?.through;
    if (!at || !Number.isFinite(parseUtcTimestamp(at))) return i18n.t('pastWindow');
    if (!expired && index === 1 && previous?.adjacent && last && previous.at === last.at &&
      (previous.remainingPercent === undefined || previous.remainingPercent === last.remainingPercent)) {
      return i18n.t('previousWindow');
    }
    return quotaDate(at, i18n.locale);
  };
  const { lines, costTicks, y } = useMemo(() => makePlot(basis, conflict, expired), [basis, conflict, expired]);
  const [selection, setSelection] = useState<number>();
  const [hidden, setHidden] = useState<string[]>([]);
  if (!lines.length) return null;

  const visible = lines.filter(line => !hidden.includes(line.key));
  const positions = [...new Set(visible.flatMap(line => line.segments.map(position)))].sort((a, b) => a - b);
  const selected = selection !== undefined && positions.includes(selection) ? selection : undefined;
  const readings = selected === undefined ? [] : visible.flatMap(line => {
    const segment = line.segments.find(sample => sample.from <= selected && selected < sample.to);
    return segment ? [{ key: line.key, label: label(line.index), segment, reference: line.references.includes(segment) }] : [];
  });

  function inspect(event: PointerEvent<SVGSVGElement>) {
    const bounds = event.currentTarget.getBoundingClientRect();
    if (bounds.width === 0 || positions.length === 0) return;
    const at = ((event.clientX - bounds.left) / bounds.width * width - padding) / (width - 2 * padding) * 100;
    const nearest = positions.reduce((best, point) => Math.abs(point - at) < Math.abs(best - at) ? point : best);
    setSelection(Math.abs(nearest - at) <= QUOTA_SEGMENT_PERCENT / 2 ? nearest : undefined);
  }

  function navigate(event: KeyboardEvent<HTMLDivElement>) {
    if (positions.length === 0) return;
    const index = selected === undefined ? -1 : positions.indexOf(selected);
    const last = positions.length - 1;
    switch (event.key) {
      case 'ArrowLeft': setSelection(positions[index < 0 ? last : Math.max(0, index - 1)]); break;
      case 'ArrowRight': setSelection(positions[Math.min(last, index + 1)]); break;
      case 'Home': setSelection(positions[0]); break;
      case 'End': setSelection(positions[last]); break;
      default: return;
    }
    event.preventDefault();
  }

  function toggle(key: string) {
    setSelection(undefined);
    setHidden(keys => keys.includes(key) ? keys.filter(item => item !== key) : [...keys, key]);
  }

  const trend = i18n.t('trend', { count: lines.length });
  return (
    <section className="quota-basis-chart" aria-label={trend}>
      <div className="quota-basis-chart-heading">
        <strong title={i18n.t('perSegment')}>{trend}</strong>
        {costBasis?.costMicros !== undefined && <span className="tm-badge" data-tone="warn">
          {i18n.t('segmentBasisCost', { range: sampleRange(costBasis, i18n.percent), value: i18n.usd(costBasis.costMicros / 1_000_000) })}
        </span>}
      </div>
      {visible.some(line => line.references.length > 0) && <p className="tm-muted text-xs">{i18n.t('quotaReferenceLegend')}</p>}
      <div className="quota-basis-legend">
        {lines.map(line => <Button key={line.key} size="xs" variant="ghost" type="button" data-cycle={line.key}
          aria-pressed={!hidden.includes(line.key)} onClick={() => toggle(line.key)}><i />{label(line.index)}</Button>)}
      </div>
      <div className="quota-basis-plot">
        <div className="quota-basis-ticks" aria-hidden="true">
          {costTicks.map(value => <span key={value} style={{ top: `${y(value)}px` }}>{i18n.usd(fullWindowCost(value))}</span>)}
        </div>
        <div>
          <div className="quota-basis-canvas" tabIndex={0} role="group" aria-label={i18n.t('trendKeyboard')}
            onKeyDown={navigate} onBlur={() => setSelection(undefined)}>
            <svg viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none"
              role="img" aria-label={i18n.t('perSegment')}
              onPointerDown={inspect} onPointerMove={inspect} onPointerLeave={() => setSelection(undefined)}>
              {costTicks.map(value => <line className="quota-basis-grid" key={value}
                x1={padding} x2={width - padding} y1={y(value)} y2={y(value)} />)}
              <g className="quota-basis-curves">
                {[...visible].reverse().map(line => (
                  <g key={line.key} data-cycle={line.key}>
                    {line.paths.map(path => <path key={path} className="quota-basis-line" d={path} pathLength={1} />)}
                    {line.references.map(segment => <circle key={JSON.stringify([segment.from, segment.to, segment.toAt])}
                      className="quota-basis-reference" cx={x(position(segment))} cy={y(segment.costMicros / 1_000_000)} r="4" />)}
                  </g>
                ))}
              </g>
              {selected !== undefined ? (
                <line className="quota-basis-cursor" x1={x(selected)} x2={x(selected)} y1={padding} y2={height - padding} />
              ) : null}
              {readings.map(({ key, segment, reference }) => <circle key={key} data-cycle={key}
                className={reference ? 'quota-basis-reference' : 'quota-basis-point'}
                cx={x(position(segment))} cy={y(segment.costMicros / 1_000_000)} r={reference ? 6 : 4} />)}
            </svg>
            {positions.length === 0 ? <p className="quota-basis-empty">{i18n.t('selectRound')}</p> : null}
            {selected !== undefined && readings.length > 0 ? (
              <div className="tip quota-basis-reading" role="tooltip" data-side={selected < 50 ? 'end' : 'start'}>
                {readings.map(({ key, label, segment, reference }) => (
                  <div className="quota-basis-tooltip-entry" data-cycle={key} key={key}>
                    <div className="row"><span><i />{label}</span>
                      {!reference && <strong>{i18n.t('fullCost', { value: i18n.usd(fullWindowCost(segment.costMicros / 1_000_000)) })}</strong>}
                    </div>
                    <div className="row">
                      <span>{sampleRange(segment, i18n.percent)}</span>
                      {segment.tokens !== undefined ? <span>
                        {i18n.tokens(segment.tokens)} {i18n.t(segment.tokenExcluded ? 'quotaRecordedTokens' : 'tokens')}
                      </span> : null}
                    </div>
                    <div className="row">{i18n.t('segmentCost', { value: i18n.usd(segment.costMicros / 1_000_000) })}</div>
                    {reference && <div className="row tm-muted">{i18n.t('quotaReferencePoint')}</div>}
                  </div>
                ))}
              </div>
            ) : null}
          </div>
          <div className="quota-basis-axis" aria-hidden="true">
            {usageTicks.map(value => <span key={value}>{i18n.percent(value / 100)}</span>)}
          </div>
          <p className="quota-basis-x-title">{i18n.t('usedQuota')}</p>
        </div>
      </div>
    </section>
  );
}
