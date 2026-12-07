import { useMemo, useState, type KeyboardEvent, type PointerEvent } from 'react';

import type { MeterSample, QuotaWindowBasis } from '../api.js';
import { formatTokens, parseUtcTimestamp } from '../format.js';

const segmentWidth = 5;
const tolerance = 1e-6;
const width = 600;
const height = 156;
const padding = 9;
const usageTicks = [0, 25, 50, 75, 100];
const dollarFormat = new Intl.NumberFormat('zh-CN', { style: 'currency', currency: 'USD' });
const numberFormat = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2 });
const readingTime = new Intl.DateTimeFormat('zh-CN', { month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

type PricedSegment = MeterSample & { costMicros: number };
type Coordinate = { x: number; y: number };

const position = (sample: MeterSample) => (sample.from + sample.to) / 2;
const x = (percent: number) => padding + percent / 100 * (width - 2 * padding);

function pricedRuns(samples: MeterSample[] = []): PricedSegment[][] {
  const runs: PricedSegment[][] = [];
  for (const sample of samples) {
    const { from, to, costMicros } = sample;
    if (Math.abs(to - from - segmentWidth) > tolerance || costMicros == null) continue;
    const point = { ...sample, costMicros };
    const run = runs.at(-1);
    if (run && Math.abs(run[run.length - 1].to - from) < tolerance) run.push(point);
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

function makePlot(basis: QuotaWindowBasis) {
  const series = [
    { key: 'current', label: '本窗口', runs: pricedRuns(basis.current.samples), dates: undefined },
    { key: 'previous', label: '上个窗口', runs: pricedRuns(basis.previous?.samples), dates: undefined },
    ...(basis.earlier ?? []).slice(0, 2).map((cycle, index) => {
      const from = parseUtcTimestamp(cycle.from);
      const through = parseUtcTimestamp(cycle.through);
      return { key: `earlier-${index + 2}`, label: `${index + 2} 轮前`, runs: pricedRuns(cycle.samples),
        dates: Number.isFinite(from) && Number.isFinite(through) && from <= through ? readingTime.formatRange(from, through) : undefined };
    }),
  ].map(line => ({ ...line, segments: line.runs.flat() }));
  const segments = series.flatMap(line => line.segments);
  const largest = Math.max(0.04, ...segments.map(sample => sample.costMicros / 1_000_000));
  const idealStep = largest / 4;
  const magnitude = 10 ** Math.floor(Math.log10(idealStep));
  const step = ([1, 2, 2.5, 5, 10].find(value => value * magnitude >= idealStep) ?? 10) * magnitude;
  const intervals = Math.ceil(largest / step);
  const costTicks = Array.from({ length: intervals + 1 }, (_, index) => (intervals - index) * step);
  const y = (dollars: number) => padding + (1 - dollars / costTicks[0]) * (height - 2 * padding);
  const lines = series.map(line => ({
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

function dollars(micros: number): string {
  return micros > 0 && micros < 10_000 ? '<US$0.01' : dollarFormat.format(micros / 1_000_000);
}

export function QuotaTrendChart({ basis }: { basis: QuotaWindowBasis }) {
  const { lines, costTicks, y } = useMemo(() => makePlot(basis), [basis]);
  const [selection, setSelection] = useState<number>();
  const [hidden, setHidden] = useState<string[]>([]);
  if (!lines.some(line => line.segments.length > 0)) return <p className="quota-meta">暂无已计价的完整 5% 分段</p>;

  const visible = lines.filter(line => !hidden.includes(line.key));
  const positions = [...new Set(visible.flatMap(line => line.segments.map(position)))].sort((a, b) => a - b);
  const selected = selection !== undefined && positions.includes(selection) ? selection : undefined;
  const readings = selected === undefined ? [] : visible.flatMap(line => {
    const segment = line.segments.find(sample => sample.from <= selected && selected < sample.to);
    return segment ? [{ key: line.key, label: line.label, segment }] : [];
  });

  function inspect(event: PointerEvent<SVGSVGElement>) {
    const bounds = event.currentTarget.getBoundingClientRect();
    if (bounds.width === 0 || positions.length === 0) return;
    const at = ((event.clientX - bounds.left) / bounds.width * width - padding) / (width - 2 * padding) * 100;
    const nearest = positions.reduce((best, point) => Math.abs(point - at) < Math.abs(best - at) ? point : best);
    setSelection(Math.abs(nearest - at) <= segmentWidth / 2 ? nearest : undefined);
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

  return (
    <section className="quota-basis-chart" aria-label="额度分段费用">
      <div className="quota-basis-chart-heading">
        <strong>每 5% 额度的 API 等值费用</strong>
        <div className="quota-basis-legend">
          {lines.map(line => <button key={line.key} type="button" data-cycle={line.key} title={line.dates}
            disabled={line.segments.length === 0} aria-pressed={line.segments.length > 0 && !hidden.includes(line.key)}
            onClick={() => toggle(line.key)}><i />{line.label}</button>)}
        </div>
      </div>
      <div className="quota-basis-plot">
        <div className="quota-basis-ticks" aria-hidden="true">
          {costTicks.map(value => <span key={value} style={{ top: `${y(value)}px` }}>${numberFormat.format(value)}</span>)}
        </div>
        <div>
          <div className="quota-basis-canvas" tabIndex={0} role="group" aria-label="用方向键查看额度区间和费用"
            onKeyDown={navigate} onBlur={() => setSelection(undefined)}>
            <svg viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none"
              role="img" aria-label="每消耗 5 个百分点的 API 等值费用"
              onPointerDown={inspect} onPointerMove={inspect} onPointerLeave={() => setSelection(undefined)}>
              {costTicks.map(value => <line className="quota-basis-grid" key={value}
                x1={padding} x2={width - padding} y1={y(value)} y2={y(value)} />)}
              <g className="quota-basis-curves">
                {[...visible].reverse().map(line => (
                  <g key={line.key} data-cycle={line.key}>
                    {line.paths.map(path => <path key={path} className="quota-basis-line" d={path} />)}
                  </g>
                ))}
              </g>
              {selected !== undefined ? (
                <line className="quota-basis-cursor" x1={x(selected)} x2={x(selected)} y1={padding} y2={height - padding} />
              ) : null}
              {readings.map(({ key, segment }) => <circle key={key} data-cycle={key} className="quota-basis-point"
                cx={x(position(segment))} cy={y(segment.costMicros / 1_000_000)} r="4" />)}
            </svg>
            {positions.length === 0 ? <p className="quota-basis-empty">选择周期查看曲线</p> : null}
            {selected !== undefined && readings.length > 0 ? (
              <div className="tip quota-basis-reading" role="tooltip" data-side={selected < 50 ? 'end' : 'start'}>
                {readings.map(({ key, label, segment }) => (
                  <div className="quota-basis-tooltip-entry" data-cycle={key} key={key}>
                    <div className="row"><span><i />{label}</span><strong>{dollars(segment.costMicros)}</strong></div>
                    <div className="row">
                      <span>{numberFormat.format(segment.from)}%–{numberFormat.format(segment.to)}%</span>
                      {segment.tokens !== undefined ? <span>{formatTokens(segment.tokens)} Token</span> : null}
                    </div>
                  </div>
                ))}
              </div>
            ) : null}
          </div>
          <div className="quota-basis-axis" aria-hidden="true">
            {usageTicks.map(value => <span key={value}>{value}%</span>)}
          </div>
          <p className="quota-basis-x-title">已用额度</p>
        </div>
      </div>
    </section>
  );
}
