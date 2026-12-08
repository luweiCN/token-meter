import { useEffect, useState } from 'react';
import type { UsageFilter } from '../../shared/usageFilter.js';
import type { Range } from '../components/ui/date-time-range.js';
import type { DeviceInventory } from './overviewScopes.js';

export interface AnalyticsScope {
  range: Range;
  filter: UsageFilter;
  scope: string;
  local: boolean;
  multi: boolean;
  inventory: DeviceInventory;
  revision: number;
}

export function useAnalyticsData<T>(load: () => Promise<T>, revision: number) {
  const [value, setValue] = useState<T>();
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    let current = true;
    setFailed(false);
    void load().then((next) => { if (current) setValue(next); })
      .catch(() => { if (current) { setValue(undefined); setFailed(true); } });
    return () => { current = false; };
  }, [load, revision]);
  return { value, failed };
}
