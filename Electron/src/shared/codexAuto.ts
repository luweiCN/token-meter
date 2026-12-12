import type { ResetScope } from './codexReset.js';

/** Older snapshots may contain these fields. They do not describe the shared policy. */
export interface LegacyResetSnapshot {
  readonly codexResetAutoRedeemEnabled?: boolean;
  readonly codexResetAutoRedeemStatus?: string;
}

export const leadTimes = [5, 10, 15, 30, 60] as const;
export type LeadTime = typeof leadTimes[number];
export type AutoChange = { enabled: boolean; leadMinutes?: never } | { leadMinutes: LeadTime; enabled?: never };

export interface AutoSettings {
  scope: ResetScope;
  accountLabel: string;
  executorName: string;
  localExecutor: boolean;
  enabled: boolean;
  leadMinutes: LeadTime;
  enabledConfirmed: boolean;
  closeRiskComputer?: string;
  leadConfirmed: boolean;
  readAt: number;
  card?: { checkedAt: number; expiresAt?: number };
  checkStatus?: string;
  waitingForExpiry?: boolean;
}

export interface AutoView {
  status: 'ready' | 'uncertain' | 'offline' | 'unavailable' | 'unauthorized' | 'unsupportedSource'
    | 'sourceChanged' | 'needsLogin' | 'conflict';
  settings?: AutoSettings;
  revision?: string;
  pending?: AutoChange;
  rejected?: AutoChange;
  saved?: true;
}

export interface CodexAutoAPI {
  read(): Promise<AutoView>;
  set(revision: string, change: AutoChange): Promise<AutoView>;
}
