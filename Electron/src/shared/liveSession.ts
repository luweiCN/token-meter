export const liveSources = {
  claudeCode: ['claude_jsonl', 'claude-code'],
  codex: ['codex_jsonl', 'codex'],
  omp: ['omp_jsonl', 'omp'],
  opencode: ['opencode_sqlite', 'opencode'],
  reasonix: ['reasonix_stats', 'reasonix'],
  dsh: ['dsh_jsonl', 'dsh'],
  grok: ['grok_jsonl', 'grok'],
  qwenCode: ['qwen_jsonl', 'qwen-code'],
  qoder: ['qoder_jsonl', 'qoder-cli'],
  workbuddy: ['workbuddy_jsonl', 'workbuddy'],
  antigravityCLI: ['antigravity_sqlite', 'antigravity-cli'],
  geminiCLI: ['gemini_chat', 'gemini-cli'],
} as const;

export type LiveSessionState = 'working' | 'blocked' | 'idle' | 'ended';
export type SessionAction = 'start' | 'heartbeat' | 'blocked' | 'idle' | 'stop';

export const sessionEventState = {
  start: 'working', heartbeat: 'working', blocked: 'blocked', idle: 'idle', stop: 'ended',
} satisfies Record<SessionAction, LiveSessionState>;
