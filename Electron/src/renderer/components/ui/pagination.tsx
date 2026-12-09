import { ChevronLeft, ChevronRight, Ellipsis } from 'lucide-react';
import { useI18n } from '../../i18n/index.js';
import { Button } from './button.js';

function pageNumbers(page: number, count: number) {
  if (count <= 7) return Array.from({ length: count }, (_, index) => index);
  if (page <= 2) return [0, 1, 2, 3, 'after', count - 1] as const;
  if (page >= count - 3) return [0, 'before', count - 4, count - 3, count - 2, count - 1] as const;
  return [0, 'before', page - 1, page, page + 1, 'after', count - 1] as const;
}

export function Pagination({ page, pageSize, total, onPageChange }: {
  page: number;
  pageSize: number;
  total: number;
  onPageChange: (page: number) => void;
}) {
  const { n, t } = useI18n();
  const count = Math.ceil(total / pageSize);
  if (count <= 1) return null;
  return <nav aria-label={t('pagination')} className="flex flex-wrap items-center justify-between gap-2 pt-3 tabular-nums">
    <span className="text-xs text-muted-foreground">{t('pageRange', {
      start: n(page * pageSize + 1), end: n(Math.min((page + 1) * pageSize, total)), total: n(total),
    })}</span>
    <ul className="flex flex-wrap items-center gap-0.5">
      <li><Button type="button" variant="ghost" size="icon-sm" aria-label={t('previousPage')}
        disabled={page <= 0} onClick={() => onPageChange(page - 1)}><ChevronLeft /></Button></li>
      {pageNumbers(page, count).map((item) => <li key={item}>
        {typeof item === 'string' ? <span aria-hidden="true" className="grid size-6 place-items-center text-muted-foreground"><Ellipsis size={13} /></span>
          : <Button type="button" variant={item === page ? 'outline' : 'ghost'} size="icon-sm"
            aria-current={item === page ? 'page' : undefined} aria-label={t('pageNumber', { page: n(item + 1) })}
            onClick={() => onPageChange(item)}>{n(item + 1)}</Button>}
      </li>)}
      <li><Button type="button" variant="ghost" size="icon-sm" aria-label={t('nextPage')}
        disabled={page >= count - 1} onClick={() => onPageChange(page + 1)}><ChevronRight /></Button></li>
    </ul>
  </nav>;
}
