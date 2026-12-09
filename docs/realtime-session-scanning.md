# 实时会话活跃状态机与 FSEvents 增量扫描技术方案

> 本文档定义 TokenMeter macOS 端（Swift 索引器与菜单栏进程）及 Electron 桌面端在「会话活跃度判定」「本地日志近实时增量扫描」与「跨端语言偏好同步」上的技术契约与改造方案。

## 1. 现状根因分析

针对用户反馈的「对话是否活跃判断不准」「扫描更新不及时」，代码排查定位出 4 个明确根因：

1. **纯定时轮询 + 全量 Rollup 重建导致高延迟**：
   - `Sources/TokenMeterApp/AppDelegate.swift` 仅通过 `Timer.scheduledTimer`（间隔 30s–300s）触发扫描；
   - `Sources/TokenMeterCore/LocalAgentScanner.swift` 每次批量扫描后无条件调用 `rollupBuilder.rebuildAll()`，全表 `DELETE + GROUP BY` 重建 `daily_rollup` / `session_rollup` / `daily_active_sessions`，数据量达数十万事件时耗时高，制约了扫描频率。
2. **Hook 状态机语义失真**：
   - `Sources/TokenMeterApp/AgentHooksInstaller.swift` 将 `Stop`（回合完成、等待用户下一句输入）映射为 `heartbeat`（维持 `running`），导致模型回答完后仍假装「运行中」挂满 5 分钟超时窗口。
3. **已有 `owner_pid` 未做进程存活检测**：
   - `Sources/TokenMeterCore/LiveSessionStore.swift` 已采集 `owner_pid`（用于 `/resume` 同进程互斥），但未校验进程是否仍存活；导致无 `SessionEnd` 事件的 Codex 或直接关闭终端的会话在进程退出后仍假活 5 分钟。
4. **查询置顶与映射缺陷**：
   - `Electron/src/main/overviewRepository.ts` 的 `sessionRail` SQL 排序只看 `last_event_epoch_ms`，未将 hook 上报的活跃会话置顶（`/resume` 唤醒的历史会话在扫描前会被 `LIMIT 10` 截断）；且 `CASE ls.agent_kind` 遗漏了 `dsh` 等新增 Agent。

---

## 2. 精准四态会话活跃状态机

统一为语义清晰的 4 个状态，覆盖 Claude Code、Codex CLI、OMP 及无 hooks 的其他本地 Agent：

| 状态 (`state`) | 界面语义 | 触发来源（Hooks 优先） | 无 Hooks Agent 兜底推断 |
|---|---|---|---|
| `working` | **执行中**（正在思考/调用工具） | `SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse` | 日志文件最近 **90 秒** 内有新事件写入 |
| `blocked` | **待确认 / 阻塞**（等权限批准或提问回答） | `PermissionRequest`、`Notification`（权限/提问类） | 无（纯磁盘无法可靠推断） |
| `idle` | **待输入**（本轮已回复完，进程仍活着等用户下一轮） | `Stop`、`Notification`（idle 类） | 日志文件最近 **90 秒 ~ 10 分钟** 内有过写入 |
| `ended` | **已结束** | `SessionEnd`、同 `(agent_kind, owner_pid)` 切换新会话、或 **PID 存活检测判定进程已退出** | 超过 10 分钟无新写入 |

### 2.1 Hook 动作扩展与向后兼容
- `AgentSessionEvent.Kind` 扩展支持：`start`、`heartbeat`、`blocked`、`idle`、`stop`（保留既有字段名与向后兼容解析，旧脚本发来的 `heartbeat` 仍按 `working` 处理）。
- `AgentHooksInstaller` 更新映射：
  - Claude Code：
    - `SessionStart` → `start`
    - `UserPromptSubmit` → `heartbeat`（进入 `working`）
    - `PreToolUse` → `heartbeat`（确保长工具调用开始即保持 `working` 并解除 `blocked`）
    - `PostToolUse` → `heartbeat`
    - `PermissionRequest` → `blocked`
    - `Notification` → `blocked`（如 payload 含 `idle_prompt` 可标 `idle`，否则 `blocked`；在 hook 脚本中轻量区分或保持向后兼容）
    - `Stop` → **`idle`**（回合结束秒级切为「待输入」，不再冒充运行中！）
    - `SessionEnd` → `stop`
  - Codex CLI：
    - `SessionStart` → `start`
    - `UserPromptSubmit` / `PreToolUse` / `PostToolUse` → `heartbeat`
    - `PermissionRequest` → `blocked`
    - `Stop` → **`idle`**
- `live_sessions` 表状态值演进：
  - 为兼容旧 Electron 读取代码在平滑升级期不报错，`state` 列约定值为 `'running'`（表示 `working`）、`'idle'`（表示待输入）、`'ended'`（表示已结束），配合 `blocked = 1` 表示 `blocked`（当 `state = 'running'` 且 `blocked = 1` 即为「待确认」）。
  - 注意检查 `TokenMeterDatabaseSchema` 中 `live_sessions.state` 是否有 `CHECK` 约束；若有，通过幂等数据库迁移放宽允许 `'idle'`。

### 2.2 `owner_pid` 进程存活探测（秒级熄灭僵尸会话）
- `LiveSessionStore` 新增 `reapDeadProcesses(isProcessAlive: (Int32) -> Bool)` 方法：
  - 默认存活判定：`kill(pid, 0) == 0 || errno == EPERM`（返回 `ESRCH` 明确代表进程已退出）。
  - 扫描 `live_sessions` 中 `state IN ('running', 'idle') AND owner_pid IS NOT NULL` 的记录；若 `owner_pid` 已退出，立即将该行置为 `state = 'ended', blocked = 0, last_seen_at = datetime('now')`，返回变更列表以便 IPC 广播 `agent.sessionEvent` (`stop`) 通知前端秒级熄灭。
  - 触发时机：由 `AppDelegate` / `ProviderStore` 的轻量定时巡检（仅当存在活跃记录时每 5 秒检查一次，无活跃记录时零开销）以及收到新事件/查询前执行。
- 超时兜底窗口（针对未携带 `owner_pid` 的孤儿记录）：
  - `state = 'running'` 且无 `owner_pid`：超过 5 分钟无新事件回落 `ended`；
  - `state = 'idle'` 且 `owner_pid` 存活：保持 `idle` 直至进程退出或超过 30 分钟无交互自动降级隐藏（避免开着空终端一整天永远挂在实时带）。

---

## 3. macOS 原生 `FSEvents` 驱动近实时增量扫描

### 3.1 目录监听与防抖（`LocalLogDirectoryWatcher`）
- 在 `Sources/TokenMeterCore/` 新增基于 macOS CoreServices `FSEventStream` 的目录监听器（遵循只读数据源红线，只监听不写入）：
  - 监听所有已启用且目录存在的 `scan_roots`（包括 `root_path` 与 `auxiliary_path`，例如 `~/.claude/projects`、`~/.codex/sessions`、`~/.local/share/opencode`、`~/.omp`、`~/.qwen` 等）。
  - 使用 `kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer` 与 `latency = 0.5s`，配合 **1.5 秒尾沿防抖（debounce）** 合并高频流式写入。
  - 当检测到某目录下的文件发生创建/修改/重命名时，定位受影响的 `scan_roots.id` 集合，**仅对这些受影响的 root 触发异步增量扫描**，扫完且确实写入/更新了事件后立即通过 `ipcServer.broadcastDataChanged()` 推送通知 Electron 与菜单栏刷新今日摘要。
  - 当用户在设置里启停某个 Agent 或扫描目录时，自动重新同步监听路径集合。
- 原有 `AppDelegate.scheduleRefreshTimer` 保留作为**低频兜底对账 + 额度快照刷新**，确保即使某个外部路径发生目录重建或符号链接变化也能自愈。

### 3.2 增量 Rollup 与无变更短路（性能优化核心）
- 修改 `LocalAgentScanner.scanBatch` 与 `RollupBuilder`：
  1. **无变更短路**：每个 root 扫描返回实际变更集（受影响的 `sessionIds: Set<Int64>` 与 `usageDates: Set<String>`，以及是否有新事件/删除/重投影）。若本批所有 root 均无任何文件变化（`changed == false`），**直接跳过 `flattenRootSessionKeys()` 与 rollup 重建**，零写锁开销。
  2. **按范围增量更新 Rollup（`RollupBuilder.rebuildIncremental(sessionIds:usageDates:)`）**：
     - `session_rollup`：仅 `DELETE + INSERT` 受影响的 `session_id` 集合（含主会话及关联子会话）；
     - `daily_rollup` 与 `daily_active_sessions`：仅 `DELETE + INSERT` 受影响的 `usage_date` 集合（通常只是今天 1 天！）。
     - 保留 `rebuildAll()` 给全量重建（`fullRescan`）、定价变更重投影及跨时区校正使用，并通过单元测试断言 **增量更新结果与 `rebuildAll()` 完全逐行一致**。

---

## 4. Electron 侧联动契约（供后续 Electron 开发落地）

1. `overviewRepository.ts` 的 `sessionRail`：
   - 识别 `live.lstate IN ('running', 'idle')` 并在 SQL `ORDER BY` 中将活跃会话（`blocked` / `working` / `idle`）优先置顶，修复 `/resume` 旧会话被 `LIMIT` 截断问题；
   - 补全 `source_kind` 映射表（纳入 `dsh_jsonl` 及所有已支持 Agent）；
   - 将 `ActivityRow` 的活跃状态清晰投影为 `'blocked' | 'working' | 'idle' | 'ended'`，与四态 UI 一一对应。
2. `ipc.ts` 转发 `agent.sessionEvent` 时同步传递 `idle` 与 `stop` 动作，支持前端百毫秒级就地翻卡。

---

## 5. 跨端语言设置契约（`appLanguage`）

为支撑本版多语言功能，在统一设置存储中新增 `appLanguage` 字段（单一真相源，与 `displayCurrency` 同路径持久化）：

- **取值枚举**：`'system'`（默认，跟随操作系统语言）| `'zh-CN'` | `'en'`；
- **Swift 端**（`Sources/TokenMeterCore/SettingsModels.swift`、`SettingsStore.swift`、`TokenMeterDatabaseSchema.swift`）：
  - `app_settings` 为单行表（`id = 1`），幂等迁移新增 `app_language TEXT NOT NULL DEFAULT 'system'`（`CHECK` 允许 `system | zh-CN | en`）；
  - `SettingsSnapshot` 与 `SettingsPatch` 暴露 `appLanguage: AppLanguage`（默认 `.system`），JSON 字段名 `appLanguage`。
- **Electron 端**（`Electron/src/main/settingsRepository.ts`、`Electron/src/renderer/stores/settingsStore.ts`）：
  - 读写同一 `app_settings.app_language` 列；写入时须在同一事务内同步更新 `settings` 表的版本标记 `appSettings.revision`（`value_json = 'null'`、`value_type = 'json'`、按全局版本序列递增），再通过 `settingsChanged` IPC 通知 Swift，使主窗口与菜单栏弹窗/右键菜单/通知即时切换至同一语言。
- **菜单栏弹窗同步**：Swift 菜单栏 Popover、热力图详情、右键菜单与额度通知已接入统一 `MenuBarStrings` 本地化（并同步 2.5 主题 14 色板）。

---

## 6. 验证标准

- `swift test` 全量通过，新增单元测试覆盖：
  1. `AgentHooksInstaller` 新映射验证（`Stop` → `idle`、`PreToolUse` → `heartbeat`、`SessionEnd` → `stop`）；
  2. `LiveSessionStore` 四态流转（`start` → `working` → `blocked` → `working` → `idle` → `ended`）与 `reapDeadProcesses`（模拟存活 `true` / 退出 `false` / `EPERM`）；
  3. `RollupBuilder.rebuildIncremental` 与 `rebuildAll()` 在多日、多会话、含子代理与未知价格事件下结果 100% 逐行一致；
  4. `LocalAgentScanner` 无文件变更时跳过 rollup 重建；有单文件追加时准确返回受影响日期/会话并触发增量刷新；
  5. `LocalLogDirectoryWatcher` 在临时目录写入 `.jsonl` 后经防抖在预期时间窗内回调对应 rootId；
  6. `SettingsStore` 对 `appLanguage` 的默认值、迁移兼容与读写往返测试。
