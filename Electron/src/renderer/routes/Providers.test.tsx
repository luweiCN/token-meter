// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { useCallback, useState } from 'react';
import { afterAll, afterEach, beforeAll, beforeEach, expect, it, vi } from 'vitest';
import type { ActiveTokenPlan, MenubarWindowOrder, TokenPlanEstimate, TokenPlanPreview, WindowAccount, WindowReport, WindowView } from '../api.js';
import { formatCreditAmount } from '../format.js';
import { ProviderQuotaCard, QuotaBadge } from './ProviderQuotaCard.js';
import { Providers } from './Providers.js';
import { creditSpending, groupQuotas, orderedQuotaWindows, overviewQuotaWindow, quotaProviderCard, quotaSelection } from './quotaData.js';
import { windowForecast } from './quotaForecast.js';
import { quotaPoolId, type TokenQuotaPool } from './tokenEstimate.js';

HTMLElement.prototype.scrollIntoView ??= () => {};
let binaryDir: string;
let binary: string;
beforeAll(() => {
  binaryDir = mkdtempSync(join(tmpdir(), 'tokenmeter-plan-test-'));
  binary = join(binaryDir, process.platform === 'win32' ? 'token-meter.exe' : 'token-meter');
  execFileSync('go', ['build', '-o', binary, '../CLI']);
}, 30_000);
afterAll(() => { if (binaryDir) rmSync(binaryDir, { recursive: true, force: true }); });
beforeEach(() => vi.spyOn(navigator, 'language', 'get').mockReturnValue('en'));
afterEach(() => {
  cleanup();
  for (const id of ['codex', 'antigravity', 'claude-code']) localStorage.removeItem('tm-token-plans:' + id);
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

function previewTokenPlans(requests: TokenPlanPreview[]): TokenPlanEstimate[] {
  return JSON.parse(execFileSync(binary, ['_token-plan-preview'], { input: JSON.stringify(requests), encoding: 'utf8' }));
}

function account(provider: string, windows: WindowView[], fields: Partial<WindowAccount> = {}): WindowAccount {
  return { provider, label: '未指定', devices: [], tokens: 0, costMicros: 0, windows, ...fields };
}

function quota(id: string, label: string, fields: Partial<WindowView> = {}): WindowView {
  return { id, label, tokens: 0, costMicros: 0, ...fields };
}

const gemini = { id: 'gemini-4-neon', label: 'Gemini 4 Neon', usdPerMillion: 4 };
const claude = { id: 'claude-opus-4-6', label: 'Claude Opus 4.6', usdPerMillion: 2 };
const valuation = { step: 5, costMicros: 16_000_000, tokens: 4_000_000, fullCostMicros: 80_000_000, samples: [] };

function mount(groups: WindowAccount[], initialWindow?: string, windowOrder?: MenubarWindowOrder) {
  const active = new Map<string, ActiveTokenPlan>();
  function savedPlan(provider: string, pool: TokenQuotaPool, scope: TokenPlanPreview['scope']) {
    const plan = active.get(provider);
    const entries = plan?.entries.filter((entry) => (entry.pool ?? '') === pool);
    return plan && entries?.length ? { id: plan.id, name: plan.name, ...previewTokenPlans([{ entries, scope }])[0] } : undefined;
  }
  function current(): WindowReport {
    return {
      localDevice: 'local', models: [], accounts: [], groups: groups.map((record) => ({
        ...record, windows: record.windows.map((window) => ({
          ...window, modelPlan: savedPlan(record.provider, quotaPoolId(record.provider, window.id), {
            budgetMicros: window.valuation?.fullCostMicros, models: window.plannerModels ?? [],
          }),
        })),
      })),
    };
  }
  const report = vi.fn(async () => current());
  const saveActiveTokenPlan = vi.fn(async (provider: string, plan: ActiveTokenPlan | null) => {
    if (!plan) return active.delete(provider);
    active.set(provider, plan);
    return true;
  });
  const refresh = vi.fn(async () => {});
  const manage = vi.fn();
  vi.stubGlobal('tokenMeter', {
    windows: { report, refresh, saveActiveTokenPlan, previewTokenPlans: async (requests: TokenPlanPreview[]) => previewTokenPlans(requests) },
  });
  function Harness() {
    const [snapshot, setSnapshot] = useState(current);
    const onReload = useCallback(async () => setSnapshot(await report()), []);
    return <Providers quotas={groupQuotas(snapshot, {})} initialWindow={initialWindow} windowOrder={windowOrder} loading={false} failed={false}
      onReload={onReload} onManageProviders={manage} />;
  }
  render(<Harness />);
  return { saveActiveTokenPlan, refresh, report, manage };
}

it('opens a deep-linked window, compares four rounds, switches windows, and closes on Escape', async () => {
  const user = userEvent.setup();
  const currentAt = '2030-12-06T00:00:00Z';
  const sample = (costMicros: number) => [
    { from: 0, to: 5, costMicros, toAt: currentAt },
    { from: 5, to: 10, costMicros, toAt: currentAt },
    { from: 10, to: 12, costMicros, toAt: currentAt },
  ];
  const initial = quota('codex-secondary', '7d', {
    remainingPercent: 88, valuation,
    basis: {
      current: { readings: [], samples: sample(8_000_000) },
      previous: { readings: [], samples: sample(10_000_000) },
      earlier: [1, 2].map(() => ({ from: currentAt, through: currentAt, samples: sample(10_000_000) })),
    },
  });
  const group = account('codex', [quota('codex-primary', '5h', { remainingPercent: 30 }),
    initial], { devices: [{ id: 'laptop', name: 'MacBook Pro' }] });
  mount([group], quotaSelection(group, initial.id));

  const details = within(screen.getByRole('dialog', { name: /Codex · Window details/ }));
  expect(details.getByText('-20%')).toBeTruthy();
  expect(details.getAllByText('MacBook Pro')).toHaveLength(3);
  const graph = details.getByRole('img', { name: 'API equivalent per 5% used' });
  expect(graph.querySelectorAll('path')).toHaveLength(4);
  const canvas = details.getByRole('group', { name: 'Use arrow keys to inspect usage and cost' });
  fireEvent.keyDown(canvas, { key: 'Home' });
  expect(graph.querySelectorAll('circle')).toHaveLength(4);
  await user.click(details.getByRole('button', { name: 'Previous round' }));
  expect(graph.querySelectorAll('path')).toHaveLength(3);
  await user.click(details.getByRole('tab', { name: '5h (30%)' }));
  expect(details.getAllByText('Collecting samples').length).toBeGreaterThan(0);
  await user.keyboard('{Escape}');
  expect(screen.queryByRole('dialog')).toBeNull();
});

it('only shows the collecting samples badge on cards without a full estimate and keeps the drawer hint', async () => {
  vi.spyOn(navigator, 'language', 'get').mockReturnValue('zh-CN');
  const user = userEvent.setup();
  const samples = [{ from: 0, to: 5, costMicros: 2_000_000 }, { from: 5, to: 10, costMicros: 2_000_000 }];
  const basis = { current: { readings: [], samples }, previous: { readings: [], samples } };
  const group = account('codex', [
    quota('codex-secondary', '7d', { basis, valuation }),
    quota('codex-primary', '5h', { basis, valuation: { step: 5, samples } }),
  ]);
  mount([group]);

  const estimated = screen.getByRole('button', { name: '窗口详情 · 7d' });
  const withoutEstimate = screen.getByRole('button', { name: '窗口详情 · 5h' });
  expect(within(estimated.closest('article')!).getByText(/\$80/)).toBeTruthy();
  expect(within(estimated.closest('article')!).queryByText('样本积累中')).toBeNull();
  expect(within(withoutEstimate.closest('article')!).getByText('样本积累中')).toBeTruthy();

  await user.click(estimated);
  const drawer = within(screen.getByRole('dialog', { name: /Codex.*窗口详情/ }));
  const deviation = drawer.getByText('较均值偏移');
  expect(within(deviation.parentElement!).getByText('样本积累中')).toBeTruthy();
});

it('opens an upcoming reset and leaves supplier management and refresh reachable', async () => {
  const user = userEvent.setup();
  const fixture = account('codex', [quota('codex-primary', '5h', {
    remainingPercent: 19, resetAt: new Date(Date.now() + 3_600_000).toISOString(),
  })]);
  const { manage, refresh, report } = mount([fixture]);
  await user.click(screen.getByRole('button', { name: /Codex.*5h.*19% left/ }));
  expect(screen.getByRole('dialog')).toBeTruthy();
  await user.click(screen.getByRole('button', { name: 'Close' }));
  await user.click(screen.getByRole('button', { name: 'Manage Providers' }));
  expect(manage).toHaveBeenCalledOnce();
  await user.click(screen.getByRole('button', { name: 'Refresh' }));
  await waitFor(() => expect(report).toHaveBeenCalledOnce());
  expect(refresh).toHaveBeenCalledOnce();
});

it('shows account and pool-specific model usage for multiple Antigravity devices without a second report', () => {
  const from = '2030-12-01T00:00:00Z';
  const through = '2030-12-06T00:00:00Z';
  const geminiWindow = quota('gemini-weekly', 'Gemini', {
    resetAt: '2030-12-08T00:00:00Z', readingAt: through,
    recordedUsage: { from, through, partial: true, models: [
      { model: 'gemini-3-pro', tokens: 12_400_000, costMicros: 3_250_000, cacheHitRate: 0.731 },
      { model: 'gemini-3-flash', tokens: 1_000_000, costMicros: 0, unknownCost: 4 },
      { model: 'gemini-3-lite', tokens: 500_000, costMicros: 0, cacheHitRate: 0 },
    ] },
  });
  const work = account('antigravity', [geminiWindow], { label: 'Work', hash: 'work',
    devices: [{ id: 'local', name: 'MacBook Pro' }, { id: 'remote', name: 'Studio' }],
  });
  const personal = account('antigravity', [quota('gemini-weekly', 'Gemini', {
    recordedUsage: { from, through, models: [{ model: 'other-account', tokens: 10, costMicros: 0 }] },
  })], { label: 'Personal', hash: 'personal' });
  const { report } = mount([work, personal], quotaSelection(work, geminiWindow.id));
  const dialog = within(screen.getByRole('dialog', { name: /Work/ }));
  expect(dialog.getByText('Partial data')).toBeTruthy();
  expect(within(dialog.getByRole('row', { name: /gemini-3-pro/ })).getByText('73.1%')).toBeTruthy();
  const flash = within(dialog.getByRole('row', { name: /gemini-3-flash/ }));
  expect(flash.getByText('— †')).toHaveProperty('title', '† 4 unpriced events');
  expect(flash.getByText('—')).toBeTruthy();
  expect(within(dialog.getByRole('row', { name: /gemini-3-lite/ })).getByText('0%')).toBeTruthy();
  expect(dialog.queryByText('other-account')).toBeNull();
  expect(report).not.toHaveBeenCalled();
});

it('shows sampled API cache hit and toggles all sampled models with the keyboard', async () => {
  const user = userEvent.setup();
  const window = quota('weekly', '7d', { valuation: { ...valuation, samples: [
    { from: 0, to: 5, costExcluded: true },
    { from: 5, to: 10, toAt: '2030-12-06T00:00:00Z', costMicros: 8_250_000, cacheHitRate: 0.824, models: [
      { model: 'gemini-3-pro', tokens: 12_400_000, costMicros: 7_000_000, unknownCost: 2, cacheHitRate: 0.88 },
      { model: 'gemini-3-flash', tokens: 2_000_000, costMicros: 1_250_000 },
    ] },
  ] } });
  const group = account('antigravity', [window], { devices: [{ id: 'local', name: 'MacBook Pro' }, { id: 'remote', name: 'Studio' }] });
  mount([group], quotaSelection(group, window.id));
  const dialog = within(screen.getByRole('dialog'));
  expect(dialog.getByText('Model usage is unavailable for this window')).toBeTruthy();
  const [populated, missing] = dialog.getAllByRole('listitem').map((row) => within(row));
  expect(populated.getByText('API cache hit')).toBeTruthy();
  expect(populated.getByText('82.4%')).toBeTruthy();
  expect(populated.getByText('$8.25')).toBeTruthy();
  expect(populated.getByText('Multiple devices')).toHaveProperty('title', 'MacBook Pro · Studio');
  expect(missing.getAllByText('—')).toHaveLength(4);
  expect(missing.queryByRole('button')).toBeNull();
  const toggle = populated.getByRole('button', { name: /Model usage.*gemini-3-pro.*12.4M.*\+1/ });
  expect(toggle.getAttribute('aria-expanded')).toBe('false');
  toggle.focus();
  await user.keyboard('{Enter}');
  expect(toggle.getAttribute('aria-expanded')).toBe('true');
  expect(document.getElementById(toggle.getAttribute('aria-controls')!)?.hidden).toBe(false);
  const [header, pro, flash] = populated.getAllByRole('row');
  expect(within(header).getByRole('columnheader', { name: 'Cache hit' })).toBeTruthy();
  expect(within(pro).getByText('$7.00 †')).toHaveProperty('title', '† 2 unpriced events');
  expect(within(pro).getByText('88%')).toBeTruthy();
  expect(within(flash).getByText('gemini-3-flash')).toBeTruthy();
  expect(within(flash).getByText('—')).toBeTruthy();
  await user.keyboard(' ');
  expect(toggle.getAttribute('aria-expanded')).toBe('false');
  expect(populated.queryByRole('table')).toBeNull();
});

it('drops a superseded anonymous Codex reading without combining account identities', () => {
  const recent = quota('codex-primary', '5h', {
    remainingPercent: 0, resetAt: '2030-12-05T04:55:38Z', readingAt: '2030-11-30T10:17:30Z',
  });
  const old = quota('codex-primary', '5h', {
    remainingPercent: 36, resetAt: '2030-12-05T04:55:37Z', readingAt: '2030-11-29T09:34:33Z',
  });
  const grouped = quotaProviderCard('codex', 'Codex', [
    account('codex', [recent], { label: 'Confirmed', hash: 'login' }), account('codex', [old]),
  ]);
  expect(grouped.primary[0].windows).toEqual([recent]);
  expect(grouped.other).toEqual([]);
});

it('edits Gemini and Claude / GPT together, saves with the real calculator, and updates the monitor', async () => {
  const user = userEvent.setup();
  const { saveActiveTokenPlan } = mount([account('antigravity', [
    quota('gemini-weekly', 'Gemini', { remainingPercent: 20, plannerModels: [gemini], valuation }),
    quota('3p-weekly', 'Claude / GPT', { remainingPercent: 40, plannerModels: [claude], valuation }),
  ])]);
  await user.click(screen.getByRole('tab', { name: 'Token Plans' }));
  await user.click(screen.getByRole('button', { name: 'New Plan' }));
  await user.type(screen.getByRole('textbox', { name: 'Plan name' }), 'Dual pool');
  expect(screen.getByRole('heading', { name: 'Gemini' })).toBeTruthy();
  expect(screen.getByRole('heading', { name: 'Claude / GPT' })).toBeTruthy();
  expect(await screen.findByText('60M')).toBeTruthy();
  const save = screen.getByRole('button', { name: 'Save changes' });
  await waitFor(() => expect((save as HTMLButtonElement).disabled).toBe(false));
  await user.click(save);
  await waitFor(() => expect(saveActiveTokenPlan).toHaveBeenCalledWith('antigravity', expect.objectContaining({
    name: 'Dual pool', entries: [
      expect.objectContaining({ pool: 'gemini', quantity: 10000 }),
      expect.objectContaining({ pool: '3p', quantity: 10000 }),
    ],
  })));
  expect(await screen.findByText('★ Default plan')).toBeTruthy();
  await user.click(screen.getByRole('tab', { name: 'Quotas & Valuation' }));
  expect(await screen.findByText('Est. 4M')).toBeTruthy();
  expect(await screen.findByText('Est. 8M')).toBeTruthy();
});

it('scales the available budget by the actual priced plan mix and keeps unavailable pricing blank', () => {
  const window = quota('codex-primary', '5h', { valuation });
  const fitted = windowForecast(window, {
    budgetMicros: 80_000_000, totalTokens: 20_000_000, totalCostMicros: 40_000_000,
    allocations: [{ modelId: 'x', label: 'X', mode: 'tokens', tokens: 20_000_000, costMicros: 40_000_000 }],
  });
  expect(fitted.tokens).toBe(8_000_000);
  expect(fitted.allocations[0].remaining).toBe(8_000_000);
  expect(windowForecast(window, { allocations: [], error: 'missing rate' })).toMatchObject({ tokens: undefined, available: 16_000_000 });
});

it.each([
  ['zh-CN', 1121, '较近 2 轮 +12.1%', 'ok'],
  ['en', 1121, '+12.1% vs 2-round avg.', 'ok'],
  ['en', 900, '-10% vs 2-round avg.', 'warn'],
  ['zh-CN', 997, '稳定 -0.3%', 'ok'],
] as const)('displays the localized %s comparison for a round cost of %i', (language, cost, text, tone) => {
  vi.spyOn(navigator, 'language', 'get').mockReturnValue(language);
  const samples = (costMicros: number) => [{ from: 0, to: 5, costMicros }, { from: 5, to: 10, costMicros }];
  render(<QuotaBadge window={quota('weekly', '7d', { basis: {
    current: { readings: [], samples: samples(cost) },
    previous: { readings: [], samples: samples(1000) },
    earlier: [{ from: '2030-12-01', through: '2030-12-08', samples: samples(1000) }],
  } })} />);
  expect(screen.getByText(text).getAttribute('data-tone')).toBe(tone);
});

it.each([true, false])('omits zero model estimates and preserves official remaining quota (quick=%s)', (quick) => {
  const window = quota('weekly', '7d', { remainingPercent: 50, valuation });
  const group = account('codex', [window]);
  const plan: TokenPlanEstimate = {
    totalTokens: 4_000_000, totalCostMicros: 16_000_000,
    allocations: [
      { modelId: 'used', label: 'Active model', mode: 'tokens', tokens: 4_000_000, costMicros: 16_000_000 },
      { modelId: 'zero', label: 'Zero model', mode: 'tokens', tokens: 0, costMicros: 0 },
    ],
  };
  const props = { account: group, plan, quick, now: Date.now(), onOpen: vi.fn() };
  const { rerender } = render(<ProviderQuotaCard {...props} window={window} />);
  expect(screen.getByText(/Active model/)).toBeTruthy();
  expect(screen.queryByText('Zero model')).toBeNull();

  rerender(<ProviderQuotaCard {...props} window={{ ...window, remainingPercent: 0, valuation: { ...valuation, costMicros: 0 } }} />);
  expect(screen.getByRole('progressbar', { name: '0% left' })).toBeTruthy();
  expect(screen.queryByText(/Active model|Zero model|Est\. 0$/)).toBeNull();
});

it('selects the current weekly Gemini pool ahead of an exhausted Claude / GPT pool', () => {
  const now = Date.parse('2030-12-01T00:00:00Z');
  const thirdParty = quota('3p-weekly', 'Claude / GPT 7d', { remainingPercent: 0 });
  const short = quota('gemini-5h', 'Gemini 5h', { remainingPercent: 9 });
  const weekly = quota('gemini-weekly', 'Gemini 7d', { remainingPercent: 68 });
  const expired = quota('gemini-weekly', 'Gemini 7d', { ...weekly, resetAt: '2030-11-27T00:00:00Z' });
  expect(overviewQuotaWindow(account('antigravity', [thirdParty, short, weekly]), now)).toBe(weekly);
  expect(overviewQuotaWindow(account('antigravity', [thirdParty, short, expired]), now)).toBe(short);
  expect(overviewQuotaWindow(account('antigravity', [thirdParty, expired]), now)).toBe(expired);
  expect(overviewQuotaWindow(account('antigravity', [thirdParty]), now)).toBe(thirdParty);
  const codexWeekly = quota('codex-secondary', '7d', { remainingPercent: 68 });
  const codexShort = quota('codex-primary', '5h', { remainingPercent: 20 });
  expect(overviewQuotaWindow(account('codex', [codexShort, codexWeekly]), now)).toBe(codexWeekly);
  expect(overviewQuotaWindow(account('codex', [{ ...codexShort, remainingPercent: 19 }, codexWeekly]), now)?.id).toBe(codexShort.id);
});

it('changes the window priority without mixing the two Antigravity pools', () => {
  const group = account('antigravity', [
    quota('3p-5h', 'Claude / GPT'), quota('gemini-5h', 'Gemini'),
    quota('3p-weekly', 'Claude / GPT'), quota('gemini-weekly', 'Gemini'),
  ]);
  expect(orderedQuotaWindows(group, 'longFirst').map(({ id }) => id))
    .toEqual(['gemini-weekly', 'gemini-5h', '3p-weekly', '3p-5h']);
  expect(orderedQuotaWindows(group, 'shortFirst').map(({ id }) => id))
    .toEqual(['gemini-5h', 'gemini-weekly', '3p-5h', '3p-weekly']);
});

it('shows the raw credit balance on hover and enters credit spending only for an active, exhausted primary window', () => {
  const resetAt = new Date(Date.now() + 3_600_000).toISOString();
  const weekly = quota('codex-secondary', '7d', { remainingPercent: 0, resetAt });
  const short = quota('codex-primary', '5h', { remainingPercent: 0, resetAt });
  const balance = { label: 'Credits', amount: '12.3456', isCredit: true, valuation: { step: 5, samples: [], costMicros: 2_000_000, tokens: 300_000 } };
  const group = account('codex', [short, weekly], { balances: [balance] });
  expect(creditSpending(group, short, Date.now())).toBeUndefined();
  expect(creditSpending(group, weekly, Date.parse(resetAt))).toBeUndefined();
  expect(creditSpending({ ...group, balances: [{ ...balance, amount: '0' }] }, weekly, Date.now())).toBeUndefined();
  mount([group]);
  expect(screen.getByText('Using credits')).toBeTruthy();
  expect(screen.getByText('12.35')).toHaveProperty('title', '12.3456');
  expect(screen.getByText(/300K/)).toBeTruthy();
  expect(formatCreditAmount('42.5000')).toBe('42.5');
  expect(formatCreditAmount('0.001')).toBe('<0.01');
});

it.each([
  { order: 'longFirst', expected: ['7d', '5h', '30d', 'Other'] },
  { order: 'shortFirst', expected: ['5h', '7d', '30d', 'Other'] },
] as const)('ranks quota cards and detail tabs in $order order', ({ order, expected }) => {
  const group = account('opencode-go', [
    quota('5h', '5h'), quota('monthly', '30d'), quota('misc', 'Other'), quota('weekly', '7d'),
  ]);
  mount([group], undefined, order);
  const card = screen.getByRole('heading', { name: 'OpenCode Go' }).closest('article')!;
  expect([...card.querySelectorAll('.tm-window-name')].map((node) => node.textContent)).toEqual(expected);
  fireEvent.click(within(card).getByRole('button', { name: 'Window details · 7d' }));
  const sheet = within(screen.getByRole('dialog', { name: /OpenCode Go/ }));
  expect(sheet.getAllByRole('tab').map((node) => node.textContent)).toEqual(expected);
});

it('removes zero and duplicate balances and keeps one zero when it is the only reading', () => {
  const zero = { label: '余额', amount: '0', unit: 'USD' };
  const positive = { ...zero, amount: '42.5' };
  mount([
    account('grok', [quota('weekly', '7d')], { balances: [zero, { ...zero }] }),
    account('codex', [], { balances: [zero, { ...positive }, { ...positive }] }),
    account('opencode-go', [], { balances: [zero, { ...zero }] }),
  ]);
  const grok = within(screen.getByRole('heading', { name: 'Grok Build' }).closest('article')!);
  expect(grok.queryByText('0 USD')).toBeNull();
  fireEvent.click(grok.getByRole('button', { name: 'Window details · 7d' }));
  expect(within(screen.getByRole('dialog')).queryByText('0 USD')).toBeNull();
  fireEvent.click(screen.getByRole('button', { name: 'Close' }));
  const codex = within(screen.getByRole('heading', { name: 'Codex' }).closest('article')!);
  expect(codex.getByText('42.5 USD')).toBeTruthy();
  expect(codex.queryByText('0 USD')).toBeNull();
  const empty = within(screen.getByRole('heading', { name: 'OpenCode Go' }).closest('article')!);
  expect(empty.getByText('0 USD')).toBeTruthy();
});
