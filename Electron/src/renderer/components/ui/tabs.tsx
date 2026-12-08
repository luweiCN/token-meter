import { Tabs } from 'radix-ui';
import type { ReactNode } from 'react';

export function TabList({ label, options }: {
  label: string;
  options: readonly { value: string; label: ReactNode }[];
}) {
  return <Tabs.List className="tm-tabs" aria-label={label}>
    {options.map((option) => (
      <Tabs.Trigger key={option.value} className="tm-tab whitespace-nowrap shrink-0" value={option.value}>
        {option.label}
      </Tabs.Trigger>
    ))}
  </Tabs.List>;
}

export { Tabs };
