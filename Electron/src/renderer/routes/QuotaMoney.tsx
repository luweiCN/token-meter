import { formatUsdMicros, formatUsdReference } from '../format.js';

export function QuotaMoney({ micros, approximate = false }: { micros: number; approximate?: boolean }) {
  const usd = formatUsdReference(micros, approximate);
  return (
    <>
      {approximate ? '约 ' : ''}{formatUsdMicros(micros, { approximate })}
      {usd ? <small className="quota-usd-reference">({usd})</small> : null}
    </>
  );
}
