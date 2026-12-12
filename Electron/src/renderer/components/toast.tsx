import { useEffect, useState } from 'react';
import { createPortal } from 'react-dom';
import { X } from 'lucide-react';
import { useI18n } from '../i18n/index.js';
import { Button } from './ui/button.js';

/// 全局页面 tip（用户裁定：成功/失败提示不再压在页面底部，统一浮在顶部）。
/// module 级单例：任何组件调 showToast，Layout 挂一个 ToastHost 渲染。

export interface Toast {
  kind: 'ok' | 'error';
  text: string;
  surface?: 'reset';
  saveFailure?: { returnFocus: HTMLElement | null };
}

let currentToast: Toast | null = null;
let listeners: Array<() => void> = [];

export function showToast(kind: Toast['kind'], text: string, surface?: Toast['surface'], saveFailure?: Toast['saveFailure']) {
  currentToast = { kind, text, surface, saveFailure };
  for (const listener of listeners) listener();
}

/// 立即收起（module 单例，测试用例之间也靠它隔离残留）。
export function dismissToast() {
  const target = currentToast?.saveFailure?.returnFocus;
  if (document.activeElement?.closest('.toast') && target?.isConnected &&
    !target.closest(':disabled, [aria-disabled="true"], [aria-hidden="true"], [inert]')) {
    target.focus({ preventScroll: true });
  }
  currentToast = null;
  for (const listener of listeners) listener();
}

export function clearSaveFailure() {
  if (currentToast?.saveFailure) dismissToast();
}

export function ToastHost() {
  const { t } = useI18n();
  const [toast, setToast] = useState<Toast | null>(currentToast);
  const [dialog, setDialog] = useState<Element | null>(null);

  useEffect(() => {
    const listener = () => {
      setToast(currentToast);
      setDialog(currentToast?.saveFailure ? document.querySelector('.detail-dialog-wide:has(.qp-layout)') : null);
    };
    listener();
    listeners = [...listeners, listener];
    return () => {
      listeners = listeners.filter((item) => item !== listener);
    };
  }, []);

  useEffect(() => {
    if (!dialog) return;
    // The provider dialog can close while the global notice is still visible.
    const detached = () => {
      if (!dialog.isConnected) setDialog(null);
    };
    detached();
    const observer = new MutationObserver(detached);
    observer.observe(document.body, { childList: true });
    return () => observer.disconnect();
  }, [dialog]);

  useEffect(() => {
    if (!toast) return;
    // 失败停留更久，给用户读错误的时间。
    const timer = window.setTimeout(dismissToast, toast.kind === 'ok' ? 2400 : 6000);
    return () => window.clearTimeout(timer);
  }, [toast]);

  if (!toast) return null;
  const content = (
    <div className={`toast toast--${toast.kind}`} data-surface={toast.surface}>
      <span role="status">{toast.text}</span>
      {toast.saveFailure && <Button variant="ghost" size="icon-sm" aria-label={t('autoDismiss')}
        onClick={dismissToast}><X className="size-3.5" /></Button>}
    </div>
  );
  return toast.surface === 'reset' ? createPortal(content, dialog ?? document.body) : content;
}
