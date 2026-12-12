import { ArrowLeft, X } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useLayoutEffect, useRef, type ReactNode, type RefObject } from 'react';

import { Button } from './ui/button.js';
import { useI18n } from '../i18n/index.js';

export function DetailDialog({ title, description, back, returnFocus, wide, preventOutsideClose = false, className, overlayClassName, onCloseAutoFocus, children }: {
  title: string;
  description?: string;
  back?: { label: string; onClick: () => void };
  returnFocus?: RefObject<HTMLButtonElement | null>;
  wide?: boolean;
  preventOutsideClose?: boolean;
  className?: string;
  overlayClassName?: string;
  onCloseAutoFocus?: (event: Event) => void;
  children: ReactNode;
}) {
  const { t } = useI18n();
  const heading = useRef<HTMLHeadingElement>(null);
  const body = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    if (body.current) body.current.scrollTop = 0;
    (returnFocus?.current ?? heading.current)?.focus();
  }, [title, returnFocus]);

  return (
    <Dialog.Portal>
      <Dialog.Overlay className={['tm-scrim', overlayClassName].filter(Boolean).join(' ')} />
      <Dialog.Content
        className={['detail-dialog border-border', wide && 'detail-dialog-wide', className].filter(Boolean).join(' ')}
        {...(description ? {} : { 'aria-describedby': undefined })}
        onOpenAutoFocus={(event) => {
          event.preventDefault();
          heading.current?.focus();
        }}
        onCloseAutoFocus={onCloseAutoFocus}
        onPointerDownOutside={preventOutsideClose ? (event) => event.preventDefault() : undefined}
      >
        <header className="detail-head">
          {back ? (
            <Button variant="ghost" size="icon-sm" aria-label={back.label} title={back.label} onClick={back.onClick}>
              <ArrowLeft size={16} aria-hidden="true" />
            </Button>
          ) : null}
          <div className="detail-heading">
            <Dialog.Title ref={heading} tabIndex={-1}>{title}</Dialog.Title>
            {description ? <Dialog.Description>{description}</Dialog.Description> : null}
          </div>
          <Dialog.Close asChild>
            <Button variant="ghost" size="icon-sm" aria-label={t('close')}>
              <X size={17} aria-hidden="true" />
            </Button>
          </Dialog.Close>
        </header>
        <div className="detail-content" ref={body}>{children}</div>
      </Dialog.Content>
    </Dialog.Portal>
  );
}
