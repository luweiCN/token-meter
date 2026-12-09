import { expect, it } from 'vitest';
import { groupWorktrees } from './worktree.js';

it('groups known Claude, Git and Orca worktrees with their repository', () => {
  const paths = ['~/src/meter', '~/src/meter/.claude/worktrees/agent-1', '~/src/meter/.git/worktrees/test', '~/orca/workspaces/meter/feature'];
  expect([...groupWorktrees(paths.map((pathLabel) => ({ pathLabel })))].map(([path, rows]) => [path, rows.length]))
    .toEqual([['~/src/meter', 4]]);
});

it('keeps identically named repositories separate when the Orca owner cannot be inferred', () => {
  const paths = ['~/src/meter', '~/old/meter', '~/orca/workspaces/meter/first', '~/orca/workspaces/meter/second'];
  expect([...groupWorktrees(paths.map((pathLabel) => ({ pathLabel })))].map(([path, rows]) => [path, rows.length]))
    .toEqual([['~/src/meter', 1], ['~/old/meter', 1], ['~/orca/workspaces/meter', 2]]);
});
