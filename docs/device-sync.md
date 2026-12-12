# TokenMeter 设备与命令行

macOS、Windows 和 Linux 上的 `token-meter` 都能采集、保存、转发和查询用量。每个节点都有自己的 SQLite 和 Ed25519 设备身份，可以在其他节点离线时提供已同步的数据。macOS 弹窗按当天列出各机器、Agent 和模型的 Token、花费和缓存命中率。至少两台有消耗才显示「机器」。「模型」合并所有已同步设备的同名模型，「合计」包含当天的全部模型。悬停在未计价提示上可查看涉及的模型及条数。缓存命中率按已记录的输入 Token 加权。主界面的「设备」页可查各机器的累计和历史明细。原有总览、项目与会话页展示本机明细。

macOS 菜单栏的今日数字、弹窗头部的今日用量、总计、本月、本周和月历都按本机保存的全部设备用量统计。本月和本周算至今天，本周从周一开始。今日或月历日期的会话数仅在来源覆盖完整时显示。

弹窗的 Agent 和模型各默认显示前五项。超过五项时，点相应表头即可展开或收起。两个列表可以同时展开，各自记住选择。点弹窗底部的齿轮可直接打开主窗口的设置页。在「菜单栏外观 → 峰/谷标识」可分别控制顶部菜单栏的标识和菜单栏弹窗中的峰谷时段。

## 安装和启动

使用当前系统与 CPU 对应的 `token-meter-<darwin|linux|windows>-<amd64|arm64>` 可执行文件，Windows 文件带 `.exe`。将它命名为 `token-meter` 或 `token-meter.exe` 并放进 PATH。源码构建使用 `go build -trimpath -o token-meter ./CLI`，Go 版本见仓库根目录的 `go.mod`。Mac 应用包内的入口是 `Contents/MacOS/token-meter`。

```sh
token-meter scan
token-meter usage
token-meter service install
token-meter service status
```

在运行 Agent 的账户下安装，采集根默认随该账户的主目录。`--home` 和 `--state` 是全局参数，写在子命令之前。自定义来源可执行 `token-meter config openclaw /path/to/state` 或 `token-meter config hermes /path/to/profile`。OpenClaw 也支持 `OPENCLAW_STATE_DIR`，Hermes 支持 `HERMES_HOME`。容器部署可将来源目录只读挂载给运行 CLI 的账户。

| 系统 | 常驻方式 |
| --- | --- |
| Linux | root 安装为 systemd 系统服务。普通用户安装为用户服务，同时用 `loginctl enable-linger` 设置退出登录后运行和下次开机启动。 |
| macOS | 默认安装为用户 LaunchAgent，登录后启动。若需在登录前提供查询，先由该用户执行 `service install`，再以管理员权限运行下方命令，将任务切换为以原用户运行的 LaunchDaemon。 |
| Windows | 使用任务计划程序的启动触发器，以安装用户的 S4U 身份运行，仅使用本机文件权限。注册开机触发器需要相应的管理员权限。 |

```sh
sudo /Applications/TokenMeter.app/Contents/MacOS/token-meter \
  --home "$HOME" --state "$HOME/.token-meter/node" service install-boot "$(id -un)"
```

系统级 Mac 任务可用同样的用户参数执行 `service status-boot USER` 或 `service uninstall-boot USER`。

`service uninstall` 停止并注销本用户的常驻任务，数据保存在原设备上。

## 更新

- **设备服务与 CLI**默认在启动时和每六小时检查 GitHub Releases 的最新正式版。在线设备发现较新版本且发行版含本机系统与架构对应的 CLI 资产时，会校验 GitHub 提供的 SHA-256 并运行候选程序自检，再原子切换活动版本。监督进程启动新版本并保留前一版供启动失败时回退。同一数字版本的正式版高于 `-dev` 构建。GitHub 请求失败时，常驻服务会在下一轮重试。使用 `token-meter update` 可立即检查，使用 `token-meter config auto-update false` 可关闭自动检查。
- **macOS 桌面 App**在启动时检查新版，检查间隔至少 24 小时。新版可从菜单栏右键菜单安装，App 会下载对应架构的 ZIP、校验 SHA-256、替换应用并重启。随包分发的 `TokenMeterIndex` 随 App 一起更新。

正式发行版从同一个 Git 标签构建 macOS 应用包和独立 CLI。桌面应用和采集器都通过包内资源读取检查，发布工作流核对所有资产的 SHA-256 后才将 Release 公开。使用本机证书签名的 Mac 安装受[签名更新规则](distribution.md#本机签名)保护。[发布工作流](../.github/workflows/release.yml)

## 连接两台设备

1. 一台设备打开「设备 → 添加设备 → 创建邀请」，或在终端运行 `token-meter pair`，获取有效期十分钟的 12 位配对码。
2. 在手机或 iPad 打开「设备 → 添加设备」，输入或粘贴配对码。在桌面选择「输入配对码」进入输入框。命令行运行 `token-meter pair --join`，可按提示粘贴配对码或邀请链接。
3. 两边核对设备名称、连接类型和校验码。双向同步需要两端确认配对。用于查询用量的连接（CLI 用 `token-meter pair --role viewer`）只需来源设备确认配对。配对完成即建立连接，设备身份保存在本机，后续自动重连。

即使双方都处在路由器后面，也可以通过各自的出站 HTTPS 连接配对。普通用户无需填写网关、端口、公钥或 IP。已有可达的私网地址时优先直连，直连不可用时通过公网中继转发端到端加密的连接。中继只保存临时会合信息，能看到连接的地址、时间和流量大小。用量副本保存在已授权的设备。[公网中继协议与部署](relay.md)

「设备」可解除本机的配对授权。命令行用 `token-meter peer list` 或 `token-meter peer list --json` 查看已授权设备，`token-meter peer remove ID` 撤销一台设备。撤销会阻止后续访问，对方已经收到的历史副本仍保存在其设备上。

`token-meter usage --via any` 向可读取的在线节点查询，当前端点不可达时尝试下一台。普通 `usage` 直接读本机副本。`usage --host ID --from YYYY-MM-DD --to YYYY-MM-DD --json` 可查询某台机器的日期范围。`local` 指实际响应请求的机器。

## 数据口径

- **OpenClaw** 读取 `agents/*/sessions/` 的活动会话、重置和删除归档（支持 Zstandard），以及 2.0 的 `agents/*/agent/openclaw-agent.sqlite`。迁移到 SQLite 后，`agents/*/session-sqlite-import-archive/` 保留的原会话可补齐历史。正式的会话压缩检查点也会保留主记录已经移除的请求。按供应商响应 ID 或原会话内的记录去重，同一请求优先使用 SQLite，其次是常规会话及其归档，最后采用检查点。计入未缓存输入、输出、缓存读写。优先采用来源记录的正数费用，否则尝试 TokenMeter 的模型价格，无法定价的请求单独计数。活动日志增量读取，归档在文件大小、修改时间或定价表变化时重新核算。[OpenClaw 会话存储](https://docs.openclaw.ai/reference/session-management-compaction/schema) 会话冷归档按记录范围与校验和读取。Brotli 压缩的运行轨迹提供模型完成时的用量，沿用同一去重口径。
- **OpenClaw 历史保留** 已采集的请求保存在设备账本中。退役 Agent、轮转日志或压缩会话后，既有用量继续计入原来的日期。再次读到同一请求时按请求标识去重，来源对 Token 或费用的修订仍可上调或下调账目。
- **OpenClaw 消息投递** `delivery-mirror` 是写回会话的消息投递副本，用量统计排除这类事件。[OpenClaw 源码](https://github.com/openclaw/openclaw/blob/main/apps/android/app/src/main/java/ai/openclaw/app/chat/ChatModels.kt)
- **OpenClaw 调用 Codex 时**，一轮对话可以包含多次模型请求。设备服务从各 Agent 专属的 `agent/codex-home/sessions` 和 `archived_sessions` 读取逐次用量，按请求发生的日期、模型和上下文大小计价。缓存读取从总输入中拆出，推理 Token 已包含在输出中。同一请求出现在多份日志时只计一次。OpenClaw 的运行记录和聊天记录可能只保存该轮某一次请求的用量；逐次记录缺失时，只计能够核实的部分。轮次之间通过线程和轮次标识关联。同步到其他设备的仍是按日汇总。
- **Hermes Agent** 读取 `state.db` 以及 `profiles/*/state.db` 的 `session_model_usage`，按模型消耗计入并补足会话总账中尚未分配的差额。重扫覆盖已采集的累计值。Hermes 的这些计数按会话聚合，跨日会话归在开始日。已记录的实际费用优先于估算。账本缺少费用时，按可由累计 Token 确定的模型费率补算 API 等值。在运行 Hermes 的账户下，当独立 Codex 登录不可用时，使用 `hermes usage --provider openai-codex --json` 读取可确认账号的 Codex 额度。同一个登录跨设备归并，Token 和费用继续归在 Hermes Agent。额度采集使用 Hermes 的默认目录或 `HERMES_HOME`。[Hermes 官方统计实现](https://github.com/NousResearch/hermes-agent/blob/v0.23.4/agent/insights.py) · [Hermes 额度命令](https://hermes-agent.nousresearch.com/docs/reference/cli-commands#hermes-usage)
- **Linux / Windows 上的 Codex** 读取 `~/.codex/sessions/` 和 `~/.codex/archived_sessions/`（支持 `CODEX_HOME`）的独立 Codex 运行记录，包括 T3 Code 使用 Codex 时写入的记录。按实际请求日期与模型汇总，去重常规记录与归档副本。
- **Codex 模型归属** 独立 Codex 和 OpenClaw 内的 Codex 都可能先写用量，再写同一轮的模型上下文。采集器用该轮的模型上下文补齐缺失的模型名，并按请求发生时的用量计价。缺少可归属的模型信息时，费用保留为未知。
- **Linux / Windows 上的 Grok Build** 由设备服务读取本机会话。已保存的日志会在扫描时补入历史，并随设备快照同步。[Grok Build 数据口径](data-source-contracts.md#grok-build)
- **Linux / Windows 上的 Antigravity** 由设备服务读取 `~/.gemini/antigravity-cli/conversations/<会话 ID>.db` 与 `~/.gemini/antigravity/conversations/<会话 ID>.db`，包含 Orca 在该设备上启动的 `agy` 会话及 Antigravity 2.0 桌面会话。设备之间同步按日用量汇总。[Antigravity CLI 数据口径](data-source-contracts.md#antigravity-cli)
- **Mac 已有 Agent** 由随应用分发的 `TokenMeterIndex` 使用原有采集器、开关和价格库写入本机账本。设备服务复用按日汇总。Windows 独立 CLI 除 OpenClaw 和 Hermes Agent 外，也直接采集本机的独立 Codex、Grok Build 和 Antigravity 会话库。
- **账户额度** 来自供应商读数。OpenClaw 提供窗口时通过 `openclaw status --usage --json` 获取。各系统由 CLI 按本机配置查询账户并发布额度快照，退出菜单栏后继续运行。主动查询使用 `token-meter quota-refresh`，也可在命令后指定供应商 ID。桌面从后台快照显示读取时间、查询失败原因、剩余窗口及已报告的余额。没有上游窗口时仍可查看推理 Token、缓存及已知费用。支持手动别名的供应商可以在各机执行 `token-meter account PROVIDER SAME_ALIAS` 关联同一订阅，该账户显示最后一次读数。按设备区分未经关联的账户，积分按提供单位的供应商分开统计。认得出官方登录时按哈希自动合并：Codex 用本机登录的账号标识和主体，Claude 用组织标识；原文账号号和令牌不落库。哈希不同就不合并，即便别名或邮箱相同。邮箱只作显示名，记在账号身份里，不写入额度缓存。支持手动别名的来源也可使用供应商页的设备账号名称（`~/.token-meter/window-accounts.json`）。网关用量不自动算进官方额度。窗口内用量和整窗预估在额度报告中计算，用官方额度每 5 个百分点的费用估这一窗的金额，再按模型比例和牌价估 Token；积分不按固定的每千 Token 汇率换算。
- **历史和隐私** 每台采集设备签署自己的完整日汇总与额度快照。对端只接受较新的有效签名版本，同一主机经多条路径抵达只计一次。每日快照的同步字段包括来源设备、当地记账日、Agent、模型、Token、已知费用、缺失项和额度窗口。5 分钟用量、成功的额度读数和账号身份另有一份只追加的签名历史（协议 2），有新增才同步；旧版本对 `/v1/history` 返回 404 时，每日快照同步仍成功，这份历史也不改写每日合计。历史字段是设备、时间桶、Agent、模型、账号哈希、Token、已知费用、额度读数，以及显示用邮箱。上线前的用量不盖今天的登录哈希。原始对话、文件路径、API Key、登录态保存在来源设备。每份原始 Agent 数据应指定一台采集设备，避免把同一个网络挂载当作两台机器各自的消耗。
- **同步时间** 「设备」页的「数据更新」是来源设备生成当前统计快照的时间。「最近联系」来自本机与直接配对设备最近一次成功同步或查询。用量未变化时，同一份快照可以在多次联系中复用。尚未复制的用量在恢复连接后补齐。为同一台机器恢复备份时保留整个 `~/.token-meter/node` 目录和正确的私有权限。克隆虚拟机时应给新机器生成自己的身份。

## 只读客户端

使用只读邀请授予查询权限。在 TLS 1.3 双向认证中以对端 Ed25519 公钥确认身份。`GET /v1/status` 返回响应节点身份与程序版本。`GET /v1/usage` 接受 `host`、`from`、`to` 参数。只有完整配对的 peer 可以访问 `/v1/versions` 和 `/v1/snapshots/<origin>` 做转发。只读客户端可以查看授权节点保存的全网汇总。要在多台主机之间自动切换，需要分别获得各主机的读取授权。

`from`、`to` 可同时使用带时区的 RFC 3339 秒级时间。两端所在秒均计入，允许查询单独一秒。原有日期参数继续按记账日查询。范围内的完整记账日可使用现有日汇总，来源本机剩余边界直接按已记录的事件时间汇总。对于只有分桶的来源，只计入完整落在范围内的五分钟桶。远端只有按日快照时，只计入在任何可能的记账时区都完整落在范围内的日期。秒级查询响应提供 `timePrecision`。`second` 表示可按请求边界统计，`partial` 表示使用了粗粒度读数或历史覆盖不完整。接口返回设备和模型汇总，原始事件与配对权限沿用现有边界。旧来源可能拒绝带时间的请求，客户端据此提示更新。

不指定 `host`、使用相同的 `from` 和 `to` 并传入 `include=quota-estimates` 时，来源可在 `/v1/usage` 返回可选的 `quotaDetails`。它包括按识别到的账号归并的最新官方读数，以及有可归属样本时的额度和积分预估。窗口预估含剩余与整窗 Token、API 等值和实际用于估算的分段，沿用[桌面额度报告](superpowers/specs/2026-11-30-provider-window-usage-design.md)的计算口径。每条 `MeterSample` 分段除区间、费用和 Token 外，还可携带该分段按比例归属的加权 `cacheHitRate`（`cacheRead / (input + cacheRead + cacheWrite)`，无输入 Token 时省略）与按 Token 降序排列的 `models`（`WindowModelUsage` 列表），供桌面端与移动端共用同一份分段明细。窗口可附带 `basis`，汇总同账号、同额度项的本轮和上轮官方读数及用量分段，供预估尚未得出时查看。`basis.earlier` 可附两个更早窗口的起止时间和用量分段，按从近到远排列。原有 `quotas` 提供官方读数，旧来源可直接使用。

窗口可附带 `recordedUsage`（同时在桌面 `_quota-report` 与只读 `quotaDetails` 中输出），从同供应商、账号和额度池的五分钟用量汇总各模型的 Token、已知估算费用、未计价记录数及缓存读 Token 占全部输入 Token 的比例。统计起点由官方重置时间和窗口时长确定，无法确定时从首条读数开始并标记 `partial`。跨过窗口边界的分桶与只有按日汇总的记录无法精确归属。每次读取使用当前账本，同步历史更正后会更新这一汇总。

全部请求都未计价的五分钟用量可在额度报告中按匹配模型的价卡补算 API 等值费用。补算只使用可按累计 Token 换算的费率。含已计费用、需要请求级阶梯价格或缓存写入期限的分桶采用来源记录。

只有一个可识别的 Codex 账户时，未归属设备同窗口的读数早于该账户一天以上，且没有其他登录证据与独立余额，客户端摘要采用较新的账户读数。Antigravity 的读数归并和窗口估算沿用[账号归属规则](antigravity-quota.md#账号归属)。有可归属的分时记录时，`todayUsage` 提供此账户对应查询日的 Token 和费用汇总。

Antigravity 额度详情和模型方案预览按本次请求取得的各设备签名快照核对读数。若同一账号、同一窗口的额度历史比快照更新，分段、已记录用量和估值均截至快照中可确认的最新读数，只计入该时刻已经结束的五分钟用量桶。窗口进度和过期状态按当前时间判断。桌面额度报告直接使用最新账本。

为兼容旧客户端，来源已应用模型方案时，同一响应可携带 `modelPlan` 或 `balanceModelPlan`。在本地管理方案的客户端指定 `exclude=model-plans`，只读取额度详情。

`POST /v1/quota-plan-preview` 允许已配对客户端为 `provider`、`account` 指定的账户读取模型选项。列表合并来源所知的可选模型和历史用量，有独立模型池时按池筛选。`window` 指定参考预算，账户积分余额使用 `balance: true`。每日额度详情响应的 `planningProviders` 列出支持直接按模型计算的供应商，可将 `account` 留空并提交固定 Token 方案。可同时提交临时 `plan`，沿用桌面计算口径返回 `estimate`，包括每个模型的价卡、按记录得到的加权单价和 API 等值费用。分配条目的 `quantity` 为固定 Token 数或预算比例的基点。按比例分配需要参考预算。移动端的方案配置保存在各自设备，接口只读取来源的数据并返回计算结果。

同一来源的直连 IP、域名和配对中继共用该来源的设备身份与授权。手动添加路径时填写手机可访问的 `地址:端口`。桌面服务默认端口为 `47732`。使用端口映射时，手机填写入口端口，入口再转发到桌面的监听端口。移动端保存新直连路径前通过该地址访问 `/v1/status` 验证身份与读取权限。路径测试仅获取状态。当前地址失败时，可通过其他已验证路径继续查询同一来源。

指定 `host` 查询设备详情时，设备可带有 `activity`。该对象包含日期区间、去重后的项目数、Agent 数和对话数，以及按 Agent 和项目汇总的组名与数目。快照提供以来源账本当前日结尾的一日、七日、三十日区间。其他范围由来源账本按请求计算。选中已直配的远端设备且快照缺少相符范围时，可向该设备读取它的项目与会话汇总。汇总使用来源记录的主会话身份。跨模型的同一主对话计一次。桌面账本里能通过 Git 识别的工作目录按主仓库归并，包括关联 worktree 与仓库子目录。无法解析的目录沿用账本的项目归属。有会话身份但未带项目的记录归入「未归属项目」。缺失会话归属或采集不完整时，`partial` 标示已知部分。同步副本只携带这些汇总和项目显示名，原始会话身份、内容和完整路径保留在来源端。

手机等新客户端可按[设备配对协议](device-pairing.md)实现同一套邀请与权限确认。
