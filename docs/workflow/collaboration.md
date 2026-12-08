# Orca 多角色协作规范

本文定义 TokenMeter 在 Orca 环境下的多角色编排方式、操作细则与需求收口流程。

## 1. 角色分工总览

| 角色 | 所在对话 | 职责边界 | 角色约定 |
|---|---|---|---|
| **产品经理 / 主协调器（PM）** | 主对话（新开仓库默认身份） | 与用户辩论方案、定范围与验收标准、维护 `docs/` 与 `.orca-dispatch/`、派单编排与只读核验；**严禁直接改业务代码/样式/测试/依赖/脚本** | [AGENTS.md](../../AGENTS.md) |
| **UI/UX 设计师** | 按需拉起 | 视觉系统、Design Tokens、页面/组件交互方案、可交互 HTML 原型或 Pencil 稿、深浅双主题与可访问性 | [roles/designer.md](roles/designer.md) |
| **Electron 桌面端开发** | 按需拉起 | `Electron/` 渲染层（React + TS + Tailwind v4 + shadcn/ui + uPlot）、Main 进程仓库/IPC 与 Vitest 测试 | [roles/electron-dev.md](roles/electron-dev.md) |
| **Swift / Apple 端开发** | 按需拉起 | `Sources/` macOS 菜单栏与本地索引器、`Tests/` 以及 `Apple/` iPhone/iPad/WidgetKit | [roles/swift-dev.md](roles/swift-dev.md) |
| **Go CLI & 同步开发** | 按需拉起 | `CLI/`、`internal/`、`cmd/token-meter-relay/`、跨平台采集、额度查询、配对加密与中继 | [roles/go-cli-dev.md](roles/go-cli-dev.md) |

> **轻量原则**：并非每轮需求都要把 4 个下游角色全部拉起。只拉起本轮实际需要的角色（例如纯桌面 UI 改造通常只需「UI/UX 设计师 + Electron 桌面端开发」）。打包、脚本或 CI 改动如量小可由对应主责开发顺带承接，无需单独常驻 DevOps 角色。

## 2. 单轮需求生命周期

1. **先查后辩（PM ↔ 用户）**
   - 先读 [docs/README.md](../README.md) 及本轮涉及的权威契约文档与少量关键入口代码。
   - 贯彻**反迎合原则**：对高复杂度、低收益、过早抽象或破坏现有口径的提议直接提出反对与替代方案，与用户辩论敲定最小可行边界。
2. **契约与方案落盘（PM）**
   - 若涉及跨端数据结构、统计口径、IPC、同步协议或全站设计规范变化，先在 `docs/` 下形成或更新对应文档，确认后再拆单。
   - 使用 [spec-template.md](spec-template.md) 将派单任务写入 `.orca-dispatch/<YYYYMMDD>-<role>-<slug>.md`（该目录已被 `.gitignore` 忽略）。
3. **编排派单与原子提交（PM → 下游 Worker）**
   - 按第 3 节规范通过 Orca `orchestration` 拉起下游对话，并等待回报。
   - 多角色并行仅用于**无文件写入冲突**的独立任务（如设计出稿与后端排查，或不同端目录 `Electron/` 与 `CLI/`）；存在前后依赖时串行推进。
   - 下游在完成任务并跑通必跑验证命令后，**仅精确 `git add` 自己负责改动的文件**执行本地 `git commit`（严禁 `git add -A` / `git add .` 误打包其他并行改动，默认不 `git push`），随回报提供 commit hash 与真实命令输出。
4. **交付审查与事实核验（PM）**
   - 下游回报 `worker_done` 后，PM 必须执行只读核验命令（见第 5 节），核对 `git status`、`git show --stat <commit>`、真实测试/构建输出及运行效果（UI 改动需看实际页面或截图）。
   - 发现偏差、漏测或违反组件库/契约红线时，直接复用原下游对话派发返工，按第 3.2 节「一需求点一 Commit」规则合并进原提交，PM 绝不下场代改代码。
5. **文档同步与收口全关（PM → 用户）**
   - 调试验收通过后，PM 同步更新受影响的权威文档（如 `docs/roadmap.md`、数据/协议契约、设计规范或 `README.md`）并完成文档提交。
   - 提醒用户检查提交记录并按需执行 `git push` 或合并（默认不主动 `git push`，除非用户明确要求或验收必须依赖远端环境）。
   - 本轮需求收口后，**由用户关闭本轮整批对话（含所有下游与 PM 自身）**；开启下一轮需求时新开主对话即可。

## 3. Orca 编排操作细则

执行任何编排命令前，先确定当前会话的 Orca 可执行文件（优先 `$ORCA_CLI_COMMAND`，否则 `orca`），并加载版本匹配的指南：

```bash
<ORCA> skills get orchestration
```

### 3.1 启动下游 Worker

默认在本机同一工作区启动，通过 `--spec-file` 传入落盘 Spec（禁止用 heredoc `<<` 拼接长文本），并强制带 `--keep-open` 保活：

```bash
<ORCA> orchestration worker-start \
  --environment local \
  --worktree current \
  --agent <agent_id> \
  --keep-open \
  --task-title "<角色：简短任务名>" \
  --spec-file .orca-dispatch/<spec-file>.md \
  --json
```

- **原生聊天优先**：Orca 会按该 Agent 的 Chat 设置以原生聊天拉起；如需指定模型与推理深度，补充 `--model <model_id> --effort <level>`（可用 `<ORCA> agent installed --json` 和 `<ORCA> agent models --agent <id> --json` 实时查询本机可用列表）。
- **强制重命名所有保活对话标签（硬性要求）**：
  - 凡是通过 `--keep-open` 保活或编排拉起的下游对话，**启动后必须立即显式重命名**，禁止保留默认/自动生成的无意义标题（方便用户在标签栏、侧栏和 Session History 中一眼区分角色与任务）。
  - 统一命名格式：`角色：任务简称`（例如 `设计：桌面端侧栏与卡片改版`、`Electron：落地新版总览页`、`Swift：菜单栏状态同步`、`Go：多机额度聚合`）。
  - 启动时先传 `--task-title "<角色：任务简称>"`，拿到回执后按对话类型立刻执行重命名：
    - **原生聊天（Chat）**（使用回执或 `<ORCA> agent list --json` 中的 `orcaSessionId`）：
      ```bash
      <ORCA> chat rename --session <orcaSessionId> --name "<角色：任务简称>" --json
      ```
    - **终端（Terminal）**（使用回执中的 `terminal_handle`）：
      ```bash
      <ORCA> terminal rename --terminal <terminal_handle> --title "<角色：任务简称>" --json
      ```
  - 建议 PM 在本轮需求明确后，也顺手用 `<ORCA> chat rename --name "PM：<需求简称>" --json` 命名自身主对话。
- **工作区隔离策略**：
  - 常规单需求单分支、且下游写入范围不重叠时，使用 `--worktree current`，减少合并摩擦。
  - 仅当多个并行开发会修改同一批文件、或用户明确要求隔离实验时，才使用 `--worktree new-child --name <short-name>`。
- **复用而非重开**：下游通过 `--keep-open` 保活后，若验收不通过或有增量微调，优先用 `<ORCA> orchestration send` 向该 worker 继续派发修改说明，保留上下文并避免标签爆炸。
- **事件驱动，严禁轮询**：派单完成后直接结束当前回合，等待 Orca 自动唤醒；绝不写 `sleep` 或循环 `check` 脚本轮询状态。

### 3.2 Git 提交粒度规则（一需求点一 Commit）

- **首次完成某需求点**：跑通验证命令 → 精确 `git add <改动文件>`（严禁 `git add -A` / `git add .`）→ 本地 `git commit -m "..."`，默认不 `git push`。
- **同一需求点的二次追改 / 返工**（目标：一个需求点只保留 1 个干净 commit，不堆叠 `fix / fix2` 碎提交）：
  1. **原提交尚未 `push` 且正好在 `HEAD`**（最常见）：精确 `git add <改动文件>` 后执行 `git commit --amend --no-edit`（若需求边界变化则用 `git commit --amend -m "..."`），直接合入同一个 commit；
  2. **原提交尚未 `push` 但中间已夹杂其他需求点提交**：精确 `git add <改动文件>` 后执行 `git commit --fixup <原commit>`，本轮收口前再统一 `git rebase -i --autosquash` 合并，避免误改写无关提交；
  3. **原提交已经 `push` 到远端**（例如为了触发 CI / 流水线打包验收而推送）：
     - **仅限个人功能分支**（严禁对 `main`、`master` 或共享/受保护分支强推）；
     - 强推前**必须先执行安全核查**：先 `git fetch`，比对本地原提交与远端跟踪分支（如 `git log --oneline <原commit>..@{u}`），确认远端没有多出他人或其他设备推送的提交、本次 `amend` 不会覆盖或丢弃任何额外内容；
     - 确认安全后，一律使用 `git push --force-with-lease`（严禁裸 `git push --force`）；若发现远端已有额外提交或存在任何覆盖风险，**立即中止并向用户汇报**。
- **何时执行 `git push`**：默认不 `push`；仅在用户明确要求，或验收必须依赖远端 CI / 流水线打包查看效果时推送对应功能分支。

## 4. 角色与 Agent / 模型选型建议

本机已安装的 Agent 与模型可能随时间变化，选型遵循**「能力匹配 + 尊重用户偏好」**，具体 ID 以 `<ORCA> agent installed` / `<ORCA> agent models` 实时查询结果为准：

| 场景 / 角色 | 推荐特质 | 常见搭配参考 |
|---|---|---|
| **PM / 主协调器** | 长上下文推理、架构权衡、严守边界 | 用户当前主对话模型（高推理档位） |
| **UI/UX 设计师** | 审美与排版控制强、擅长 HTML/CSS 原型与 Pencil 设计 | 强前端视觉与设计模型（如 Gemini / Claude 旗舰，按用户偏好） |
| **Electron / Swift / Go 开发** | 代码准确度高、擅长大代码库定位与单测修复 | Codex / Claude Code（中高推理档位，按用户默认或显式指定） |
| **快速只读调研** | 无需拉起 Orca Worker，直接由 PM 使用内置只读子代理或只读命令完成 | 轻量快速模型 |

> 若用户已明确指定某角色使用的 Agent 或模型，以用户指定为准；未指定时默认沿用适合该任务的本机常用 Agent，不要擅自猜测未安装的 CLI。

## 5. PM 只读核验常用命令

下游宣称完成后，PM 按改动范围执行对应只读验证命令核验（以真实输出为准）：

```bash
# 改动范围、提交记录与洁净度核对
git status
git log -n 5 --oneline
git show --stat <commit>
git diff --stat

# Electron 桌面端
npm run typecheck --prefix Electron
npm test --prefix Electron
npm run build --prefix Electron

# Swift（macOS 菜单栏 & 本地索引器 & Core）
swift test

# Go（CLI / 同步 / 配对 / 中继）
go test ./...

# 定价脚本（涉及 scripts/ 定价逻辑时）
python3 -m unittest discover -s scripts -p 'test_*.py'
```

## 6. 收口检查清单

宣布本轮完成、提示用户可关闭整批对话前，PM 逐项核对：

- [ ] 所有验收项均有真实命令输出、测试结果或可视化截图/实测证据支撑
- [ ] 无遗留调试垃圾文件、未计划的跨端破坏或违背组件库/隐私红线的改动
- [ ] 受影响的权威文档（契约、口径、设计说明、`docs/roadmap.md` 等）已同步更新
- [ ] `.orca-dispatch/` 临时文件未被 `git status` 跟踪
- [ ] 已向用户清晰汇报改动摘要、关键 commit 列表与验证证据（是否 `git push` 或合并由用户决定）
