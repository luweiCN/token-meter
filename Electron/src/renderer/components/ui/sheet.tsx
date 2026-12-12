import { X } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useRef, type ReactNode } from 'react';
import { useI18n } from '../../i18n/index.js';
import { Button } from './button.js';

export function Sheet({ title, description, className, accessory, children, open, onClose }: {
  title: string; description?: string; className?: string; accessory?: ReactNode; children: ReactNode; open: boolean; onClose: () => void;
}) {
  const { t } = useI18n();
  const returnFocus = useRef<HTMLElement | null>(null);
  return <Dialog.Root open={open} onOpenChange={(next) => { if (!next) onClose(); }}>
    <Dialog.Portal>
      <Dialog.Overlay className="tm-scrim" />
      <Dialog.Content className={className ? 'tm-sheet ' + className : 'tm-sheet'} {...(description ? {} : { 'aria-describedby': undefined })}
        onOpenAutoFocus={() => {
          returnFocus.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
        }}
        onCloseAutoFocus={(event) => {
          if (returnFocus.current?.isConnected) {
            event.preventDefault();
            returnFocus.current.focus({ preventScroll: true });
          }
        }}>
        <header className="tm-sheet-heading">
          <div className="min-w-0">
            <Dialog.Title className="truncate" title={title}>{title}</Dialog.Title>
            {description && <Dialog.Description className="tm-muted">{description}</Dialog.Description>}
          </div>
          {accessory}
          <Dialog.Close asChild>
            <Button variant="ghost" size="icon-sm" aria-label={t('close')}><X /></Button>
          </Dialog.Close>
        </header>
        {children}
      </Dialog.Content>
    </Dialog.Portal>
  </Dialog.Root>;
}
