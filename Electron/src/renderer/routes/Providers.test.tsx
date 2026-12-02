// @vitest-environment jsdom

import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, expect, it, vi } from 'vitest';

import type { QuotaPlannerModel, WindowAccount, WindowReport, WindowView } from '../api.js';
import { setMoneyDisplay } from '../format.js';
import { Providers } from './Providers.js';

// Radix positions the focused option in the list on open.
HTMLElement.prototype.scrollIntoView ??= () => {};

afterEach(() => {
  setMoneyDisplay('usd', 6.76);
  localStorage.removeItem('tm-token-plans:codex');
  localStorage.removeItem('tm-token-plans:antigravity');
  vi.unstubAllGlobals();
});

function account(provider: string, windows: WindowView[], fields: Partial<WindowAccount> = {}): WindowAccount {
  return { provider, label: '未指定', devices: [], tokens: 0, costMicros: 0, windows, ...fields };
}

function quota(id: string, label: string, details: Partial<WindowView> = {}): WindowView {
  return { id, label, tokens: 0, costMicros: 0, ...details };
}

function mount(groups: WindowAccount[]) {
  const report: WindowReport = { localDevice: 'local', models: [], accounts: [], groups };
  const loadReport = vi.fn(async () => report);
  const savePreferences = vi.fn(async () => ({ deviceAccounts: {}, creditUsdPerPoint: {} }));
  vi.stubGlobal('tokenMeter', {
    windows: { report: loadReport, savePreferences }
  });
  render(<Providers />);
  return { loadReport, savePreferences };
}

async function choose(user: ReturnType<typeof userEvent.setup>, parent: ReturnType<typeof within>, field: string, option: string) {
  const select = parent.getByRole('combobox', { name: field });
  select.focus();
  await user.keyboard('{Enter}');
  await user.click(screen.getByRole('option', { name: option }));
}

it('shows the whole-window estimate at zero remainder and opens the evidence in a dialog', async () => {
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
  expect(screen.getByRole('heading', { name: '额度报告' })).toBeTruthy();
  expect(within(codex).getByText('0%')).toBeTruthy();
  expect(within(codex).getByText('整窗估算')).toBeTruthy();
  expect(within(codex).getByText('约 $1,292')).toBeTruthy();
  expect(within(codex).queryByText('当前可用')).toBeNull();
  expect(screen.queryByRole('table')).toBeNull();
  expect(codex.textContent).not.toMatch(/用满时记录|736\.32|官方剩余|套餐额度已用完/);

  const pending = within(codex).getByText('未归属的设备读数', { selector: 'summary' });
  expect(pending.closest('details')?.open).toBe(false);
  await user.click(pending);
  expect(within(codex).getByText('36%')).toBeTruthy();
  expect(within(codex).queryByText('85% → 90%')).toBeNull();

  const trigger = within(codex).getByRole('button', { name: '查看 Codex · 7 天 的估算依据' });
  await user.click(trigger);
  const evidence = screen.getByRole('dialog', { name: 'Codex · 7 天 · 估算依据' });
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

it('shows USD beside CNY in the report and its evidence dialog', async () => {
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
  expect(within(grok).getByText('约 ¥88').parentElement?.textContent).toContain('($13)');
  expect(within(grok).getByText('约 ¥350').parentElement?.textContent).toContain('($50)');
  expect(within(grok).getByText('约 ¥175').parentElement?.textContent).toContain('($25)');
  await user.click(within(grok).getByRole('button', { name: /7 天 的估算依据/ }));
  const evidence = screen.getByRole('dialog');
  expect(within(evidence).getAllByText('($2.50)')).toHaveLength(2);
  expect(within(evidence).getAllByText('¥17.50')).toHaveLength(2);
});

it('shows the official percentages and separate estimates for the AGY pools', async () => {
  const user = userEvent.setup();
  mount([account('antigravity', [
    quota('3p-5h', 'Claude/GPT 5 小时', { remainingPercent: 100, observedSpan: 0, plannerModels: [
      { id: 'claude-opus-5-5', label: 'Claude Opus 5.5', unavailable: 'usage' },
    ] }),
    quota('3p-weekly', 'Claude/GPT 每周', { remainingPercent: 95, observedSpan: 5, plannerModels: [
      { id: 'claude-opus-5-5', label: 'Claude Opus 5.5', unavailable: 'usage' },
    ] }),
    quota('gemini-5h', 'Antigravity 5 小时', { remainingPercent: 92.587, observedSpan: 4.6 }),
    quota('gemini-weekly', 'Gemini 每周', {
      remainingPercent: 20,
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
  expect(within(agy).getByText('约 $16')).toBeTruthy();
  expect(within(agy).getByText('56.00M')).toBeTruthy();
  expect(within(agy).getByText('约 $80')).toBeTruthy();
  await user.click(within(agy).getByRole('button', { name: /Gemini · 每周/ }));
  const evidence = within(screen.getByRole('dialog'));
  expect(evidence.getByText('75% → 80%')).toBeTruthy();
  expect(evidence.getAllByRole('listitem')).toHaveLength(5);
  await user.click(evidence.getByRole('button', { name: '下一页' }));
  expect(evidence.queryByText('75% → 80%')).toBeNull();
  expect(evidence.getAllByRole('listitem')).toHaveLength(3);
  await user.keyboard('{Escape}');

  await user.click(within(agy).getByRole('button', { name: '添加 Token 方案' }));
  const editor = within(screen.getByRole('dialog'));
  await choose(user, editor, '试算额度', 'Claude / GPT · 每周');
  if (!editor.queryByRole('combobox', { name: '模型' })) {
    await user.click(editor.getByRole('button', { name: '添加模型' }));
  }
  expect(editor.getByRole('combobox', { name: '模型' }).textContent).toBe('Claude Opus 5.5');
  expect(editor.getByText('暂无用量比例')).toBeTruthy();
  await user.click(editor.getByRole('button', { name: '保存并应用' }));
  expect(within(agy).getAllByText('等待整窗估算')).toHaveLength(2);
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
  expect(within(codex).getByText('100.00M')).toBeTruthy();
  expect(screen.queryByText(/账户资金/)).toBeNull();
  await user.click(within(codex).getByRole('button', { name: /积分 的估算依据/ }));
  const evidence = screen.getByRole('dialog', { name: 'Codex · 积分 · 估算依据' });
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
  const plannerModels: QuotaPlannerModel[] = [
    { id: 'sol', label: 'GPT-6.2-Sol', usdPerMillion: 0.05, mixSource: 'model',
      mix: { input: 10, output: 25, cacheRead: 80, cacheWrite: 10 } },
    { id: 'astra', label: 'GPT-6.2-Astra', usdPerMillion: 0.025, mixSource: 'pool',
      mix: { input: 40, output: 110, cacheRead: 80, cacheWrite: 40 } },
    { id: 'gpt-6.1', label: 'GPT-6.1', usdPerMillion: 0.5, mixSource: 'model',
      mix: { input: 0, output: 25, cacheRead: 0, cacheWrite: 0 } },
  ];
  const oldKey = JSON.stringify(['login:login', 'codex-primary']);
  const legacy = JSON.stringify({ [oldKey]: { activeId: 'prior-plan', plans: [{
    id: 'prior-plan', name: '已有方案', entries: [{ mode: 'tokens', modelId: 'sol', value: '3000000000' }],
  }] } });
  localStorage.setItem('tm-token-plans:codex', legacy);
  mount([account('codex', [
    quota('codex-primary', '7d', {
      remainingPercent: 10, plannerModels,
      valuation: { step: 5, fullCostMicros: 10_000_000_000, fullTokens: 7_000_000_000, samples: [] },
    }),
    quota('codex-secondary', '5h', {
      remainingPercent: 50, plannerModels,
      valuation: { step: 5, fullCostMicros: 5_000_000_000, samples: [] },
    }),
  ], { label: 'person@example.com', hash: 'login', balances: [{
    label: '余额', amount: '2000', isCredit: true, plannerModels,
    valuation: { step: 5, costMicros: 2_000_000_000, samples: [] },
  }] })]);

  const codex = await screen.findByRole('article', { name: 'Codex' });
  expect(within(codex).getAllByText('方案预估')).toHaveLength(3);
  expect(within(codex).getAllByText('目标 3.00B Token')).toHaveLength(3);
  expect(within(codex).getAllByText('缓存命中率 80%')).toHaveLength(3);
  expect(localStorage.getItem('tm-token-plans:codex')).toBe(legacy);
  await user.click(within(codex).getByRole('button', { name: '编辑当前 Token 方案' }));
  expect(screen.getByRole('textbox', { name: 'Token 数量（百万）' })).toHaveProperty('value', '3000');
  expect(within(screen.getByRole('dialog')).getByText('缓存命中率 80%')).toBeTruthy();
  await user.keyboard('{Escape}');

  const trigger = within(codex).getByRole('button', { name: '添加 Token 方案' });
  await user.click(trigger);
  let dialog = within(screen.getByRole('dialog'));
  const name = dialog.getByRole('textbox', { name: '方案名称' });
  await user.clear(name);
  await user.type(name, '各半预算');
  const percent = dialog.getByRole('textbox', { name: '比例 %' });
  await user.clear(percent);
  await user.type(percent, '50');
  expect(dialog.getByRole('button', { name: '保存并应用' }).hasAttribute('disabled')).toBe(true);
  await user.click(dialog.getByRole('button', { name: '添加模型' }));
  await user.click(dialog.getByRole('button', { name: '保存并应用' }));
  expect(screen.queryByRole('dialog')).toBeNull();
  expect(screen.getByText('各半预算')).toBeTruthy();
  const week = within(screen.getByRole('region', { name: '7 天' }));
  expect(week.getByText('100.00B Token')).toBeTruthy();
  expect(week.getByText('200.00B Token')).toBeTruthy();
  expect(week.getByText('缓存命中率 50%（同池）')).toBeTruthy();
  expect(screen.queryByText('7.00B')).toBeNull();

  await user.click(trigger);
  dialog = within(screen.getByRole('dialog'));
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
  expect(dialog.getByRole('textbox', { name: '自动分配占比' })).toHaveProperty('value', '60');
  await choose(user, dialog, '试算额度', '5 小时');
  expect(dialog.getByRole('textbox', { name: '自动分配占比' })).toHaveProperty('value', '20');
  await user.click(dialog.getByRole('button', { name: '保存并应用' }));
  expect(screen.getByText('固定用量')).toBeTruthy();
  expect(within(screen.getByRole('region', { name: '7 天' })).getByText('12.00B Token')).toBeTruthy();
  expect(within(screen.getByRole('region', { name: '7 天' })).getByText('缓存命中率 暂无输入数据')).toBeTruthy();
  expect(within(screen.getByRole('region', { name: '5 小时' })).getByText('2.00B Token')).toBeTruthy();
  expect(within(screen.getByRole('region', { name: '积分' })).getByText(/超出预算/)).toBeTruthy();

  await choose(user, within(codex), 'Codex Token 方案', '各半预算');
  const credits = within(screen.getByRole('region', { name: '积分' }));
  expect(credits.getByText('20.00B Token')).toBeTruthy();
  expect(credits.getByText('40.00B Token')).toBeTruthy();
  expect(credits.queryByText(/超出预算/)).toBeNull();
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

  await user.click(within(codex).getByRole('button', { name: '添加 Token 方案' }));
  const dialog = within(screen.getByRole('dialog'));
  await user.click(dialog.getByRole('button', { name: '取消' }));
  expect(screen.queryByRole('dialog')).toBeNull();
  expect(localStorage.getItem('tm-token-plans:codex')).toBeNull();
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
    windows: { report: loadReport, refresh: refreshQuota, savePreferences: vi.fn() }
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
