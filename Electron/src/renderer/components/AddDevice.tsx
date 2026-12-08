import { Plus, X } from 'lucide-react';
import { Dialog } from 'radix-ui';
import { useEffect, useRef, useState } from 'react';
import { isPairInvitation, type PairEvent, type PairRequest, type PairRole, type TrustedDevice } from '../../shared/pairing.js';
import { showToast } from './toast.js';
import { Button } from './ui/button.js';
import { Choice } from './ui/choice.js';
import { Input } from './ui/input.js';
import { TabList, Tabs } from './ui/tabs.js';
import { useI18n } from '../i18n/index.js';

type Props = { invitation: string | null; onInvitationHandled?: () => void; onPaired: () => void; manage?: { id?: string } };
type Screen = 'create' | 'join' | 'manage';
export const pairRoleKeys = { peer: 'pairPeer', viewer: 'pairViewer', source: 'pairSource' } as const;

function Invitation({ event, copyCode }: { event: Extract<PairEvent, { state: 'invitation' }>; copyCode: () => void }) {
  const { t } = useI18n();
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, []);
  const seconds = Math.max(0, Math.ceil((Date.parse(event.expiresAt) - now) / 1000));
  const remaining = Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0');
  return <div className="pair-invite">
    <p>{t("pairInviteInstruction")}</p>
    <code className="pair-code">{event.code}</code>
    <p className="pair-meta">{t(pairRoleKeys[event.role])} · {seconds ? t('pairExpiry', { time: remaining }) : t('pairExpired')}</p>
    <div className="pair-actions">
      <Button variant="outline" disabled={!seconds} onClick={copyCode}>{t("copyPairCode")}</Button>
    </div>
  </div>;
}

function TrustedDevices({ onChange, selected }: { onChange: () => void; selected?: string }) {
  const { t } = useI18n();
  const [peers, setPeers] = useState<TrustedDevice[] | null>(null);
  const [removing, setRemoving] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [reload, setReload] = useState(0);
  useEffect(() => {
    let active = true;
    window.tokenMeter.pairing.list().then(result => { if (active) setPeers(result); })
      .catch(() => { if (active) setError(t('pairingUnavailable')); });
    return () => { active = false; };
  }, [reload]);
  async function remove(id: string) {
    setBusy(true);
    try {
      await window.tokenMeter.pairing.remove(id);
      setPeers(previous => previous?.filter(p => p.id !== id) ?? []);
      setRemoving(null);
      setError('');
      onChange();
    } catch { setError(t('unpairFailed')); }
    finally { setBusy(false); }
  }
  return <>
    {error && <p role="alert">{error} <Button variant="outline" onClick={() => { setError(''); setReload(n => n + 1); }}>{t("retry")}</Button></p>}
    {!peers && !error && <p role="status">{t("loading")}</p>}
    {peers?.length === 0 && <p>{t("noTrustedDevices")}</p>}
    {peers?.filter((peer) => !selected || peer.id === selected).map(peer => <div className="pair-trust" key={peer.id}>
      <div><strong>{peer.name}</strong><span>{t(pairRoleKeys[peer.role])}</span></div>
      {removing === peer.id ? <>
        <p>{t("unpairNotice")}</p>
        <div className="pair-actions">
          <Button variant="destructive" disabled={busy} onClick={() => void remove(peer.id)}>{t("confirmUnpair")}</Button>
          <Button variant="outline" disabled={busy} onClick={() => setRemoving(null)}>{t("keepPairing")}</Button>
        </div>
      </> : <Button variant="outline" aria-label={t('unpairName', { name: peer.name })} onClick={() => setRemoving(peer.id)}>{t("unpair")}</Button>}
    </div>)}
  </>;
}

export function AddDevice({ invitation, onInvitationHandled, onPaired, manage }: Props) {
  const { t } = useI18n();
  const [open, setOpen] = useState(false);
  const [selection, setSelection] = useState<string>();
  const [screen, setScreen] = useState<Screen>('create');
  const [role, setRole] = useState<PairRole>('peer');
  const [joinRole, setJoinRole] = useState<PairRole>('peer');
  const [value, setValue] = useState('');
  const [event, setEvent] = useState<PairEvent | null>(null);
  const [deciding, setDeciding] = useState(false);
  const session = useRef<string | null>(null);
  const api = window.tokenMeter.pairing;

  useEffect(() => {
    const unsubscribe = api.onUpdate((id, update) => {
      if (id !== session.current) return;
      setEvent(previous => update.state === 'waiting' && previous?.state === 'confirm'
        ? { ...update, verification: previous.verification } : update);
      setDeciding(false);
      if (!['confirm', 'connecting', 'invitation', 'waiting'].includes(update.state)) session.current = null;
      if (update.state === 'paired') onPaired();
    });
    return () => {
      unsubscribe();
      if (session.current) {
        void api.cancel(session.current).catch(() => {});
        session.current = null;
      }
    };
  }, [api, onPaired]);

  useEffect(() => {
    // A new link cannot cancel a verification the user is already reviewing.
    if (invitation && !session.current) {
      setValue(invitation);
      setScreen('join');
      setEvent(null);
      setOpen(true);
      onInvitationHandled?.();
    }
  }, [invitation, onInvitationHandled, event?.state]);

  useEffect(() => {
    if (!manage || session.current) return;
    setSelection(manage.id);
    setScreen('manage');
    setOpen(true);
  }, [manage]);

  function reset() {
    if (session.current) void api.cancel(session.current).catch(() => {});
    session.current = null;
    setEvent(null);
    setDeciding(false);
  }

  function changeOpen(next: boolean) {
    if (!next) { reset(); setValue(''); }
    setOpen(next);
  }

  async function start(request: PairRequest) {
    if (session.current) return;
    const id = crypto.randomUUID();
    session.current = id;
    setEvent({ state: 'connecting' });
    try { await api.start(id, request); }
    catch { if (session.current === id) { session.current = null; setEvent({ state: 'error', message: t('pairStartFailed') }); } }
  }

  async function decide(approve: boolean) {
    const id = session.current;
    if (!id || deciding) return;
    setDeciding(true);
    try { await api.decide(id, approve); }
    catch {
      if (id === session.current) {
        reset();
        setEvent({ state: 'error', message: t('pairConfirmFailed') });
      }
    }
  }

  function copyCode() {
    if (session.current) void api.copy(session.current, 'code')
      .then(() => showToast('ok', t('pairCodeCopied')))
      .catch(() => showToast('error', t('pairCopyFailure')));
  }

  const title = screen === 'manage' ? t('pairedDevices') : (event?.state === 'confirm' || event?.state === 'waiting') ? t('verifyDevice') : event?.state === 'paired' ? t('pairSuccess') : t('addDevice');
  return <Dialog.Root open={open} onOpenChange={changeOpen}>

    <Dialog.Trigger asChild><Button type="button" onClick={() => { setScreen('create'); setValue(''); }}><Plus />{t("addDevice")}</Button></Dialog.Trigger>
    <Dialog.Portal><Dialog.Overlay className="tm-scrim" /><Dialog.Content className="tm-pair-dialog" aria-describedby={undefined}
      onPointerDownOutside={e => { if (session.current) e.preventDefault(); }}>
      <div className="pair-head"><Dialog.Title>{title}</Dialog.Title><Dialog.Close asChild><Button variant="ghost" size="icon-sm" aria-label={t("close")}><X /></Button></Dialog.Close></div>
      {screen === 'manage' ? <TrustedDevices onChange={onPaired} selected={selection} /> : <>
        {!event && <>
          <Tabs.Root value={screen} onValueChange={(next) => setScreen(next as Screen)}>
            <TabList label={t('pairMethod')} options={[
              { value: 'create', label: t('inviteDevice') }, { value: 'join', label: t('enterPairCode') },
            ]} />
          </Tabs.Root>
          {screen === 'create' ? <div className="pair-form">
            <div className="pair-field">
              <span>{t("pairPermission")}</span>
              <Choice label={t("pairPermission")} value={role}
                options={[{ value: 'peer', label: t('pairSyncUsage') }, { value: 'viewer', label: t('pairReadUsage') }]}
                onChange={(next) => setRole(next as PairRole)} />
              <p>{role === 'peer' ? t('pairTwoWayNote') : t('pairReadOnlyNote')}</p>
            </div>
            <div className="pair-actions"><Button variant="default" onClick={() => void start({ mode: 'create', role })}>{t("createInvitation")}</Button></div>
          </div> : <form className="pair-form" onSubmit={e => {
            e.preventDefault();
            if (isPairInvitation(value.trim())) void start({ mode: 'join', invitation: value.trim(), role: joinRole });
          }}>
            <div className="pair-field">
              <label htmlFor="pair-input">{t("pairCode")}</label>
              <Input id="pair-input" placeholder={t("pairCodePlaceholder")} type="text" value={value} maxLength={2048}
                spellCheck={false} autoCapitalize="off" autoComplete="off" onChange={e => setValue(e.target.value)} />
              <p>{t('pairJoinInstruction')}</p>
            </div>
            <div className="pair-field">
              <span>{t("pairAllowedConnection")}</span>
              <Choice label={t("pairAllowedConnection")} value={joinRole}
                options={[{ value: 'peer', label: t('pairBothApprove') }, { value: 'viewer', label: t('pairOnlyView') }]}
                onChange={(next) => setJoinRole(next as PairRole)} />
            </div>
            <div className="pair-actions"><Button variant="default" type="submit" disabled={!isPairInvitation(value.trim())}>{t("joinPair")}</Button></div>
          </form>}
        </>}
        {event?.state === 'connecting' && <p role="status">{t("pairConnecting")}</p>}
        {event?.state === 'invitation' && <Invitation event={event} copyCode={copyCode} />}
        {event?.state === 'confirm' && <div className="pair-verify">
          <strong>{event.name}</strong>
          <span>{event.role === 'viewer' ? (event.canApprove ? t('pairOtherReadOnly') : t('pairThisReadOnly')) : t('pairBothSync')}</span>
          <p>{t("compareCodes")}</p>
          <code className="pair-code" aria-label={t("verifyCode")}>{event.verification}</code>
          {event.canApprove ? <div className="pair-actions">
            <Button variant="default" disabled={deciding} onClick={() => void decide(true)}>{deciding ? t('submitting') : t('confirmPair')}</Button>
            <Button variant="destructive" disabled={deciding} onClick={() => void decide(false)}>{t("rejectPair")}</Button>
          </div> : <p role="status">{t("confirmOnInvitingDevice")}</p>}
        </div>}
        {event?.state === 'waiting' && <div className="pair-verify" role="status">
          <strong>{event.name}</strong>
          <p>{t("waitingForDevice")}</p>
          {event.verification && <code className="pair-code" aria-label={t("verifyCode")}>{event.verification}</code>}
        </div>}
        {event?.state === 'paired' && <><p role="status">{t('pairedWith', { name: event.name })} {event.role === 'peer' ? t('pairBothSync') : t('pairedReadOnly')}</p>
          <div className="pair-actions"><Dialog.Close asChild><Button type="button">{t("done")}</Button></Dialog.Close></div></>}
        {event && ['error', 'expired', 'cancelled', 'rejected'].includes(event.state) && 'message' in event && <>
          <p role="alert">{t(event.state === 'expired' ? 'pairExpired' : event.state === 'cancelled' ? 'pairCancelled' : event.state === 'rejected' ? 'pairRejected' : 'pairStartFailed')}</p><Button variant="outline" onClick={() => { reset(); setValue(''); }}>{t("pairAgain")}</Button>
        </>}
        {(event?.state === 'connecting' || event?.state === 'invitation' || event?.state === 'waiting' || (event?.state === 'confirm' && !event.canApprove)) &&
          <Button variant="ghost" onClick={() => { reset(); setEvent({ state: 'cancelled', message: t('pairCancelled') }); }}>{t("cancelPair")}</Button>}
      </>}
    </Dialog.Content></Dialog.Portal>
  </Dialog.Root>;
}
