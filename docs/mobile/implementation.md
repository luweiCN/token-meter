# Apple 移动端实施方案

首个可用版本包含 iPhone、iPad 和小组件。按[设备配对流程](../device-sync.md#连接两台设备)连接 Mac 后，可以查看同步的用量与额度。iPad 使用同一流程，并用侧栏适配宽屏。Apple Watch 伴侣应用和表盘组件接在这条链路之后。其余交付顺序与成本边界见[任务列表](../roadmap.md)。

## 阶段与验收

| 阶段 | 交付 | 验收 |
| --- | --- | --- |
| 规划 | 确定原生界面与 Go 协议复用方案，明确首版读数和状态 | 同一桌面命令、同一配对/汇总协议；复用现有中继 |
| 设计 | [PenDeck 移动端完整设计](https://pendeck.luwei.host/d/token-meter/mobile)与[设计说明](design.md) | 对照整页和状态画板核对首次连接、校验码、总览、设备详情、陈旧数据、小组件和重置卡 |
| 实现 | 单一 SwiftUI 工程、设备配对和用量汇总、WidgetKit 扩展 | 清晰区分来源读数时间与手机查询时间。App 和组件读取同一快照。 |
| 验证 | 模拟器和现有 CLI 互通、iPhone/iPad 构建和走查 | 在原生界面对照设计稿走查首屏重点、深浅外观、宽屏布局和图表点选。验证配对成功、取消或失败、断线缓存，以及同日期 CLI 汇总一致。真机相机、App Groups 与手表单独实测。 |

### 额度回归验收

| 操作 | 核对结果 |
| --- | --- |
| 选择有多个设备参与、额度余量从 100% 降到 74% 的同一窗口，查看采样依据 | 五个完整的 5% 分段和 1% 尾段相加，与有效观测范围内可归属的完整五分钟桶合计相符。中间读数穿过用量桶也只计一次。整窗按完整段估算，剩余量再按官方余量折算。 |
| 查看前 5% 完全缺记录、后 5% 有记录的 Antigravity 周窗口 | 两段都能查看，缺记录的分段保留空缺。若借用历史，标明历史取样范围。没有可比历史时不凭一段外推整周。 |
| 手机已成功读取默认方案，重新打开或从小组件回到额度页 | 已授权的原来源先显示同窗缓存和时间。刷新期间保留可用内容。电脑端刚读到新额度、手机快照尚未更新时，显示的额度与估算属于同一份快照。 |
| 小组件刷新期间，App 先后保存了两份快照。小组件最后收到同窗较新的 74% 余量 | 保留 App 最新的用量和账号列表，只更新能核实的较新读数。同一采集时刻已经撤回的估算不再出现。 |
| 方案同时含固定 Token 和按比例分配的模型，来源撤回了窗口预算 | 只有固定量的行不能代表完整方案。预算暂时不一致时不覆盖已有缓存，确认撤回后不再显示完整估算。纯固定量方案仍可计算。 |
| 更改方案、切换来源或账号、跨过官方重置时刻 | 新目标不沿用旧方案结果。旧读数仅作为历史依据，当前额度以新读数为准。 |
| 同一登录有过标识升级，另有一台设备存在真实的第二个登录 | 签名更正核对完成后旧标识不再单列为当前账号。第二个登录与独立余额仍可见，重置卡操作保持原有账号和授权范围。 |

## 工程边界

- Go 共享模块复用现有邀请、配对确认和查询。桌面继续使用现有 SQLite 事务和命令行输出。移动端在配对时请求协议的 `viewer` 角色，权限见[设备配对协议](../device-pairing.md#确认与权限)。手机上的连接管理和外观设置写入本机。
- Apple 应用和小组件静态链接同一 Go `c-archive`。SwiftUI 通过私有 C 接口异步读取与取消请求。App 在 Keychain 保存设备身份，在私有目录保存配对。小组件使用 App 的 Keychain 组和 App Group 内选中来源的连接信息，只发起读取请求。[手动使用重置卡](../codex-reset-credit-automation.md#手动使用)只在主应用内确认。来源数据仍由原始节点汇总。
- 汇总按当前来源节点和请求的记账日期读取。切换来源时替换完整结果。同一来源切换路径时，已经读取到的同账户、同额度窗口的新读数优先。每条路径均校验来源身份与配对权限。连接配置保存在本机。额度预估、[采样依据](../device-sync.md#额度窗口的估算依据)和已应用模型方案的结果由来源计算与提供。
- 启动和回到前台时先恢复已授权来源的本地读数，再刷新。已保存方案上一次成功的估算按来源、账号、额度池、窗口重置时间及完整方案配置保存在本机。列表、详情和方案页共用同一笔进行中的查询。刷新中、请求失败或来源暂缺整份详情时，仍可查看匹配的缓存及原始时间。旧方案估算不与新余量拼算。来源在实时详情中撤回估算时，即使余额和采集时间未变也不回填。换号、重置、撤销授权、读数冲突或修改方案后不沿用不匹配的结果。
- App 与小组件用同一来源最新接收的本地快照判断是否重复展示 OpenClaw 的 OpenAI 周额度。跨重置去重要求此前只有一个可核实的 Codex 主额度池周窗与它匹配，双方重置时间精确到同一秒，且没有矛盾读数。采集时间相同时比较当时的余量，分别采集时要求 OpenClaw 读数前后相邻的两笔 Codex 官方余量都与它一致。这些条件只能识别重复读数，OpenClaw 未提供登录标识。
- 提前重置后，已关联且早于新窗首读的旧副本不再单列。独立余额和其他窗口仍保留。缺少历史证据、候选不唯一或读数冲突时，保留无法确认的跨窗记录。来源暂时省略额度详情时只做同窗比对，保留无冲突的已有记录，详情恢复后重新核对。旧缓存不能恢复已撤销的关联。
- 主应用通过 `TMStartCodexAuto` 读写[共享的自动用卡设置](../device-sync.md#自动用卡设置)。设置补读独立于报表和手动确认。恢复连接时先核实来源与账号，保存结果不明时只查原变更号。切换来源不得清除同一账号尚未获执行确认的关闭警示。小组件不参与设置同步。
- 趋势和报表共用已认证的日期查询。趋势含当前记录日及此前六日。周报从周一累计，与上周相同星期范围比较。月报从月初累计，与上月相同日期范围比较，上月较短时截至其最后一天。费用采用已知估算，有未知项时省略相应的变化百分比。报表使用 [SwiftUI ImageRenderer](https://developer.apple.com/documentation/swiftui/imagerenderer) 将同一报表内容和应用标志渲染为图片，通过系统分享面板保存或发送。
- 用量日历和 365 天热力图共用趋势的按日读数。优先更新近七日，并从近到远补齐同来源最近 365 天的未读日期。色阶复用[桌面用量定义](../month-heatmap.md)。
- 设备和模型的历史区间沿用当前连接。预设以账本快照日期为截止日。自选范围保存本地选中的两个绝对时间，界面用本机时区显示日期、时间和秒数。统计由来源处理，具体精度见[设备同步口径](../device-sync.md#已配对客户端)。历史读数按来源、设备和区间匹配，离线时可读缓存。来源未返回活动统计时，界面标记未知。额度倒计时取自供应商的绝对重置时间，到期后等来源刷新读数。
- App 和小组件通过 App Group 共享读数。小组件按当前记账日期读取同一已授权来源，复用 App 的连接策略。任何小组件读到新的用量或额度后，请求系统重载其他已配置的小组件。同来源的额度按供应商观测时间保留最新值。App 的前台和后台刷新也会请求小组件重载，跨日后补读近七日数据。联网失败保留缓存及原有读取时间。WidgetKit 和 App 后台任务以 15 分钟后的时间提交请求，实际执行由系统调度。见 [WidgetKit 刷新](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date/)和 [App 后台任务](https://developer.apple.com/documentation/uikit/using-background-tasks-to-update-your-app)。
- 模型详情通过设备过滤查询取得设备拆分。移除本机连接时清除相应读数。当前协议字段见[设备同步口径](../device-sync.md#已配对客户端)。
- iOS / iPadOS 17 为开发起点。使用 SDK 提供的原生导航、工具栏和表单，iOS 26 及之后使用系统提供的 Liquid Glass 并按可用性启用玻璃按钮。开发与模拟器测试可先用本地依赖和模拟签名。

## 本地运行

使用支持 Liquid Glass 的 Xcode、仓库 `go.mod` 指定的 Go、Python 3 和 XcodeGen。在仓库根目录执行 `bash scripts/prepare-apple.sh`，生成 SwiftUI 工程、来自桌面 CSS 的主题配色、应用图标、桌面品牌资源引用和 Go XCFramework。打开 `Apple/TokenMeterMobile.xcodeproj`，选择 `TokenMeterMobile` scheme 与对应的 iPhone 或 iPad。

在电脑上启动 TokenMeter 的[常驻设备服务](../device-sync.md)，完成[设备配对](../device-sync.md#连接两台设备)。应用打开时会为小组件准备选中来源的连接信息。此后小组件可在 App 关闭时更新读数。从「设置 → 小组件预览」可查看并点按每种组件。长按主屏上的「今日用量」或「账户额度」可选择设备或账户。系统支持的尺寸、跳转与自适应规则见[移动端设计](design.md)。

模拟器调试构建支持启动参数 `tokenmeter-test-relay=http://127.0.0.1:47839`。界面测试也可以通过 `TOKENMETER_TEST_RELAY_PORT` 指定本机隔离中继的端口。使用相同 URL 创建 CLI 邀请。正式构建使用与桌面配对一致的默认中继配置。

## 安装到自己的 iPhone 或 iPad

在 Xcode Device Hub 中配对设备并开启[开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)。iOS 或 iPadOS 27 及以上可通过「Pair Nearby Device」首次无线配对，较早系统使用数据线。同一局域网是发现条件，配对仍需在设备上确认。见 [Apple Device Hub 指南](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub)。

在 Xcode 为 App 与 Widget 选择同一个签名团队。首次签名时，在「Signing & Capabilities → App Groups」注册 `group.com.luwei.tokenmeter.ios`，并为两个目标选中该组。更改组标识时，修改 `Apple/project.yml` 的 `TOKENMETER_APP_GROUP` 并重新生成工程。在运行目标选择已配对真机并运行。免费 Personal Team 开发配置通常七天到期，届时需重新签名安装。TestFlight 要求 Apple Developer Program，单个构建可测试最多 90 天。见 [Apple 开发者账号说明](https://developer.apple.com/help/account/basics/about-your-developer-account)和 [TestFlight 指南](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)。
