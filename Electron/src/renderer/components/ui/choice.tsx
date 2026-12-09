import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from './select.js';
import { useI18n } from '../../i18n/index.js';

export function Choice({ label, value, options, onChange, className, disabled }: {
  label: string;
  value?: string;
  options: readonly { value: string; label: string }[];
  onChange: (value: string) => void;
  className?: string;
  disabled?: boolean;
}) {
  const { t } = useI18n();
  return <Select value={value} onValueChange={onChange} disabled={disabled}>
    <SelectTrigger size="sm" aria-label={label} className={className}>
      <SelectValue placeholder={t('choose')} />
    </SelectTrigger>
    <SelectContent position="popper" align="start" className="tm-select-menu">
      {options.map((item) => <SelectItem key={item.value} value={item.value}>{item.label}</SelectItem>)}
    </SelectContent>
  </Select>;
}
