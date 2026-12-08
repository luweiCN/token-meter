import { Tooltip } from 'radix-ui';
import type { ReactElement } from 'react';

export function ControlTooltip({ label, children }: { label: string; children: ReactElement }) {
  return <Tooltip.Root>
    <Tooltip.Trigger asChild>{children}</Tooltip.Trigger>
    <Tooltip.Portal>
      <Tooltip.Content className="tm-tooltip" side="right" sideOffset={8}>{label}</Tooltip.Content>
    </Tooltip.Portal>
  </Tooltip.Root>;
}
export const TooltipProvider = Tooltip.Provider;
