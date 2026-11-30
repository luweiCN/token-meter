import { RefreshCw } from 'lucide-react';
import { useEffect, useState } from 'react';

import type { AgentBinaryStatus, FailedFileSummary, IndexStatusResult, ScanProgress, ScanRootSummary } from '../api.js';
import { formatBytes, formatCount, formatRelative, parseUtcTimestamp } from '../format.js';
import { useSettings } from '../stores/settingsStore.js';
import { useSettingsSave } from '../stores/useSettingsSave.js';

// sourceKind 对应 LocalAgentKind.sourceKind，按扫描源类型归组才能覆盖同一 Agent 的多个目录。
interface Agent {
  id: string;
  label: string;
  sourceKind: string;
  live?: boolean;
}

const AGENTS: readonly Agent[] = [
  { id: 'claudeCode', label: 'Claude Code', sourceKind: 'claude_jsonl', live: true },
  { id: 'codex', label: 'Codex CLI', sourceKind: 'codex_jsonl', live: true },
  { id: 'omp', label: 'OMP', sourceKind: 'omp_jsonl', live: true },
  { id: 'opencode', label: 'OpenCode', sourceKind: 'opencode_sqlite' },
  { id: 'reasonix', label: 'Reasonix', sourceKind: 'reasonix_stats' },
  { id: 'dsh', label: 'DeepSeek Harness', sourceKind: 'dsh_jsonl' },
  { id: 'grok', label: 'Grok Build', sourceKind: 'grok_jsonl' },
  { id: 'qwenCode', label: '千问 Code', sourceKind: 'qwen_jsonl' },
  { id: 'qoder', label: 'Qoder', sourceKind: 'qoder_jsonl' },
  { id: 'workbuddy', label: 'WorkBuddy', sourceKind: 'workbuddy_jsonl' },
  { id: 'antigravityCLI', label: 'Antigravity CLI', sourceKind: 'antigravity_sqlite' },
  { id: 'geminiCLI', label: 'Gemini CLI', sourceKind: 'gemini_chat' }
];

export function unassignedScanRoots(roots: ScanRootSummary[]): ScanRootSummary[] {
  return roots.filter((root) => !AGENTS.some((agent) => root.kind === agent.sourceKind));
}

export function AgentSettings({ status, indexError, progress, refresh }: {
  status: IndexStatusResult | null;
  indexError: string | null;
  progress: ScanProgress | null;
  refresh: () => Promise<void>;
}) {
  const settings = useSettings();
  const [detected, setDetected] = useState<Map<string, AgentBinaryStatus> | null>(null);
  const [detecting, setDetecting] = useState(true);
  const [showOthers, setShowOthers] = useState(false);

  async function detect() {
    setDetecting(true);
    try {
      const results = await window.tokenMeter.agents.detect();
      setDetected(results === null ? null : new Map(results.map((result) => [result.kind, result])));
    } catch {
      setDetected(null);
    } finally {
      setDetecting(false);
    }
  }

  useEffect(() => { void detect(); }, []);

  const roots = status?.roots ?? [];
  const available = AGENTS.filter((agent) => detected?.get(agent.id)?.found ||
    roots.some((root) => root.kind === agent.sourceKind && (root.fileCount > 0 || root.eventsCount > 0 || root.lastError)));
  const others = AGENTS.filter((agent) => !available.includes(agent));
  const ordered = [...available, ...others];

  const [selectedId, setSelectedId] = useState<string>(() => ordered[0]?.id ?? AGENTS[0].id);

  useEffect(() => {
    if (available.length > 0 && !available.some((agent) => agent.id === selectedId) && !showOthers) {
      setSelectedId(available[0].id);
    }
  }, [available, selectedId, showOthers]);

  const active = ordered.find((agent) => agent.id === selectedId) ?? ordered[0];

  const renderList = (entries: Agent[], listLabel: string) => (
    <ul className="qp-list" aria-label={listLabel}>
      {entries.map((agent) => {
        const enabled = settings.enabledAgentKinds.includes(agent.id);
        const missingCli = enabled && detected?.get(agent.id)?.found === false;
        const detail = missingCli ? '未找到命令行' : enabled ? '已启用' : '未启用';
        const tone = missingCli ? 'warn' : enabled ? 'ok' : 'muted';
        const selected = active?.id === agent.id;
        return (
          <li key={agent.id}>
            <button
              type="button"
              className={selected ? 'qp-item agent-item active' : 'qp-item agent-item'}
              aria-current={selected ? 'true' : undefined}
              aria-label={`选择 ${agent.label}`}
              onClick={() => setSelectedId(agent.id)}
            >
              <span className="qp-item-body">
                <span className="qp-item-name">{agent.label}</span>
                <span className="qp-item-meta">{detail}</span>
              </span>
              <span className={`qp-dot ${tone}`} aria-hidden="true" />
            </button>
          </li>
        );
      })}
    </ul>
  );

  return (
    <div className="qp-layout">
      <aside className="qp-sidebar" aria-label="Coding Agent 列表">
        {available.length > 0 ? (
          <div className="qp-group">
            <div className="qp-group-head">
              <span>已检测到</span>
              <span className="num">{available.length}</span>
            </div>
            {renderList(available, '已检测到的 Agent')}
          </div>
        ) : (
          <p className="detail-note agent-empty-note">
            {detecting ? '正在检测本机 Agent…' : detected ? '尚未检测到本机 Agent。' : '暂时无法检测本机命令行。'}
          </p>
        )}
        {others.length > 0 ? (
          <details
            className="detail-disclosure agent-others"
            open={showOthers}
            onToggle={(event) => setShowOthers(event.currentTarget.open)}
          >
            <summary>其他 Agent <span className="entry-meta">{others.length}</span></summary>
            {renderList(others, '其他 Agent')}
          </details>
        ) : null}
        <div className="agent-detect">
          {detected === null && !detecting && available.length > 0 ? (
            <span className="detail-note">暂时无法检测本机命令行。</span>
          ) : null}
          <button className="btn qp-refresh-btn" type="button" disabled={detecting} onClick={() => void detect()}>
            <RefreshCw size={13} className={detecting ? 'spin' : undefined} aria-hidden="true" />
            {detecting ? '检测中…' : '重新检测'}
          </button>
        </div>
      </aside>

      <div className="qp-pane">
        {active ? (
          <AgentDetail
            key={active.id}
            agent={active}
            binary={detected?.get(active.id)}
            roots={roots.filter((root) => root.kind === active.sourceKind)}
            status={status}
            indexError={indexError}
            progress={progress}
            refresh={refresh}
          />
        ) : null}
      </div>
    </div>
  );
}

function AgentDetail({ agent, binary, roots, status, indexError, progress, refresh }: {
  agent: Agent;
  binary?: AgentBinaryStatus;
  roots: ScanRootSummary[];
  status: IndexStatusResult | null;
  indexError: string | null;
  progress: ScanProgress | null;
  refresh: () => Promise<void>;
}) {
  const settings = useSettings();
  const { save, saving, saveError } = useSettingsSave();
  const enabled = settings.enabledAgentKinds.includes(agent.id);

  return (
    <div className="qp-detail" aria-label={agent.label}>
      <header className="qp-hero">
        <div className="qp-hero-text">
          <div className="qp-hero-title">
            <h2>{agent.label}</h2>
          </div>
          <p className="detail-note">
            {agent.live ? '读取本机会话。实时状态上报从下次会话生效。' : '读取此 Agent 的本机会话。'}
          </p>
        </div>
        <div className="qp-hero-actions">
          <label className="qp-enable-toggle">
            <span>计入用量统计</span>
            <button
              type="button"
              className={enabled ? 'sw on' : 'sw'}
              aria-label="计入用量统计"
              aria-pressed={enabled}
              disabled={saving}
              onClick={() => void save((current) => {
                const isEnabled = current.enabledAgentKinds.includes(agent.id);
                return {
                  enabledAgentKinds: isEnabled
                    ? current.enabledAgentKinds.filter((kind) => kind !== agent.id)
                    : [...current.enabledAgentKinds, agent.id]
                };
              })}
            />
          </label>
        </div>
      </header>

      {saveError ? <p className="status-error" role="status">设置保存失败：{saveError}</p> : null}

      {binary?.found || (enabled && binary?.found === false) ? (
        <section className="qp-card" aria-label="命令行检测">
          <div className="qp-card-head">
            <h3>命令行</h3>
          </div>
          <div className="detail-row">
            <div>
              <span>{binary.found ? '已检测到命令行' : '未找到命令行'}</span>
              {binary.path ? <p className="detail-note source-path">{binary.path}</p> : null}
            </div>
            <span className="entry-meta">{binary.found ? binary.version ?? '已检测到' : '未找到命令行'}</span>
          </div>
        </section>
      ) : null}

      <section className="qp-card" aria-label="扫描目录">
        <div className="qp-card-head">
          <h3>扫描目录</h3>
          {roots.length > 0 ? <span className="entry-meta">{roots.length} 个目录</span> : null}
        </div>
        {indexError ? <p className="status-error" role="status">目录读取失败：{indexError}</p> : null}
        {roots.length > 0 ? (
          <ScanSources roots={roots} failures={status?.failedFiles ?? []} progress={progress} refresh={refresh} />
        ) : !indexError ? (
          <p className="detail-note">{status ? '暂无扫描目录。' : '正在读取扫描目录…'}</p>
        ) : null}
      </section>
    </div>
  );
}

export function ScanSources({ roots, failures, progress, refresh }: {
  roots: ScanRootSummary[];
  failures: FailedFileSummary[];
  progress: ScanProgress | null;
  refresh: () => Promise<void>;
}) {
  return roots.map((root) => {
    const failed = failures.filter((file) => file.scanRootId === root.id);
    return <ScanSource root={root} failed={failed} scanning={progress?.currentRoot === root.displayName} refresh={refresh} key={root.id} />;
  });
}

function ScanSource({ root, failed, scanning, refresh }: {
  root: ScanRootSummary;
  failed: FailedFileSummary[];
  scanning: boolean;
  refresh: () => Promise<void>;
}) {
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const status = scanning ? '正在扫描' : !root.enabled ? '已暂停' :
    root.lastScanFinishedAt ? `最近扫描 ${formatRelative(Date.now() - parseUtcTimestamp(root.lastScanFinishedAt))}` : '尚未扫描';
  const parseError = failed.length ? `${failed.length} 个文件解析失败${failed[0].parseError ? `：${failed[0].parseError}` : ''}` : null;
  const detail = [parseError, root.lastError && root.lastError !== failed[0]?.parseError ? root.lastError : null].filter(Boolean).join('。');

  async function toggle() {
    setPending(true);
    setError(null);
    try {
      await window.tokenMeter.index.setRootEnabled(root.id, !root.enabled);
      await refresh();
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : '目录设置失败');
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="scan-source">
      <div className="detail-row">
        <div>
          <strong>{root.displayName}</strong>
          <p className="detail-note source-path">{root.rootPathLabel}</p>
          <p className="detail-note source-facts">
            <span>{status}</span><span>{formatCount(root.eventsCount)} 条事件</span>
            <span>{formatCount(root.fileCount)} 个文件</span><span>{formatBytes(root.totalSizeBytes)}</span>
          </p>
        </div>
        <button
          type="button"
          className={root.enabled ? 'sw on' : 'sw'}
          aria-label={`${root.displayName} 目录启用开关`}
          aria-pressed={root.enabled}
          disabled={pending}
          onClick={() => void toggle()}
        />
      </div>
      {detail ? <p className="source-error" role="note">{detail}</p> : null}
      {error ? <p className="status-error" role="status">目录设置失败：{error}</p> : null}
    </div>
  );
}
