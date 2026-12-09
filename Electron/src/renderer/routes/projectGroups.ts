import { groupWorktrees } from '../../shared/worktree.js';
import type { ProjectCard } from '../api.js';

export function projectGroups(projects: ProjectCard[], merge: boolean) {
  const buckets = merge ? groupWorktrees(projects) : new Map(projects.map((project) => [project.pathLabel, [project]]));
  return [...buckets].map(([path, members]) => {
    const main = members.find((member) => member.pathLabel === path);
    const ids = members.map(({ id }) => id);
    const group = {
      ...(main ?? members[0]), members: ids, pathLabel: path,
      displayName: main?.displayName ?? path.split('/').at(-1) ?? members[0].displayName,
      isGitRepo: members.some(({ isGitRepo }) => isGitRepo),
      worktrees: members.filter(({ pathLabel }) => pathLabel !== path).length,
      sessionsCount: 0, costUsdMicros: 0, costUnknownEvents: 0,
      tokensTotal: 0, tokenUnreportedEvents: 0, spark: Array<number>(14).fill(0),
    };
    for (const member of members) {
      group.sessionsCount += member.sessionsCount;
      group.costUsdMicros += member.costUsdMicros;
      group.costUnknownEvents += member.costUnknownEvents;
      group.tokensTotal += member.tokensTotal;
      group.tokenUnreportedEvents += member.tokenUnreportedEvents;
      group.spark = group.spark.map((value, index) => value + (member.spark[index] ?? 0));
    }
    return group;
  });
}

export type ProjectGroup = ReturnType<typeof projectGroups>[number];
