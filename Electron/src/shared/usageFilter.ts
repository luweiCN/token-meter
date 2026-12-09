export interface UsageFilter {
  allTime?: boolean;
  dateFrom?: string;
  dateTo?: string;
  fromEpochMs?: number;
  toEpochMs?: number;
  providerId?: string;
  search?: string;
}

export function nextLocalDay(iso: string): number {
  const date = new Date(iso + 'T00:00:00');
  date.setDate(date.getDate() + 1);
  return date.getTime();
}
