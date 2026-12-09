export interface ProviderPresentation {
  id: string;
  label: string;
  color: string;
}

/// 本地 agent 的展示元数据单一真相源。设置里的别名只覆盖 label，不复制颜色/排序。
export const PROVIDERS: readonly ProviderPresentation[] = [
  { id: 'openclaw', label: 'OpenClaw', color: 'var(--s3)' },
  { id: 'hermes', label: 'Hermes Agent', color: 'var(--s4)' },
  { id: 'claude-code', label: 'Claude Code', color: 'var(--s1)' },
  { id: 'codex', label: 'Codex CLI', color: 'var(--s2)' },
  { id: 'omp', label: 'OMP', color: 'var(--s3)' },
  { id: 'opencode', label: 'OpenCode', color: 'var(--s4)' },
  { id: 'reasonix', label: 'Reasonix', color: 'var(--s5)' },
  { id: 'grok', label: 'Grok Build', color: 'var(--s6)' },
  { id: 'dsh', label: 'DeepSeek Harness', color: 'var(--s11)' },
  { id: 'qwen-code', label: '千问 Code', color: 'var(--s7)' },
  { id: 'qoder-cli', label: 'Qoder CLI', color: 'var(--s8)' },
  { id: 'qoder-desktop', label: 'Qoder Desktop', color: 'var(--s9)' },
  { id: 'workbuddy', label: 'WorkBuddy', color: 'var(--s10)' },
  { id: 'antigravity-cli', label: 'Antigravity CLI', color: 'var(--s12)' },
  { id: 'gemini-cli', label: 'Gemini CLI', color: 'var(--s13)' }
] as const;

export const OTHER_PROVIDER = { id: '__other', label: '其他', color: 'var(--muted)' } as const;

const byId = new Map(PROVIDERS.map((provider) => [provider.id, provider]));

export function providerLabel(id: string | null, aliases: Record<string, string> = {}): string {
  if (id === null) return '混合';
  return aliases[id] ?? byId.get(id)?.label ?? id;
}

export function providerColor(id: string): string {
  return byId.get(id)?.color ?? OTHER_PROVIDER.color;
}

export interface QuotaProvider {
  id: string;
  name: string;
  shortName?: string;
  how: string;
  keyed?: boolean;
  login?: boolean;
  menuWindows?: readonly string[];
}

export const QUOTA_PROVIDERS: readonly QuotaProvider[] = [
  { id: 'codex', name: 'Codex', how: '自动读取本机登录凭证', menuWindows: ['5h', '7d'] },
  { id: 'claude-code', name: 'Claude Code', how: '自动读取本机登录凭证', menuWindows: ['5h', '7d'] },
  { id: 'antigravity', name: 'Antigravity', shortName: 'AGY', how: '读取已通过 Antigravity CLI 登录的账号额度', menuWindows: ['5h', '7d'] },
  { id: 'zhipu', name: '智谱 GLM', how: '可使用应用内 API Key 或环境变量 ZHIPU_API_KEY', keyed: true, menuWindows: ['5h', '7d'] },
  { id: 'opencode-go', name: 'OpenCode Go', how: '通过 OpenCode 账号或 Go API Key 读取额度', login: true, menuWindows: ['5h', '7d', '30d'] },
  { id: 'command-code', name: 'Command Code', how: '可使用 Studio API Key 或环境变量 COMMAND_CODE_API_KEY', keyed: true, menuWindows: ['5h', '7d', '30d'] },
  { id: 'grok', name: 'Grok Build', how: '自动读取本机登录凭证', menuWindows: ['7d'] },
  { id: 'qoder', name: 'Qoder', how: '通过本机 Qoder CLI 读取 Credits 额度' }
];

export function quotaWindowLabel(label: string, locale = 'zh-CN'): string {
  const match = /^(\d+)([hd])$/.exec(label);
  if (!match) return label;
  const unit = new Intl.NumberFormat(locale, { style: 'unit', unit: match[2] === 'h' ? 'hour' : 'day', unitDisplay: 'long' });
  return unit.formatToParts(Number(match[1])).map((part) => part.type === 'unit' && locale === 'zh-CN' ? ' ' + part.value : part.value).join('');
}

export function quotaProviderLabel(id: string, displayName?: string): string {
  const provider = QUOTA_PROVIDERS.find(p => p.id === id);
  if (!provider) return displayName || providerLabel(id);
  return displayName && displayName !== provider.name ? displayName : provider.shortName ?? provider.name;
}
