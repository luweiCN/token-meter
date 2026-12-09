import { Switch } from './ui/switch.js';
import { Button } from './ui/button.js';
import { useI18n } from '../i18n/index.js';
import { RefreshCw } from 'lucide-react';
import { useEffect, useState } from 'react';

import type { AgentBinaryStatus, FailedFileSummary, IndexStatusResult, ScanProgress, ScanRootSummary } from '../api.js';
import { formatBytes, parseUtcTimestamp } from '../format.js';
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
  { id: 'qwenCode', label: 'Qwen Code', sourceKind: 'qwen_jsonl' },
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
  const { t } = useI18n();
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
        const detail = missingCli ? t('notFoundCli') : enabled ? t('enabled') : t('disabled');
        const tone = missingCli ? 'warn' : enabled ? 'ok' : 'muted';
        const selected = active?.id === agent.id;
        return (
          <li key={agent.id}>
            <Button variant="ghost" size="sm"
              type="button"
              className={selected ? 'qp-item agent-item active' : 'qp-item agent-item'}
              aria-current={selected ? 'true' : undefined}
              aria-label={t('chooseNamed', { name: agent.label })}
              onClick={() => setSelectedId(agent.id)}
            >
              <span className="qp-item-body">
                <span className="qp-item-name">{agent.label}</span>
                <span className="qp-item-meta">{detail}</span>
              </span>
              <span className={`qp-dot ${tone}`} aria-hidden="true" />
            </Button>
          </li>
        );
      })}
    </ul>
  );

  return (
    <div className="qp-layout">
      <aside className="qp-sidebar" aria-label={t('agentList')}>
        {available.length > 0 ? (
          <div className="qp-group">
            <div className="qp-group-head">
              <span>{t('detected')}</span>
              <span className="num">{available.length}</span>
            </div>
            {renderList(available, t('detectedAgents'))}
          </div>
        ) : (
          <p className="detail-note agent-empty-note">
            {detecting ? t('detectingAgents') : detected ? t('noDetectedAgents') : t('cliUnavailable')}
          </p>
        )}
        {others.length > 0 ? (
          <details
            className="detail-disclosure agent-others"
            open={showOthers}
            onToggle={(event) => setShowOthers(event.currentTarget.open)}
          >
            <summary>{t('otherAgents')}<span className="entry-meta">{others.length}</span></summary>
            {renderList(others, t('otherAgents'))}
          </details>
        ) : null}
        <div className="agent-detect">
          {detected === null && !detecting && available.length > 0 ? (
            <span className="detail-note">{t('cliUnavailable')}</span>
          ) : null}
          <Button variant="outline" size="sm" className="qp-refresh-btn" type="button" disabled={detecting} onClick={() => void detect()}>
            <RefreshCw size={13} className={detecting ? 'spin' : undefined} aria-hidden="true" />
            {detecting ? t('detecting') : t('detectAgain')}
          </Button>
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
  const { t } = useI18n();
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
            {agent.live ? t('agentLiveDescription') : t('agentDescription')}
          </p>
        </div>
        <div className="qp-hero-actions">
          <label className="qp-enable-toggle">
            <span>{t('trackUsage')}</span>
            <Switch
              aria-label={t('trackUsage')}
              checked={enabled}
              disabled={saving}
              onCheckedChange={() => void save((current) => {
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

      {saveError ? <p className="status-error" role="status">{t('saveFailed')}</p> : null}

      {binary?.found || (enabled && binary?.found === false) ? (
        <section className="qp-card" aria-label={t('cliDetection')}>
          <div className="qp-card-head">
            <h3>{t('cliTool')}</h3>
          </div>
          <div className="detail-row">
            <div>
              <span>{binary.found ? t('detectedCli') : t('notFoundCli')}</span>
              {binary.path ? <p className="detail-note source-path">{binary.path}</p> : null}
            </div>
            <span className="entry-meta">{binary.found ? binary.version ?? t('detected') : t('notFoundCli')}</span>
          </div>
        </section>
      ) : null}

      <section className="qp-card" aria-label={t('sourceFolders')}>
        <div className="qp-card-head">
          <h3>{t('sourceFolders')}</h3>
          {roots.length > 0 ? <span className="entry-meta">{t('folderCount', { count: roots.length })}</span> : null}
        </div>
        {indexError ? <p className="status-error" role="status">{t('loadFailed')}</p> : null}
        {roots.length > 0 ? (
          <ScanSources roots={roots} failures={status?.failedFiles ?? []} progress={progress} refresh={refresh} />
        ) : !indexError ? (
          <p className="detail-note">{status ? t('noSourceFolders') : t('loadingSources')}</p>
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
  const { t, relative } = useI18n();
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const status = scanning ? t('scanActive') : !root.enabled ? t('scanPaused') :
    root.lastScanFinishedAt ? t('lastScanTime', { time: relative(parseUtcTimestamp(root.lastScanFinishedAt) - Date.now()) }) : t('neverScanned');
  const detail = failed.length ? t('folderParseFailure', { count: failed.length }) : root.lastError ? t('loadFailed') : null;

  async function toggle() {
    setPending(true);
    setError(null);
    try {
      await window.tokenMeter.index.setRootEnabled(root.id, !root.enabled);
      await refresh();
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : t('sourceSaveFailure'));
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
            <span>{status}</span><span>{t('indexedEvents', { count: root.eventsCount })}</span>
            <span>{t('fileCount', { count: root.fileCount })}</span><span>{formatBytes(root.totalSizeBytes)}</span>
          </p>
        </div>
        <Switch
          aria-label={t('folderToggle', { name: root.displayName })}
          checked={root.enabled}
          disabled={pending}
          onCheckedChange={() => void toggle()}
        />
      </div>
      {detail ? <p className="source-error" role="note">{detail}</p> : null}
      {error ? <p className="status-error" role="status">{t('sourceSaveFailure')}</p> : null}
    </div>
  );
}
