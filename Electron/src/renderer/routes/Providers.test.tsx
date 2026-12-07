// @vitest-environment jsdom

import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterAll, afterEach, beforeAll, expect, it, vi } from 'vitest';

import type { ActiveTokenPlan, TokenPlanEstimate, TokenPlanPreview, WindowAccount, WindowProviderPlan, WindowReport, WindowView } from '../api.js';
import { setMoneyDisplay } from '../format.js';
import { Providers } from './Providers.js';
import { quotaPoolId, type TokenQuotaPool } from './tokenEstimate.js';

// Radix positions the focused option in the list on open.
HTMLElement.prototype.scrollIntoView ??= () => {};

let binaryDir: string;
let binary: string;
beforeAll(() => {
  binaryDir = mkdtempSync(join(tmpdir(), 'tokenmeter-plan-test-'));
  binary = join(binaryDir, process.platform === 'win32' ? 'token-meter.exe' : 'token-meter');
  execFileSync('go', ['build', '-o', binary, '../CLI']);
}, 30_000);
afterAll(() => { if (binaryDir) rmSync(binaryDir, { recursive: true, force: true }); });

function previewTokenPlans(requests: TokenPlanPreview[]): TokenPlanEstimate[] {
  return JSON.parse(execFileSync(binary, ['_token-plan-preview'], { input: JSON.stringify(requests), encoding: 'utf8' }));
}

afterEach(() => {
  setMoneyDisplay('usd', 6.76);
  localStorage.removeItem('tm-token-plans:codex');
  localStorage.removeItem('tm-token-plans:antigravity');
  localStorage.removeItem('tm-token-plans:claude-code');
  vi.unstubAllGlobals();
});

function account(provider: string, windows: WindowView[], fields: Partial<WindowAccount> = {}): WindowAccount {
  return { provider, label: '未指定', devices: [], tokens: 0, costMicros: 0, windows, ...fields };
}

function quota(id: string, label: string, details: Partial<WindowView> = {}): WindowView {
  return { id, label, tokens: 0, costMicros: 0, ...details };
}

function mount(groups: WindowAccount[], providerPlans: WindowProviderPlan[] = []) {
  const active = new Map<string, ActiveTokenPlan>();
  function savedPlan(provider: string, pool: TokenQuotaPool, scope: TokenPlanPreview['scope']) {
    const plan = active.get(provider);
    const entries = plan?.entries.filter((entry) => (entry.pool ?? '') === pool);
    return plan && entries?.length ? { id: plan.id, name: plan.name, ...previewTokenPlans([{ entries, scope }])[0] } : undefined;
  }
  const loadReport = vi.fn(async (): Promise<WindowReport> => ({
    localDevice: 'local', models: [], accounts: [], groups: groups.map((record) => ({
      ...record,
      windows: record.windows.map((window) => ({
        ...window, modelPlan: savedPlan(record.provider, quotaPoolId(record.provider, window.id), {
          budgetMicros: window.valuation?.fullCostMicros, models: window.plannerModels ?? [],
        }),
      })),
      balances: record.balances?.map((balance) => ({
        ...balance, modelPlan: savedPlan(record.provider, '', {
          budgetMicros: balance.valuation?.costMicros, models: balance.plannerModels ?? [],
        }),
      })),
    })),
    providerPlans: providerPlans.map((plan) => ({
      ...plan, modelPlan: savedPlan(plan.provider, '', { models: plan.models }),
    })),
  }));
  const savePreferences = vi.fn(async () => ({ deviceAccounts: {}, creditUsdPerPoint: {} }));
  const saveActiveTokenPlan = vi.fn(async (provider: string, plan: ActiveTokenPlan | null) => {
    if (!plan) return active.delete(provider);
    active.set(provider, plan);
    return true;
  });
  vi.stubGlobal('tokenMeter', {
    windows: { report: loadReport, savePreferences, saveActiveTokenPlan, previewTokenPlans: async (requests: TokenPlanPreview[]) => previewTokenPlans(requests) }
  });
  const { unmount } = render(<Providers />);
  return { loadReport, savePreferences, saveActiveTokenPlan, unmount };
}

async function choose(user: ReturnType<typeof userEvent.setup>, parent: ReturnType<typeof within>, field: string, option: string) {
  const select = parent.getByRole('combobox', { name: field });
  select.focus();
  await user.keyboard('{Enter}');
  await user.click(screen.getByRole('option', { name: option }));
}

async function addPlan(user: ReturnType<typeof userEvent.setup>, provider: string) {
  await user.click(screen.getByRole('button', { name: '添加 Token 方案' }));
  const picker = within(screen.getByRole('dialog', { name: '选择供应商' }));
  expect(picker.queryByRole('combobox', { name: '模型' })).toBeNull();
  await user.click(picker.getByRole('button', { name: provider }));
  return within(screen.getByRole('dialog', { name: `${provider} · 添加 Token 方案` }));
}

it('keeps the official reading outside and shows the whole-window estimate alongside the evidence', async () => {
  const user = userEvent.setup();
  mount([
    account('codex', [quota('codex-primary', '7d', {
      officialUsed: 100, worthMedianMicros: 736_318_304, worthSpent: true, incomplete: true,
      valuation: {
        step: 5, costMicros: 0, tokens: 0, fullCostMicros: 1_291_600_000, fullTokens: 8_140_000_000,
        stepCostMicros: 64_580_000, stepTokens: 407_000_000,
        samples: [
          { from: 85, to: 90, costMicros: 66_000_000, tokens: 407_000_000 },
          { from: 90, to: 95, costMicros: 64_580_000, tokens: 424_000_000 },
          { from: 95, to: 100, costMicros: 64_160_000, tokens: 405_000_000 }
        ]
      }
    })], { label: 'person@example.com', hash: 'login' }),
    account('codex', [quota('codex-primary', '7d', { officialUsed: 64, observedSpan: 0, incomplete: true })])
  ]);

  const codex = await screen.findByRole('article', { name: 'Codex' });
  expect(screen.getByRole('heading', { name: '额度' })).toBeTruthy();
  expect(within(codex).getByText('0%')).toBeTruthy();
  expect(within(codex).queryByText('整窗估算')).toBeNull();
  expect(within(codex).queryByText('约 $1,292')).toBeNull();
  expect(within(codex).queryByText('当前可用')).toBeNull();
  expect(screen.queryByRole('table')).toBeNull();
  expect(codex.textContent).not.toMatch(/用满时记录|736\.32|官方剩余|套餐额度已用完/);

  const pending = within(codex).getByText('未归属的设备读数', { selector: 'summary' });
  expect(pending.closest('details')?.open).toBe(false);
  await user.click(pending);
  expect(within(codex).getByText('36%')).toBeTruthy();
  expect(within(codex).queryByText('API 等值')).toBeNull();
  expect(within(codex).queryByText('85% → 90%')).toBeNull();

  const trigger = within(codex).getByRole('button', { name: '查看 Codex · 7 天 的额度预估' });
  await user.click(trigger);
  const evidence = screen.getByRole('dialog', { name: 'Codex · 7 天 · 额度预估' });
  expect(within(evidence).queryByRole('combobox', { name: 'Token 方案' })).toBeNull();
  expect(within(evidence).queryByRole('region', { name: '模型方案' })).toBeNull();
  expect(within(evidence).getByText('整窗估算')).toBeTruthy();
  expect(within(evidence).getByText('约 $1,292')).toBeTruthy();
  expect(within(evidence).queryByText('当前可用')).toBeNull();
  expect(within(evidence).getByText(/整窗乘 20/)).toBeTruthy();
  expect(within(evidence).getByText('85% → 90%')).toBeTruthy();
  expect(within(evidence).getByText('$66.00')).toBeTruthy();
  await user.keyboard('{Escape}');
  expect(screen.queryByRole('dialog')).toBeNull();
  await waitFor(() => expect(document.activeElement).toBe(trigger));
});

it('hides a superseded Codex quota reading without removing its device from management', async () => {
  const user = userEvent.setup();
  mount([
    account('codex', [quota('codex-primary', '7d', {
      remainingPercent: 0, resetAt: '2030-12-05T04:55:38Z', readingAt: '2030-11-30T10:17:30Z'
    })], { label: 'person@example.com', hash: 'login' }),
    account('codex', [quota('codex-primary', '7d', {
      remainingPercent: 36, resetAt: '2030-12-05T04:55:37Z', readingAt: '2030-11-29T09:34:33Z'
    })], { devices: [{ id: 'laptop', name: 'MacBook Pro' }] })
  ]);
  const codex = await screen.findByRole('article', { name: 'Codex' });
  expect(within(codex).getByText('0%')).toBeTruthy();
  expect(within(codex).queryByText('未归属的设备读数')).toBeNull();
  expect(within(codex).queryByText('36%')).toBeNull();

  await user.click(screen.getByRole('button', { name: '管理供应商' }));
  const manager = screen.getByRole('dialog', { name: '管理供应商' });
  await user.click(within(manager).getByRole('button', { name: '选择 Codex' }));
  expect(within(manager).getByRole('textbox', { name: 'MacBook Pro 的登录账号' })).toBeTruthy();
});

it('shows USD beside CNY on the card, estimate, and evidence, including credits', async () => {
  const user = userEvent.setup();
  setMoneyDisplay('cny', 7);
  mount([account('grok', [quota('grok-7d', '7d', {
    remainingPercent: 25,
    valuation: {
      step: 5, costMicros: 12_500_000, fullCostMicros: 50_000_000, stepCostMicros: 2_500_000,
      samples: [{ from: 70, to: 75, costMicros: 2_500_000 }]
    }
  })], {
    balances: [{ label: '积分', amount: '100', unit: 'Credits', isCredit: true,
      valuation: { step: 10, costMicros: 25_000_000, samples: [] } }]
  })]);
  const grok = await screen.findByRole('article', { name: 'Grok Build' });
  expect(within(grok).getByText('约 ¥88').textContent).toContain('($13)');
  expect(within(grok).getByText('约 ¥175').textContent).toContain('($25)');
  expect(within(grok).queryByText('约 ¥350')).toBeNull();
  await user.click(within(grok).getByRole('button', { name: /7 天 的额度预估/ }));
  const evidence = within(screen.getByRole('dialog'));
  expect(evidence.getByText('约 ¥88').textContent).toContain('($13)');
  expect(evidence.getByText('约 ¥350').textContent).toContain('($50)');
  expect(evidence.getAllByText('($2.50)')).toHaveLength(2);
  expect(evidence.getAllByText('¥17.50')).toHaveLength(2);
  await user.keyboard('{Escape}');
  await user.click(within(grok).getByRole('button', { name: /积分 的额度预估/ }));
  expect(within(screen.getByRole('dialog')).getByText('约 ¥175').textContent).toContain('($25)');
});

it('shows separate AGY budgets and saves both pools in one plan', async () => {
  const user = userEvent.setup();
  const geminiModels = [{ id: 'gemini-4-neon', label: 'Gemini 4 Neon', usdPerMillion: 4 }];
  const { saveActiveTokenPlan } = mount([account('antigravity', [
    quota('3p-5h', 'Claude/GPT 5 小时', { remainingPercent: 100, observedSpan: 0, plannerModels: [
      { id: 'claude-opus-5-5', label: 'Claude Opus 5.5', unavailable: 'usage' },
    ] }),
    quota('3p-weekly', 'Claude/GPT 每周', { remainingPercent: 95, observedSpan: 5, plannerModels: [
      { id: 'claude-opus-5-5', label: 'Claude Opus 5.5', unavailable: 'usage' },
    ] }),
    quota('gemini-5h', 'Antigravity 5 小时', { remainingPercent: 92.587, observedSpan: 4.6, plannerModels: geminiModels }),
    quota('gemini-weekly', 'Gemini 每周', {
      remainingPercent: 20,
      plannerModels: geminiModels,
      valuation: {
        step: 5, costMicros: 16_000_000, tokens: 56_000_000,
        fullCostMicros: 80_000_000, fullTokens: 280_000_000,
        samples: Array.from({ length: 8 }, (_, index) => ({
          from: 75 - 5 * index, to: 80 - 5 * index, costMicros: 4_000_000, tokens: 14_000_000
        }))
      }
    })
  ])]);

  const agy = await screen.findByRole('article', { name: 'AGY' });
  expect(within(agy).getByRole('heading', { name: 'Gemini' })).toBeTruthy();
  expect(within(agy).getByRole('heading', { name: 'Claude / GPT' })).toBeTruthy();
  expect(within(agy).getByText('92.59%')).toBeTruthy();
  expect(within(agy).getByText('100%')).toBeTruthy();
  await user.click(within(agy).getByRole('button', { name: /Gemini · 每周/ }));
  const evidence = within(screen.getByRole('dialog'));
  expect(evidence.getByText('约 $16')).toBeTruthy();
  expect(evidence.getByText('56.00M')).toBeTruthy();
  expect(evidence.getByText('约 $80')).toBeTruthy();
  expect(evidence.getByText('75% → 80%')).toBeTruthy();
  expect(evidence.getAllByRole('listitem')).toHaveLength(5);
  await user.click(evidence.getByRole('button', { name: '下一页' }));
  expect(evidence.queryByText('75% → 80%')).toBeNull();
  expect(evidence.getAllByRole('listitem')).toHaveLength(3);
  await user.keyboard('{Escape}');

  expect(within(agy).queryByRole('button', { name: '添加 Token 方案' })).toBeNull();
  const editor = await addPlan(user, 'AGY');
  const gemini = within(editor.getByRole('region', { name: 'Gemini' }));
  const thirdParty = within(editor.getByRole('region', { name: 'Claude / GPT' }));
  await user.click(gemini.getByRole('button', { name: '添加模型' }));
  await choose(user, thirdParty, '试算额度', 'Claude / GPT · 每周');
  await user.click(thirdParty.getByRole('button', { name: '添加模型' }));
  expect(gemini.getByRole('combobox', { name: '模型' }).textContent).toBe('Gemini 4 Neon');
  expect(thirdParty.getByRole('combobox', { name: '模型' }).textContent).toBe('Claude Opus 5.5');
  const modelPicker = thirdParty.getByRole('combobox', { name: '模型' });
  modelPicker.focus();
  await user.keyboard('{Enter}');
  expect(screen.queryByRole('option', { name: 'Gemini 4 Neon' })).toBeNull();
  await user.keyboard('{Escape}');
  await choose(user, thirdParty, '分配方式', '预算比例');
  await choose(user, gemini, '试算额度', 'Gemini · 5 小时');
  expect(thirdParty.getByRole('combobox', { name: '试算额度' }).textContent).toBe('Claude / GPT · 每周');
  expect(await thirdParty.findByText('暂无用量比例')).toBeTruthy();
  expect(thirdParty.getByText(/参考额度还没有金额预估/)).toBeTruthy();
  expect(editor.queryByText('暂无可分配的 API 预算')).toBeNull();
  await user.click(editor.getByRole('button', { name: '保存并应用' }));
  await waitFor(() => expect(saveActiveTokenPlan).toHaveBeenLastCalledWith('antigravity', expect.objectContaining({
    entries: [
      { pool: 'gemini', modelId: 'gemini-4-neon', mode: 'share', quantity: 10_000 },
      { pool: '3p', modelId: 'claude-opus-5-5', mode: 'share', quantity: 10_000 },
    ],
  })));
  await user.click(within(agy).getByRole('button', { name: /Gemini · 每周/ }));
  await user.click(within(screen.getByRole('dialog')).getByRole('button', { name: '编辑当前 Token 方案' }));
  const reopened = within(screen.getByRole('dialog'));
  const savedGemini = within(reopened.getByRole('region', { name: 'Gemini' }));
  const savedThirdParty = within(reopened.getByRole('region', { name: 'Claude / GPT' }));
  expect(savedGemini.getByRole('combobox', { name: '试算额度' }).textContent).toBe('Gemini · 5 小时');
  expect(savedGemini.getByRole('combobox', { name: '模型' }).textContent).toBe('Gemini 4 Neon');
  expect(savedThirdParty.getByRole('combobox', { name: '模型' }).textContent).toBe('Claude Opus 5.5');
});

it('saves a Claude model plan and shows its API estimate without a quota reading', async () => {
  const user = userEvent.setup();
  const model = {
    id: 'claude-sonnet-5-5', label: 'Claude Sonnet 5.5', usdPerMillion: 3.2,
    apiPrice: { model: 'claude-sonnet-5-5', inputPerMTok: 2, outputPerMTok: 10, cacheReadPerMTok: 0.2, cacheWritePerMTok: 2.5 },
    promptCache: { medianHitRate: 0.9, days: 19 },
  };
  const { saveActiveTokenPlan } = mount([], [{ provider: 'claude-code', models: [model] }]);
  expect(await screen.findByText('暂无额度记录')).toBeTruthy();
  expect(screen.queryByRole('article', { name: 'Claude Code' })).toBeNull();
  const editor = await addPlan(user, 'Claude Code');
  expect(editor.queryByRole('combobox', { name: '试算额度' })).toBeNull();
  await user.type(editor.getByRole('textbox', { name: 'Token 数量（百万）' }), '1');
  const prices = within(editor.getByRole('region', { name: 'API 单价' }));
  expect(prices.getByText('US$2')).toBeTruthy();
  expect(prices.getByText('US$10')).toBeTruthy();
  expect(prices.getByText('US$0.2')).toBeTruthy();
  expect(prices.getByText('US$2.5')).toBeTruthy();
  expect(editor.getByText('估算单价')).toBeTruthy();
  expect(editor.getByText('US$3.2')).toBeTruthy();
  expect(editor.getByText(/19 天中位数/)).toBeTruthy();
  const save = editor.getByRole('button', { name: '保存并应用' });
  await waitFor(() => expect(save.hasAttribute('disabled')).toBe(false));
  await user.click(save);
  const claude = await screen.findByRole('article', { name: 'Claude Code' });
  expect(within(claude).queryByText('Claude Sonnet 5.5')).toBeNull();
  await user.click(await within(claude).findByRole('button', { name: '查看 Claude Code 的方案预估' }));
  const summary = within(await screen.findByRole('region', { name: '模型方案' }));
  expect(summary.getByText('Claude Sonnet 5.5')).toBeTruthy();
  expect(summary.getByText('预计费用 $3.20')).toBeTruthy();
  expect(summary.getByText(/19 天中位数/)).toBeTruthy();
  await user.click(screen.getByRole('button', { name: '编辑当前 Token 方案' }));
  await user.click(screen.getByRole('button', { name: '删除方案' }));
  await user.click(screen.getByRole('button', { name: '确认删除' }));
  await waitFor(() => expect(saveActiveTokenPlan).toHaveBeenLastCalledWith('claude-code', null));
  expect(screen.queryByRole('article', { name: 'Claude Code' })).toBeNull();
  expect(screen.queryByRole('dialog')).toBeNull();
});

it('values credits in their native units, omits zero assets, and keeps account management reachable', async () => {
  const user = userEvent.setup();
  const { savePreferences } = mount([account('codex', [], {
    devices: [{ id: 'machine-a', name: 'Mac Studio' }],
    balances: [{
      label: '余额', amount: '17595.84', isCredit: true,
      valuation: {
        step: 100, costMicros: 1_759_584_000, tokens: 100_000_000,
        samples: [
          { from: 17700, to: 17600, costMicros: 10_000_000, tokens: 600_000 },
          { from: 17600, to: 17500, costMicros: 80_000_000, tokens: 600_000, costExcluded: true }
        ]
      }
    }]
  }), account('grok', [quota('grok-7d', '7d', { remainingPercent: 39 })], {
    balances: [
      { label: '账户资金 按量花费', amount: '0.00', unit: 'USD' },
      { label: '账户资金 预付余额', amount: '0', unit: 'USD' }
    ]
  })]);
  const codex = await screen.findByRole('article', { name: 'Codex' });
  expect(within(codex).getByText('17,595.84 Credits')).toBeTruthy();
  expect(within(codex).getByText('约 $1,760')).toBeTruthy();
  expect(screen.queryByText(/账户资金/)).toBeNull();
  await user.click(within(codex).getByRole('button', { name: /积分 的额度预估/ }));
  const evidence = screen.getByRole('dialog', { name: 'Codex · 积分 · 额度预估' });
  expect(within(evidence).getByText('约 $1,760')).toBeTruthy();
  expect(within(evidence).getByText('100.00M')).toBeTruthy();
  expect(within(evidence).getByText('每段 100 Credits')).toBeTruthy();
  expect(within(evidence).getByText('未计入')).toBeTruthy();
  await user.keyboard('{Escape}');

  await user.click(screen.getByRole('button', { name: '管理供应商' }));
  const manager = screen.getByRole('dialog', { name: '管理供应商' });
  await user.click(within(manager).getByRole('button', { name: '选择 Codex' }));
  const field = within(manager).getByRole('textbox', { name: 'Mac Studio 的登录账号' });
  await user.type(field, '家里');
  await user.tab();
  await waitFor(() => expect(savePreferences).toHaveBeenCalledWith({
    deviceAccount: { provider: 'codex', device: 'machine-a', account: '家里' }
  }));
  expect(await within(manager).findByText('已保存')).toBeTruthy();
});

it('switches plans for every window and credits and assigns the actual remainder after fixed targets', async () => {
  const user = userEvent.setup();
  const plannerModels = [
    { id: 'sol', label: 'GPT-6.2-Sol', usdPerMillion: 0.05, cacheReadShare: 0.8, promptCache: { medianHitRate: 0.9, days: 12 } },
    { id: 'astra', label: 'GPT-6.2-Astra', usdPerMillion: 0.025 },
    { id: 'gpt-6.1', label: 'GPT-6.1', usdPerMillion: 0.5 },
  ];
  const oldKey = JSON.stringify(['login:login', 'codex-primary']);
  const legacy = JSON.stringify({ [oldKey]: { activeId: 'prior-plan', plans: [{
    id: 'prior-plan', name: '已有方案', entries: [{ mode: 'tokens', modelId: 'sol', value: '3000000000' }],
  }] } });
  localStorage.setItem('tm-token-plans:codex', legacy);
  const { unmount } = mount([account('codex', [
    quota('codex-primary', '7d', {
      remainingPercent: 10, plannerModels,
      valuation: { step: 5, costMicros: 1_000_000_000, tokens: 700_000_000, fullCostMicros: 10_000_000_000, fullTokens: 7_000_000_000, samples: [] },
    }),
    quota('codex-secondary', '5h', {
      remainingPercent: 50, plannerModels,
      valuation: { step: 5, fullCostMicros: 5_000_000_000, samples: [] },
    }),
  ], { label: 'person@example.com', hash: 'login', balances: [{
    label: '余额', amount: '2000', isCredit: true, plannerModels,
    valuation: { step: 5, costMicros: 2_000_000_000, samples: [] },
  }] })]);

  const card = within(await screen.findByRole('article', { name: 'Codex' }));
  expect(card.getByText('约 $1,000')).toBeTruthy();
  expect(card.queryByText('约 $5,000')).toBeNull();

  async function openEstimate(windowLabel: string) {
    const provider = await screen.findByRole('article', { name: 'Codex' });
    const window = within(provider).getByRole('region', { name: windowLabel });
    await user.click(within(window).getByRole('button', { name: /额度预估/ }));
    return within(screen.getByRole('dialog'));
  }
  for (const window of ['7 天', '5 小时', '积分']) {
    const estimate = await openEstimate(window);
    expect(await estimate.findByText('目标 3.00B Token')).toBeTruthy();
    expect(estimate.getByText('90%')).toBeTruthy();
    await user.keyboard('{Escape}');
  }
  expect(localStorage.getItem('tm-token-plans:codex')).toBe(legacy);
  await user.click((await openEstimate('7 天')).getByRole('button', { name: '编辑当前 Token 方案' }));
  const editor = within(screen.getByRole('dialog'));
  expect(editor.getByRole('textbox', { name: 'Token 数量（百万）' })).toHaveProperty('value', '3000');
  expect(editor.getByText('90%')).toBeTruthy();
  expect(editor.getByText('· 12 天中位数')).toBeTruthy();
  await user.keyboard('{Escape}');

  let dialog = await addPlan(user, 'Codex');
  const name = dialog.getByRole('textbox', { name: '方案名称' });
  await user.clear(name);
  await user.type(name, '各半预算');
  const percent = dialog.getByRole('textbox', { name: '比例 %' });
  await user.clear(percent);
  await user.type(percent, '50');
  expect(dialog.getByRole('button', { name: '保存并应用' }).hasAttribute('disabled')).toBe(true);
  await user.click(dialog.getByRole('button', { name: '添加模型' }));
  let save = dialog.getByRole('button', { name: '保存并应用' });
  await waitFor(() => expect(save.hasAttribute('disabled')).toBe(false));
  await user.click(save);
  expect(screen.queryByRole('dialog')).toBeNull();
  const week = await openEstimate('7 天');
  expect(week.getByRole('combobox', { name: 'Token 方案' }).textContent).toBe('各半预算');
  expect(await week.findByText('100.00B Token')).toBeTruthy();
  expect(week.getByText('200.00B Token')).toBeTruthy();
  expect(week.getByText('整窗估算').closest('dl')?.textContent).toContain('300.00B Token');
  expect(week.getByText('30.00B')).toBeTruthy();
  expect(week.queryByText('700.00M')).toBeNull();
  expect(screen.queryByText('7.00B')).toBeNull();
  await user.keyboard('{Escape}');

  dialog = await addPlan(user, 'Codex');
  const secondName = dialog.getByRole('textbox', { name: '方案名称' });
  await user.clear(secondName);
  await user.type(secondName, '固定用量');
  await choose(user, dialog, '分配方式', '固定 Token');
  const first = dialog.getByRole('textbox', { name: 'Token 数量（百万）' });
  await user.type(first, '70B');
  await user.click(dialog.getByRole('button', { name: '添加模型' }));
  expect(first).toHaveProperty('value', '70000');
  const second = within(dialog.getByRole('region', { name: '模型 2' }));
  await choose(user, second, '分配方式', '固定 Token');
  await user.type(second.getByRole('textbox', { name: 'Token 数量（百万）' }), '20000');
  await user.click(dialog.getByRole('button', { name: '添加模型' }));
  await waitFor(() => expect(dialog.getByRole('textbox', { name: '自动分配占比' })).toHaveProperty('value', '60'));
  await choose(user, dialog, '试算额度', '5 小时');
  await waitFor(() => expect(dialog.getByRole('textbox', { name: '自动分配占比' })).toHaveProperty('value', '20'));
  save = dialog.getByRole('button', { name: '保存并应用' });
  await user.click(save);
  expect(await (await openEstimate('7 天')).findByText('12.00B Token')).toBeTruthy();
  await user.keyboard('{Escape}');
  expect((await openEstimate('5 小时')).getByText('2.00B Token')).toBeTruthy();
  await user.keyboard('{Escape}');
  const credits = await openEstimate('积分');
  expect(credits.getByText('超出参考额度')).toBeTruthy();
  await choose(user, credits, 'Token 方案', '各半预算');
  expect(await credits.findByText('20.00B Token')).toBeTruthy();
  expect(credits.getByText('40.00B Token')).toBeTruthy();
  expect(credits.queryByText('超出参考额度')).toBeNull();
  await user.keyboard('{Escape}');
  expect(card.getByText('约 $1,000')).toBeTruthy();
  unmount();
  render(<Providers />);
  const reopened = await openEstimate('7 天');
  expect(reopened.getByRole('combobox', { name: 'Token 方案' }).textContent).toBe('各半预算');
  await choose(user, reopened, 'Token 方案', '未应用方案');
  expect(await reopened.findByText('700.00M')).toBeTruthy();
  expect(reopened.queryByRole('region', { name: '模型方案' })).toBeNull();
  expect(reopened.getByText('约 $1,000')).toBeTruthy();
  await user.keyboard('{Escape}');
  expect(within(screen.getByRole('article', { name: 'Codex' })).getByText('约 $1,000')).toBeTruthy();
});

it('supports manual refresh, empty-state setup shortcut, pending sample copy, and plan cancel', async () => {
  const user = userEvent.setup();
  const { loadReport } = mount([]);
  expect(await screen.findByText('暂无额度记录')).toBeTruthy();
  expect(loadReport).toHaveBeenCalledTimes(1);

  await user.click(screen.getByRole('button', { name: '刷新' }));
  await waitFor(() => expect(loadReport).toHaveBeenCalledTimes(2));

  await user.click(screen.getByRole('button', { name: '配置供应商' }));
  expect(screen.getByRole('dialog', { name: '管理供应商' })).toBeTruthy();
  await user.keyboard('{Escape}');
  expect(screen.queryByRole('dialog')).toBeNull();
});

it('shows pending sample guidance and cancels token plan edits without saving', async () => {
  const user = userEvent.setup();
  mount([account('codex', [
    quota('codex-primary', '7d', {
      remainingPercent: 88,
      plannerModels: [{ id: 'gpt-5', label: 'GPT-5', usdPerMillion: 1 }],
    })
  ])]);

  const codex = await screen.findByRole('article', { name: 'Codex' });
  expect(within(codex).getByText('等待用量样本')).toBeTruthy();

  const dialog = await addPlan(user, 'Codex');
  await user.click(dialog.getByRole('button', { name: '取消' }));
  expect(screen.queryByRole('dialog')).toBeNull();
  expect(localStorage.getItem('tm-token-plans:codex')).toBeNull();
});

it('compares four cycles by the API value of complete segments and lets older lines be hidden', async () => {
  const user = userEvent.setup();
  const previousAt = '2026-12-01T00:00:00Z';
  const currentAt = '2026-12-06T00:00:00Z';
  mount([account('codex', [quota('codex-primary', '7d', {
    remainingPercent: 88,
    basis: {
      current: {
        readings: [{ at: currentAt, remainingPercent: 88 }],
        samples: [
          { from: 0, to: 5, costMicros: 70_890_000, tokens: 166_000_000 },
          { from: 5, to: 10, costMicros: 85_190_000, tokens: 203_000_000 },
          { from: 10, to: 12, costMicros: 50_000_000 },
        ],
      },
      previous: {
        readings: [{ at: previousAt, remainingPercent: 70 }],
        samples: Array.from({ length: 6 }, (_, index) => ({
          from: 0.4 + index * 5,
          to: 0.4 + (index + 1) * 5,
          costMicros: index === 2 || index === 4 ? undefined : 91_440_000,
        })),
      },
      earlier: [110_000_000, 141_000_000].map((costMicros, index) => ({
        from: `2026-11-${26 - index * 5}T00:00:00Z`,
        through: `2026-11-${30 - index * 5}T00:00:00Z`,
        samples: [{ from: 0, to: 5, costMicros }, { from: 5, to: 10, costMicros }],
      })),
    },
  })])]);

  const trigger = await screen.findByRole('button', { name: '查看 Codex · 7 天 的额度预估' });
  await user.click(trigger);
  const evidence = within(screen.getByRole('dialog', { name: 'Codex · 7 天 · 额度预估' }));
  const graph = evidence.getByRole('img', { name: '每消耗 5 个百分点的 API 等值费用' });
  const current = graph.querySelectorAll('[data-cycle="current"] path');
  expect(current).toHaveLength(1);
  expect(current[0].getAttribute('d')?.match(/ C /g)).toHaveLength(1);
  const previous = [...graph.querySelectorAll('[data-cycle="previous"] path')];
  expect(previous).toHaveLength(3);
  expect(previous.filter(path => path.getAttribute('d')?.includes(' H '))).toHaveLength(2);
  expect(graph.querySelector('circle')).toBeNull();
  expect(graph.querySelector('[data-cycle="earlier-3"] path')).toBeTruthy();
  const twoAgo = evidence.getByRole('button', { name: '2 轮前' });
  expect(twoAgo.getAttribute('aria-pressed')).toBe('true');
  expect(graph.querySelector('[data-cycle="earlier-2"] path')).toBeTruthy();
  await user.click(twoAgo);
  expect(twoAgo.getAttribute('aria-pressed')).toBe('false');
  expect(graph.querySelector('[data-cycle="earlier-2"] path')).toBeNull();
  expect(within(evidence.getByRole('region', { name: '本窗口' })).getAllByRole('listitem')).toHaveLength(3);
  expect(within(evidence.getByRole('region', { name: '上个窗口' })).getAllByRole('listitem')).toHaveLength(6);
  expect(evidence.queryByRole('slider')).toBeNull();
  expect(evidence.queryByRole('tooltip')).toBeNull();

  graph.getBoundingClientRect = () => new DOMRect(0, 0, 600, 156);
  fireEvent(graph, new MouseEvent('pointermove', { bubbles: true, clientX: 24 }));
  const tooltip = within(evidence.getByRole('tooltip'));
  expect(tooltip.getByText('US$70.89')).toBeTruthy();
  expect(tooltip.getByText('US$91.44')).toBeTruthy();
  expect(tooltip.getByText('166.00M Token')).toBeTruthy();
  expect(tooltip.getByText('US$141.00')).toBeTruthy();
  expect(tooltip.queryByText('US$110.00')).toBeNull();

  evidence.getByRole('group', { name: '用方向键查看额度区间和费用' }).focus();
  await user.keyboard('{End}');
  expect(within(evidence.getByRole('tooltip')).getByText('上个窗口')).toBeTruthy();
  expect(within(evidence.getByRole('tooltip')).queryByText('本窗口')).toBeNull();
});

it('runs windows.refresh on manual refresh and ignores out-of-order stale report responses', async () => {
  const user = userEvent.setup();
  let resolveFirst!: (value: WindowReport) => void;
  const firstPending = new Promise<WindowReport>((resolve) => { resolveFirst = resolve; });
  const freshReport: WindowReport = {
    localDevice: 'local', models: [], accounts: [],
    groups: [account('codex', [quota('codex-primary', '7d', { remainingPercent: 80 })], { label: 'fresh@example.com', hash: 'h1' })]
  };
  const staleReport: WindowReport = {
    localDevice: 'local', models: [], accounts: [],
    groups: [account('codex', [quota('codex-primary', '7d', { remainingPercent: 10 })], { label: 'stale@example.com', hash: 'h1' })]
  };
  const refreshQuota = vi.fn(async () => {});
  const loadReport = vi.fn()
    .mockReturnValueOnce(firstPending)
    .mockResolvedValueOnce(freshReport);
  vi.stubGlobal('tokenMeter', {
    windows: { report: loadReport, refresh: refreshQuota, savePreferences: vi.fn(), saveActiveTokenPlan: vi.fn(async () => false) }
  });

  render(<Providers />);
  await user.click(screen.getByRole('button', { name: '刷新' }));

  await waitFor(() => expect(refreshQuota).toHaveBeenCalledTimes(1));
  expect(await screen.findByText('80%')).toBeTruthy();

  // Resolve the earlier in-flight report after the newer report already rendered.
  resolveFirst(staleReport);
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(screen.getByText('80%')).toBeTruthy();
  expect(screen.queryByText('10%')).toBeNull();
});
