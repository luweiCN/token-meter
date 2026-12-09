export function mainWorktreePath(path: string): string | undefined {
  return /^(.*)\/(?:\.claude|\.git)\/worktrees\/[^/]+(?:\/.*)?$/.exec(path)?.[1];
}

function orcaRepo(path: string): string | undefined {
  return /\/orca\/workspaces\/([^/]+)\/[^/]+(?:\/.*)?$/.exec(path)?.[1];
}

export function groupWorktrees<T extends { pathLabel: string; gitRootPath?: string; isGitRepo?: boolean }>(projects: readonly T[]): Map<string, T[]> {
  const rootsByName = new Map<string, Set<string>>();
  for (const { pathLabel, gitRootPath, isGitRepo } of projects) {
    if (isGitRepo === false || orcaRepo(pathLabel)) continue;
    const root = mainWorktreePath(pathLabel) ?? gitRootPath ?? pathLabel;
    const name = root.split('/').at(-1);
    if (name) {
      const candidates = rootsByName.get(name) ?? new Set<string>();
      candidates.add(root);
      rootsByName.set(name, candidates);
    }
  }

  const groups = new Map<string, T[]>();
  for (const project of projects) {
    const path = project.pathLabel;
    const repo = orcaRepo(path);
    const candidates = repo ? rootsByName.get(repo) : undefined;
    const fallback = repo ? path.split('/orca/workspaces/')[0] + '/orca/workspaces/' + repo : project.gitRootPath ?? path;
    const root = mainWorktreePath(path) ?? (candidates?.size === 1 ? [...candidates][0] : fallback);
    const group = groups.get(root) ?? [];
    group.push(project);
    groups.set(root, group);
  }
  return groups;
}
