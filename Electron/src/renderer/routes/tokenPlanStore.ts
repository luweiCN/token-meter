import { quotaPoolId, type TokenPlan, type TokenPlanEntry, type TokenQuotaPool } from './tokenEstimate.js';

interface TokenPlanCollection {
  plans: TokenPlan[];
  activeId?: string | null;
}

export interface ProviderTokenPlans {
  plans: TokenPlan[];
  activeId: string | null;
}

export type TokenPlanChange =
  | { type: 'select'; id: string | null }
  | { type: 'save'; plan: TokenPlan }
  | { type: 'delete'; id: string };

const providerScope = 'provider';
const storagePrefix = 'tm-token-plans:';

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function isPlanEntry(value: unknown): value is TokenPlanEntry {
  return isRecord(value) && typeof value.modelId === 'string' &&
    (value.mode === 'share' || value.mode === 'tokens') && typeof value.value === 'string' &&
    (value.pool === undefined || value.pool === '' || value.pool === 'gemini' || value.pool === '3p' || value.pool === 'other');
}

function isPlan(value: unknown): value is TokenPlan {
  return isRecord(value) && typeof value.id === 'string' && typeof value.name === 'string' &&
    Array.isArray(value.entries) && value.entries.every(isPlanEntry) &&
    (value.referenceScopes === undefined ||
      (isRecord(value.referenceScopes) && Object.values(value.referenceScopes).every((id) => typeof id === 'string')));
}

function storageKey(provider: string): string {
  return storagePrefix + provider;
}

function readCollections(provider: string): Record<string, TokenPlanCollection | undefined> {
  try {
    const raw: unknown = JSON.parse(localStorage.getItem(storageKey(provider)) ?? '{}');
    if (!isRecord(raw)) return {};
    const entries: Array<[string, TokenPlanCollection]> = [];
    for (const [id, state] of Object.entries(raw)) {
      if (!isRecord(state) || !Array.isArray(state.plans)) continue;
      const activeId = typeof state.activeId === 'string' || state.activeId === null ? state.activeId : undefined;
      entries.push([id, { plans: state.plans.filter(isPlan), activeId }]);
    }
    return Object.fromEntries(entries);
  } catch {
    return {};
  }
}

function originalPool(provider: string, scope: string): TokenQuotaPool {
  if (provider !== 'antigravity' || scope === providerScope) return '';
  try {
    const key: unknown = JSON.parse(scope);
    return Array.isArray(key) && typeof key[1] === 'string' ? quotaPoolId(provider, key[1]) : '';
  } catch {
    return '';
  }
}

function providerPlans(provider: string, collections: ReturnType<typeof readCollections>): ProviderTokenPlans {
  const plans = Object.entries(collections).flatMap(([scope, collection]) => {
    const pool = originalPool(provider, scope);
    return (collection?.plans ?? []).map((plan) => pool ? {
      ...plan, entries: plan.entries.map((entry) => ({ ...entry, pool: entry.pool ?? pool })),
    } : plan);
  });
  const providerId = collections[providerScope]?.activeId;
  const id = providerId === undefined
    ? Object.values(collections).find((state) => state?.plans.some((plan) => plan.id === state.activeId))?.activeId
    : providerId;
  return { plans, activeId: plans.find((plan) => plan.id === id)?.id ?? null };
}

export function readTokenPlans(provider: string): ProviderTokenPlans {
  return providerPlans(provider, readCollections(provider));
}

export function readSavedTokenPlans(): Map<string, ProviderTokenPlans> {
  const plans = new Map<string, ProviderTokenPlans>();
  try {
    for (let index = 0; index < localStorage.length; index++) {
      const key = localStorage.key(index);
      if (!key?.startsWith(storagePrefix)) continue;
      const provider = key.slice(storagePrefix.length);
      plans.set(provider, readTokenPlans(provider));
    }
  } catch {
    return plans;
  }
  return plans;
}

export function updateTokenPlans(provider: string, change: TokenPlanChange): ProviderTokenPlans {
  const collections = readCollections(provider);
  const current = providerPlans(provider, collections);
  let activeId = current.activeId;
  if (change.type === 'select') {
    activeId = change.id;
  } else {
    const id = change.type === 'save' ? change.plan.id : change.id;
    const scope = Object.keys(collections).find((key) => collections[key]?.plans.some((plan) => plan.id === id)) ?? providerScope;
    const collection = collections[scope] ?? { plans: [] };
    const plans = collection.plans.filter((plan) => plan.id !== id);
    if (change.type === 'save') {
      const index = collection.plans.findIndex((plan) => plan.id === id);
      plans.splice(index < 0 ? plans.length : index, 0, change.plan);
      activeId = id;
    } else if (activeId === id) {
      activeId = null;
    }
    collections[scope] = { ...collection, plans };
  }
  collections[providerScope] = { plans: collections[providerScope]?.plans ?? [], activeId };
  localStorage.setItem(storageKey(provider), JSON.stringify(collections));
  return providerPlans(provider, collections);
}
