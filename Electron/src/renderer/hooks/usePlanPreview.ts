import { useEffect, useState } from 'react';
import type { TokenPlanEstimate, TokenPlanPreview } from '../api.js';

export function usePlanPreview(requests: readonly TokenPlanPreview[]) {
  const key = JSON.stringify(requests);
  const [result, setResult] = useState<{ key: string; items?: TokenPlanEstimate[] }>();
  useEffect(() => {
    if (key === '[]') return;
    let cancelled = false;
    const timer = window.setTimeout(() => {
      window.tokenMeter.windows.previewTokenPlans(JSON.parse(key)).then(
        (items) => { if (!cancelled) setResult({ key, items }); },
        () => { if (!cancelled) setResult({ key }); },
      );
    }, 100);
    return () => { cancelled = true; clearTimeout(timer); };
  }, [key]);
  return result?.key === key ? result : undefined;
}
