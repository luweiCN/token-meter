import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from './select.js';
import { useI18n } from '../../i18n/index.js';
import type { ComponentProps } from 'react';

export function Choice({ label, value, options, onChange, className, disabled, open, onOpenChange, trigger, content }: {
  label: string;
  value?: string;
  options: readonly { value: string; label: string }[];
  onChange: (value: string) => void;
  className?: string;
  disabled?: boolean;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  trigger?: ComponentProps<typeof SelectTrigger>;
  content?: ComponentProps<typeof SelectContent>;
}) {
  const { t } = useI18n();
  return <Select value={value} onValueChange={onChange} disabled={disabled} open={open} onOpenChange={onOpenChange}>
    <SelectTrigger size="sm" aria-label={label} className={className} {...trigger}>
      <SelectValue placeholder={t('choose')} />
    </SelectTrigger>
    <SelectContent position="popper" align="start" {...content} className={['tm-select-menu', content?.className].filter(Boolean).join(' ')}>
      {options.map((item) => <SelectItem key={item.value} value={item.value}>{item.label}</SelectItem>)}
    </SelectContent>
  </Select>;
}
