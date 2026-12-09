import { Tooltip } from 'radix-ui';
import type { ReactElement, ReactNode } from 'react';

export function ControlTooltip({ label, children, side = 'right' }: { label: ReactNode; children: ReactElement; side?: 'top' | 'right' }) {
  return <Tooltip.Root>
    <Tooltip.Trigger asChild>{children}</Tooltip.Trigger>
    <Tooltip.Portal>
      <Tooltip.Content className="tm-tooltip" side={side} sideOffset={8}>{label}</Tooltip.Content>
    </Tooltip.Portal>
  </Tooltip.Root>;
}
export const TooltipProvider = Tooltip.Provider;
