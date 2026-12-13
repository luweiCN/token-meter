# Antigravity 订阅额度

先在官方 `agy` 登录，在 TokenMeter 的「额度 → 管理供应商」中启用 Antigravity。设备后台采集额度并提供给已配对客户端。Agent 用量列表显示 **Antigravity CLI**。

## 刷新

常驻的 TokenMeter CLI 按账户刷新间隔采集。常规刷新可以复用最近五分钟的额度读数。在额度卡点击刷新，或运行 `token-meter quota-refresh antigravity`，可以立即查询。正在使用的 Antigravity CLI 也会推送状态变化。暂停采集会暂停定时查询。

后台通过 `agy usage --json` 获取窗口余量和重置时间，并在独立终端中启动 `agy`，从官方状态栏回调读取登录标识和可用的套餐名称。窗口重置时间变化或距上次确认已满 30 分钟时复查账号，普通重试间隔至少 5 分钟。实际刷新也可更早取得同一账号的新读数。额度和模型列表查询在各自的子进程关闭状态栏，避免查询启动时的认证状态影响交互会话的账号记录。账号额度历史使用同一份状态栏回调提供的身份和额度。运行中的 CLI 可以直接推送这些读数。[额度查询](https://antigravity.google/docs/cli/commands/usage/) · [状态栏协议](https://antigravity.google/docs/cli/statusline/)

后台查询复用当前用户已登录的会话，启动 `agy` 时清除 SSH 连接标记。首次使用或登录失效时，在终端完成官方登录。缺少套餐字段时只展示已确认的信息。[Google 登录及 SSH 说明](https://antigravity.google/docs/install?tab=cli)

查询失败或同一账号仅上报身份时，额度卡沿用上次仍有效的窗口和原始观测时间。没有已知重置时间的窗口会显示余量。超过已知重置时间的窗口会在新数据到达后重新显示。官方会话报告正在认证时会清空上一个会话的额度。

## 额度口径

标题的 `5h` 和 `7d` 表示 Antigravity 的 5 小时与每周剩余额度，展开后可查看 Claude/GPT 共用窗口和模型专属窗口。各项窗口并行约束请求，百分比不能相加。官方仅给出剩余数量时，卡片显示该数量。[官方 /usage 说明](https://antigravity.google/docs/cli/commands/usage)

Token 方案使用 `agy models` 提供的已登录账号可选模型，按基础模型合并推理档位。Claude/GPT 与 Gemini 分池试算，没有该池的用量比例和额度样本时可以先保存方案。[官方模型清单说明](https://antigravity.google/docs/models)

Token 用量单独从本地会话索引计算。模型和任务量影响订阅额度消耗，额外 Google AI 积分由 Google 账号的超额设置决定。`agy` 的 `/credits` 可查看上游提供的积分信息。[套餐规则](https://antigravity.google/docs/plans) · [积分查询](https://antigravity.google/docs/cli/commands/credits) · [本地数据源契约](data-source-contracts.md#antigravity-cli)

## 账号归属

不同设备上的用量在确认对应同一官方登录后归并。新的请求依据同一会话的状态栏登录观测及请求时间归属。观察到切号、正在认证或登录身份无法确认时，对应的待确认用量保留在总用量里，并标为未归属。未归属的用量无法参与某个账号的窗口估算。

用户确认某段历史只使用过一个账号时，可在提供额度报告的节点配置 `~/.token-meter/antigravity-history.json`。文件包含官方登录的 `accountHash`、适用设备的 `deviceIds` 和 UTC 截止时刻 `before`。节点收到列表内设备的该账号身份记录后启用规则。截止时刻以前缺身份的额度读数，以及完整落在截止时刻以前的用量桶，都可归到该账号。已有账号归属优先。规则作用于报告和估算，调整或移除文件会随下次读取生效。

Orca 独立会话可能没有逐次状态栏回调。用户确认指定设备的 Orca 会话一直使用同一账号并授权今后继续归属时，可在来源设备的同一文件中增加 `orcaDeviceIds`，列出获授权的设备 ID。该选项默认关闭，沿用文件中的 `accountHash`，仅补充这些设备上 [Orca 独立会话库](data-source-contracts.md#antigravity-cli)缺失的用量归属，涵盖历史与新增用量。原有 `before` 和 `deviceIds` 的作用范围保持不变。来源设备须有匹配的官方账号记录。明确的会话登录观测优先。来源设备出现其他账号或身份冲突时，从冲突处停止自动归属，保留此前的有效归属。撤销配置后，来源设备按正常采集流程重新计算并同步分时用量。

该规则不改变额度读数或登录记录。来源设备在汇总前按会话识别来源，向已配对设备同步汇总后的用量，不传输本地文件路径或会话正文。

## 终端状态栏

TokenMeter 将采集入口写入 `~/.gemini/antigravity-cli/settings.json` 的 `statusLine`。默认状态栏继续显示。已有自定义命令会收到完整原始输入，终端显示它的输出。登录邮箱保存在账号身份记录中。会话的登录观测仅在来源设备保存会话哈希、账号哈希和观测时间。

关闭接入会恢复原状态栏并清除该账户的本机额度快照。如果用户自行替换状态栏命令，关闭接入时保留用户新命令。
