export function placeHeatmapPopover(
  cell: Pick<DOMRect, 'left' | 'width' | 'top' | 'bottom'>,
  width: number, height: number, viewportWidth: number, viewportHeight: number,
) {
  const inset = 12;
  const gap = 10;
  const center = cell.left + cell.width / 2;
  const left = Math.max(inset, Math.min(center - width / 2, viewportWidth - width - inset));
  const below = cell.top - gap - height < inset;
  const targetTop = below ? cell.bottom + gap : cell.top - gap - height;
  const top = Math.max(inset, Math.min(targetTop, viewportHeight - height - inset));
  const arrow = Math.max(8, Math.min(center - left, width - 8));
  return { left, top, below, arrow };
}
