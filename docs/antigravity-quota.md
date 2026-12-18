# Antigravity 订阅额度

先在官方 `agy` 登录，在 TokenMeter 的「额度 → 管理供应商」中启用 Antigravity。设备后台采集额度并提供给已配对客户端。Agent 用量列表显示 **Antigravity CLI**。

## 刷新

常驻的 TokenMeter CLI 按账户刷新间隔采集。常规刷新可以复用最近五分钟的官方主动查询结果。在额度卡点击刷新，或运行 `token-meter quota-refresh antigravity`，可以立即查询。暂停采集会暂停定时查询。

长时间空闲的会话可能在状态栏反复回传旧额度。状态栏可提供登录身份、会话归属和刷新提示，回调时间不能用作额度的查询时间。只有通过账号核验的主动查询可以写入新的正式额度。升级后来源不明的旧缓存需要重新查询。

同账号、同额度池的重置时间未变，已用比例突然下降至少 10 个百分点且降到原值的一半或更低时，按可能的额度恢复处理。状态栏发现这种变化可提醒后台提前查询，同一窗口的重复提示会合并。主动查询也发现异常恢复时，后台绕过缓存再查一次。两次结果相差 5 个百分点或更多、窗口不匹配或复核失败时，不会把这次变化计为新消耗。同账号仍可沿用上次有效读数及其原始时间。

后台通过 `agy usage --json` 获取窗口余量和重置时间。每次查询前后都核对同一环境下的 Google 账号，哈希一致才确认读数。查询期间切号会立即重查一次。仍无法核实账号时停止写入新读数，确认切号后不再复用旧账号的额度。后台命令在子进程关闭状态栏，不需要启动交互式对话。[额度查询](https://antigravity.google/docs/cli/commands/usage/) · [状态栏协议](https://antigravity.google/docs/cli/statusline/)

### 本机登录身份

Antigravity App、CLI 和 IDE 扩展在同一本机环境下共享登录凭据。macOS 通常使用钥匙串，Linux 使用 Secret Service（D-Bus），Windows 使用凭据管理器。不同系统用户、远程主机和隔离配置可能有独立的登录环境。共享登录不要求磁盘上存在同一份 JSON 文件。[Google 登录说明](https://antigravity.google/docs/install/)

从 [Antigravity CLI 1.5.28](https://antigravity.google/docs/changelog/?tab=cli) 起，可在终端运行 `agy login --status` 查看登录状态。支持此命令时，TokenMeter 从成功返回的 Google OAuth 登录信息中提取邮箱，由官方 CLI 处理系统凭据库或文件存储。明确退出、状态查询失败或账号无法辨认时，不使用旧文件猜测当前登录。登录状态只能确认查询时的账号，单个会话的历史归属仍遵循下文的账号归属规则。

仅当旧版 CLI 明确报告不支持该命令或参数时才走兼容路径。macOS 当前用户优先读取钥匙串中的 `gemini / antigravity` 条目，支持原始 JSON 和 `go-keyring-base64:` 包装。没有这一条目时，以及 Linux、Windows 上，读取用户主目录下的 `.gemini/antigravity-cli/antigravity-oauth-token`，只取 `id_token_email`。仅保存在 Linux 或 Windows 系统凭据库中的旧版登录需要升级 CLI。一次刷新期间使用同一种账号识别方式。

后台查询复用当前用户已登录的会话，启动 `agy` 时清除 SSH 连接标记。首次使用或登录失效时，在终端完成官方登录。缺少套餐字段时只展示已确认的信息。[Google 登录及 SSH 说明](https://antigravity.google/docs/install?tab=cli)

查询失败或同一账号仅上报身份时，额度卡沿用上次仍有效的窗口和原始观测时间。没有已知重置时间的窗口会显示余量。超过已知重置时间的窗口会在新数据到达后重新显示。官方会话报告正在认证时会清空上一个会话的额度。

## 额度口径

计算前先按账号、额度池、周期长度和重置边界核对各设备的读数。发生上述大幅下降后，若 10 分钟内另一台设备读到相近结果（相差不足 5 个百分点），可确认额度变化。只有一台设备时，需在至少 10 分钟后仍观察到较低的已用比例。等待确认时，报告保留上次可信读数并暂停估值。若确认前已恢复原水平，估算时忽略这次孤立回跳。真实重置和小幅修正仍按各自规则处理。核对适用于已同步的历史记录，保留原始账本。

标题的 `5h` 和 `7d` 表示 Antigravity 的 5 小时与每周剩余额度，展开后可查看 Claude/GPT 共用窗口和模型专属窗口。各项窗口并行约束请求，百分比不能相加。官方仅给出剩余数量时，卡片显示该数量。[官方 /usage 说明](https://antigravity.google/docs/cli/commands/usage)

Token 方案使用 `agy models` 提供的已登录账号可选模型，按基础模型合并推理档位。Claude/GPT 与 Gemini 分池试算，没有该池的用量比例和额度样本时可以先保存方案。[官方模型清单说明](https://antigravity.google/docs/models)

Token 用量单独从本地会话索引计算。模型和任务量影响订阅额度消耗，额外 Google AI 积分由 Google 账号的超额设置决定。`agy` 的 `/credits` 可查看上游提供的积分信息。[套餐规则](https://antigravity.google/docs/plans) · [积分查询](https://antigravity.google/docs/cli/commands/credits) · [本地数据源契约](data-source-contracts.md#antigravity-cli)

## 账号归属

不同设备上的用量在确认对应同一官方登录后归并。新的请求依据同一会话的状态栏登录观测及请求时间归属。观察到切号、正在认证或登录身份无法确认时，对应的待确认用量保留在总用量里，并标为未归属。未归属的用量无法参与某个账号的窗口估算。

用户确认某段历史只使用过一个账号时，可在提供额度报告的节点配置 `~/.token-meter/antigravity-history.json`。文件包含官方登录的 `accountHash`、适用设备的 `deviceIds` 和 UTC 截止时刻 `before`。节点收到列表内设备的该账号身份记录后启用规则。截止时刻以前缺身份的额度读数，以及完整落在截止时刻以前的用量桶，都可归到该账号。已有账号归属优先。规则作用于报告和估算，调整或移除文件会随下次读取生效。

Orca 独立会话可能没有逐次状态栏回调。用户确认指定设备的 Orca 会话一直使用同一账号并授权今后继续归属时，可在来源设备的同一文件中增加 `orcaDeviceIds`，列出获授权的设备 ID。该选项默认关闭，沿用文件中的 `accountHash`，仅补充这些设备上 [Orca 独立会话库](data-source-contracts.md#antigravity-cli)缺失的用量归属，涵盖历史与新增用量。原有 `before` 和 `deviceIds` 的作用范围保持不变。来源设备须有匹配的官方账号记录。明确的会话登录观测优先。来源设备出现其他账号或身份冲突时，从冲突处停止自动归属，保留此前的有效归属。撤销配置后，来源设备按正常采集流程重新计算并同步分时用量。

该规则不改变额度读数或登录记录。来源设备在汇总前按会话识别来源，向已配对设备同步汇总后的用量，不传输本地文件路径或会话正文。

## 终端状态栏（可选兼容）

常规额度刷新不再依赖修改 `~/.gemini/antigravity-cli/settings.json` 或拉起伪终端。仅当本机已存在 TokenMeter 写入的状态栏备份文件（`antigravity-statusline.json`）时，才继续维护状态栏回调以提供交互会话归属与套餐名，或在关闭接入时恢复原状态栏命令；缺失备份时不改写用户配置、也不阻塞常规额度采集。登录邮箱保存在账号身份记录中，会话的登录观测仅在来源设备保存会话哈希、账号哈希和观测时间。

关闭接入会清除该账户的本机额度快照；若存在原状态栏备份且未被用户自行替换，则同步恢复原状态栏命令。
