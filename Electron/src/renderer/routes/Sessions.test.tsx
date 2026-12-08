// @vitest-environment jsdom

import { fireEvent, render, screen, within } from '@testing-library/react';
import { afterEach, expect, it, vi } from 'vitest';
import type { SessionItem } from '../api.js';
import type { AnalyticsScope } from './analyticsScope.js';
import { Sessions } from './Sessions.js';

afterEach(() => { vi.restoreAllMocks(); vi.unstubAllGlobals(); });

it('opens the same session detail from the title and child-agent action, including sessions without children', async () => {
  vi.spyOn(navigator, 'language', 'get').mockReturnValue('zh-CN');
  const base: SessionItem = {
    id: 1, sessionKey: 'a1b2c3d4-1234-1234-1234-123456789000',
    sourceKind: 'codex_jsonl', providerId: 'codex', projectId: 7, projectDisplayName: 'TokenMeter',
    modelName: 'GPT', title: '整理用量', firstEventEpochMs: 1_700_000_000_000, lastEventEpochMs: 1_700_000_120_000,
    tokensTotal: 2_000, tokenUnreportedEvents: 0, costUsdMicros: 80_000, costUnknownEvents: 0,
    creditsPicos: '0', creditEvents: 0, eventsCount: 3, subagentCount: 1,
  };
  const query = vi.fn(async () => ({
    items: [base, { ...base, id: 2, sessionKey: 'd4c3b2a1', title: null, subagentCount: 0 }], total: 2,
  }));
  const subagentBreakdown = vi.fn(async (id: number) => id === 1 ? [{
    label: 'scope-review', tokens: 500, tokenUnreportedEvents: 0, costUsdMicros: 50_000,
    costUnknownEvents: 0, creditsPicos: '0', creditEvents: 0, durationMs: 1_000,
    model: 'GPT Mini', lastEventMs: 1_700_000_010_000,
  }] : []);
  vi.stubGlobal('tokenMeter', { sessions: { query, projects: () => Promise.resolve([]) }, overview: { subagentBreakdown } });
  const context: AnalyticsScope = {
    range: {}, filter: { allTime: true }, scope: 'local', local: true, multi: false, inventory: undefined, revision: 0,
  };
  render(<Sessions context={context} />);
  const session = await screen.findByRole('button', { name: 'TokenMeter · 整理用量' });
  expect(query).toHaveBeenCalledWith(expect.objectContaining({ allTime: true }));
  expect(screen.queryByText(base.sessionKey)).toBeNull();
  fireEvent.click(within(session.closest('tr')!).getByRole('button', { name: /1.*子代理/ }));
  const sheet = await screen.findByRole('dialog', { name: '子代理明细' });
  expect(await within(sheet).findByText('scope-review')).toBeTruthy();
  fireEvent.click(within(sheet).getByRole('button', { name: '关闭' }));
  fireEvent.click(screen.getByRole('button', { name: 'TokenMeter · GPT' }));
  expect(await screen.findByText(/没有子代理|无子代理|暂无子代理/)).toBeTruthy();
  expect(subagentBreakdown.mock.calls).toEqual([[1], [2]]);
});
