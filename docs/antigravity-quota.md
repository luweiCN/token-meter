# Antigravity 订阅额度

先在官方 `agy` 登录，在 TokenMeter 的「额度 → 管理供应商」中启用 Antigravity。设备后台采集额度并提供给已配对客户端。Agent 用量列表显示 **Antigravity CLI**。

## 刷新

常驻的 TokenMeter CLI 按账户刷新间隔采集。常规刷新可以复用最近五分钟的额度读数。在额度卡点击刷新，或运行 `token-meter quota-refresh antigravity`，可以立即查询。正在使用的 Antigravity CLI 也会推送状态变化。暂停采集会暂停定时查询。

后台优先运行 `agy usage --json` 获取窗口余量和重置时间。首次确认账号后，距上次确认满 30 分钟时，后台通过状态栏复核登录邮箱和可用的套餐名称。发现新的额度窗口时可以提前复核。CLI 已运行时可以直接接收状态栏更新。账号变化时使用和新身份一起采集的额度。[额度查询](https://antigravity.google/docs/cli/commands/usage/) · [状态栏协议](https://antigravity.google/docs/cli/statusline/)

后台查询复用当前用户已登录的会话。首次使用或登录失效时，在终端完成官方登录。缺少套餐字段时只展示已确认的信息。[Google 登录及 SSH 说明](https://antigravity.google/docs/install?tab=cli)

查询失败时，额度卡保留仍有效的窗口和上次观测时间。没有已知重置时间的窗口会显示余量。超过已知重置时间的窗口会在新数据到达后重新显示。官方会话报告正在认证时会清空上一个会话的额度。

## 额度口径

标题的 `5h` 和 `7d` 表示 Antigravity 的 5 小时与每周剩余额度，展开后可查看 Claude/GPT 共用窗口和模型专属窗口。各项窗口并行约束请求，百分比不能相加。官方仅给出剩余数量时，卡片显示该数量。[官方 /usage 说明](https://antigravity.google/docs/cli/commands/usage)

Token 方案使用 `agy models` 提供的已登录账号可选模型，按基础模型合并推理档位。Claude/GPT 与 Gemini 分池试算，没有该池的用量比例和额度样本时可以先保存方案。[官方模型清单说明](https://antigravity.google/docs/models)

Token 用量单独从本地会话索引计算。模型和任务量影响订阅额度消耗，额外 Google AI 积分由 Google 账号的超额设置决定。`agy` 的 `/credits` 可查看上游提供的积分信息。[套餐规则](https://antigravity.google/docs/plans) · [积分查询](https://antigravity.google/docs/cli/commands/credits) · [本地数据源契约](data-source-contracts.md#antigravity-cli)

## 终端状态栏

TokenMeter 将采集入口写入 `~/.gemini/antigravity-cli/settings.json` 的 `statusLine`。默认状态栏继续显示。已有自定义命令会收到完整原始输入，终端显示它的输出。登录邮箱保存在账号身份记录中，额度与套餐检查状态使用各自的私有缓存。

关闭接入会恢复原状态栏并清除该账户的本机额度快照。如果用户自行替换状态栏命令，关闭接入时保留用户新命令。
