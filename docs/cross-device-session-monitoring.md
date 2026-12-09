# 跨设备零侵入会话状态监控：行业调研与演进方案

> 本文档记录 TokenMeter「活跃会话状态监控」的技术调研与后续演进设计，用于指导未来打破「仅本机 + 强依赖 Hook 注入」的局限，实现跨 Mac / Linux / Windows 多设备的零配置活跃会话感知。现行本机四态状态机与 `FSEvents` 增量扫描契约仍以 [realtime-session-scanning.md](realtime-session-scanning.md) 为准，多设备基础同步口径以 [device-sync.md](device-sync.md) 为准。

---

## 1. 现状痛点与根因

1. **多设备同步协议未覆盖活跃会话**：当前 Go 同步协议（`CLI/network.go`）只传输按日用量快照（`/v1/snapshots`）、5 分钟用量与额度历史（`/v1/history`）和设备活动计数汇总（`activity`）。`live_sessions` 表仅存在于各自本机 SQLite，因此多机用户（如 `MacBook Pro` + Linux 服务器集群）在桌面端看不到远端机器正在运行的对话。
2. **文件级监控（`FSEvents`）解决的是入账延迟，无法证明会话存活**：日志监听能把新落盘的 Token 秒级刷进账本，但当对话进入等待回复或思考空窗期，文件不再写入，单靠时间戳退化（如 10 分钟无写入即判 `ended`）会把仍在打开的会话误判为已结束。
3. **Hook 注入覆盖面有限且侵入配置**：修改 `~/.claude/settings.json`、`~/.codex/hooks.json` 只能覆盖提供生命周期 Hook 的少数 CLI Agent；对 Antigravity、OpenClaw、Hermes 以及未配置 Hook 的远端 Linux 机器均失效，且在自定义配置路径（如 `CLAUDE_CONFIG_DIR`）或跨平台环境下维护成本高。

---

## 2. 行业方案调研（2026）：宿主型 vs 旁观型

调研主流 AI 编程工具（OpenAI Codex、T3 Code、Zed / OpenCode、Orca、Rex、Herdr、Claude Code 及社区监控工具）后，现代对话状态监控可分为 4 条技术路线，能否采用取决于产品处于**「宿主型（Host）」**还是**「旁观型（Observer）」**：

| 路线 | 代表实现 | 核心机制 | 侵入性 | 能否直接用于 TokenMeter |
| --- | --- | --- | --- | --- |
| **1. 原生协议直连（JSON-RPC / ACP）** | **OpenAI Codex**（`codex app-server`）、**T3 Code**（`t3 serve`）、**Zed + OpenCode**（ACP） | 宿主直接启动并托管 Agent 进程，通过 `stdio` / WebSocket 双向 JSON-RPC 2.0 订阅 `thread/started`、`turn/started`、`turn/completed`、`session/update`（含 `usage_update`）及审批中断请求。 | 零 Hook（协议内建） | **不可直接照搬**。`stdio` / App Server 会话具有进程独占所有权，仅适用于亲自拉起并控制对话界面的宿主。 |
| **2. 终端状态协议（`OSC 7501`）** | **Rex**（libghostty）、**Orca**、**Herdr**、**Ghostty** | 2026 年由 Mitchell Hashimoto 推动的 Program Status Protocol：Agent 向 PTY 输出 `ESC ] 7501 ; state=working\|blocked\|idle\|done ...`，宿主终端直接解析状态。**Orca** 在此基础上采用「原生协议 + PTY/OSC 7501 + 本地 Hook」多源优先级裁决。 | 零 Hook（终端层拦截） | **不可直接照搬**。TokenMeter 不接管用户终端或远端 tmux，旁观进程无法窃听其他终端的 PTY 字节流。 |
| **3. 原生 OpenTelemetry（OTLP）** | **Claude Code**（`CLAUDE_CODE_ENABLE_TELEMETRY=1`） | Agent 原生作为 OTLP 客户端，将指标、结构化事件与（Beta）Trace 推送至 Collector。 | 需配环境变量，无需脚本注入 | **仅作可选增强**。各家 Agent 支持度尚不统一（Antigravity、OpenClaw、Hermes 等未统一支持 OTLP）。 |
| **4. OS 进程发现 + 会话库/日志关联** | `abtop`、`codex-sessions` 等旁观式监控器 | 定时扫描 OS 进程树（PID / 命令 / `cwd`），关联各 Agent 本地存储（Codex `state_5.sqlite`、Antigravity `conversations/*.db`、Claude JSONL、OpenCode SQLite 等）与最近写入活跃度。 | **零配置、零 Hook** | **最契合 TokenMeter**，天然跨 macOS / Linux / Windows，适配多设备后台采集守护进程。 |

### 关键架构结论

- TokenMeter 的产品定位是**跨设备纯旁观者（Observer）**：用户无需改变工作流、无需把对话搬进 TokenMeter 就能统计全部终端、IDE 与服务器上的消耗。
- 因此，TokenMeter 不能照搬宿主型方案（`codex app-server` / ACP / `OSC 7501`），而应以**「零侵入进程与账本关联」为全平台默认底座**，把 Hook / OTLP / 宿主只读接口作为**可选高精度增强层**。

---

## 3. 目标架构：两层无侵入混合 + 跨设备轻量同步

### 3.1 底层默认：Go 守护进程级「进程发现 + 账本活跃度关联」（全平台零 Hook）

将活跃会话探测统一下沉到跨平台 Go `token-meter` 守护进程（macOS / Linux / Windows 复用一套逻辑）：

1. **轻量进程巡检（每 5–10 秒）**：
   - 枚举本机存活的已知 Coding Agent 进程（`claude`、`codex`、`agy` / Antigravity、`opencode`、`openclaw`、`hermes`、`grok`、`qwen` 等）及关键属性：PID、可执行标识、工作目录 `cwd`（解析 Git 主仓库显示名，沿用与桌面项目归并一致的规则）。
   - 排除自身进程、无关浏览器/系统服务，以及已退出的孤儿进程。
2. **会话库 / 日志活跃度关联**：
   - 将存活进程按 `(agent_kind, 主仓库/cwd)` 关联到该机器最近写入的会话记录（如 SQLite WAL / JSONL mtime / 最新 `usage_events` 时间戳），提取主模型与本会话近期 Token/估算花费（若可归属）。
3. **统一无侵入三态判定**：
   - **`working`（运行中）**：进程存活 **且** 对应会话日志/库在最近 `60s` 内有新写入（或存在活跃 CPU/子进程活动信号）。
   - **`idle`（开启待命）**：进程存活，但超过 `60s` 无新日志写入（彻底解决「对话停下来等用户输入超过 10 分钟就被误判已结束」的问题）。
   - **`ended`（立即消失）**：对应 PID 退出即刻移除，不再等待长超时。

### 3.2 增强层（可选叠加，高优先级覆写）

当某台机器存在更精确的状态信号源时，按优先级覆写底层推断状态（无配置时自动回退至底层，不报错、不强迫注入）：

1. **原生 Hook 上报**（如 macOS 本机已开启的 Claude Code / Codex Hooks）：补充底层进程扫描无法识别的 **`blocked`（等待审批 / 提问阻塞）** 状态，并将延迟从 5–10 秒压缩到毫秒级。
2. **专用会话索引**（如 macOS `AntigravityConversationIndex`）：准确识别 IDE/CLI 多对话窗口可见态。
3. **未来扩展槽位**：
   - **本地只读 OTLP 接收器**（可选开启 `127.0.0.1` 端口，零脚本接入支持 OpenTelemetry 的 Agent）；
   - **宿主只读桥接**（可选对接本机运行的 Orca / Rex / Herdr 暴露的只读状态，避免重复注入 Hook）。

### 3.3 跨设备轻量同步协议扩展（草案）

严守 [device-sync.md](device-sync.md) 隐私红线——**原始对话内容、命令、完整文件系统路径、API Key 绝不出来源设备**。

- **传输字段（仅脱敏元数据）**：
  - `deviceId` / `deviceName`
  - `sessionKeyHash`（仅用于去重与稳定 UI key，不暴露原始敏感标识）
  - `agentKind`（如 `codex`、`claudeCode`、`antigravity`、`openclaw`、`hermes`）
  - `projectLabel`（仅脱敏后的主仓库名/末级目录名，不含完整路径）
  - `primaryModel`（可选）
  - `state`（`working` | `blocked` | `idle`）
  - `evidenceSource`（`hook` | `process` | `log`，便于 UI 克制提示精度）
  - `lastActivityAt`（RFC 3339 秒级时间戳）
  - `observedAt`（来源节点采样时间戳）
- **同步与防陈旧策略**：
  - 挂接在既有 mTLS 双向认证通道（如扩展 `/v1/status` 轻量载荷或新增 `/v1/live-sessions` 只读端点），仅在桌面端总览打开或菜单栏展开时按 15–30 秒节奏向在线 peer 增量拉取（不给公网中继制造后台高频空转流量）。
  - 节点离线或 `observedAt` 超过 TTL（例如 90 秒）时，消费端自动将对应远端会话标记为陈旧并隐藏，防止远端断网后在总览留下“僵尸活跃卡”。
- **向后兼容**：旧版远端 `token-meter` 不支持该字段/端点（返回缺失或 404）时静默跳过，完全不影响既有日汇总、5 分钟历史与额度同步。

---

## 4. 建议分阶段落地路线

本能力与当前桌面端 UI 重构解耦，建议在 UI 体验稳定后单独立项分两步交付：

| 阶段 | 范围 | 核心交付与验收 |
| --- | --- | --- |
| **Phase A：Go 守护进程跨平台进程探测 + 协议扩展** | `CLI/`、`internal/`、`docs/device-sync.md` | 实现 macOS/Linux/Windows 进程发现与活跃度关联；扩展只读端点与 TTL 清理；兼容旧版 peer；全量 `go test ./...` 通过。 |
| **Phase B：Electron 总览跨设备活跃带 + 精度标注** | `Electron/src/` | 总览页「活跃会话」移除 `仅本机` 限制，按设备展示全部在线节点活跃会话卡片（可按设备筛选与隐藏空闲卡），与本地 Hook 状态去重融合。 |
