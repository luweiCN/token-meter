# TokenMeter 移动端设计

[移动端完整设计](https://pendeck.luwei.host/d/token-meter/mobile) · [视觉规范与双语术语](design-tokens.md) · [画板索引](design-tokens.md#7-设计稿画板总览与高清预览) · [运行与验证](implementation.md)

打开应用先看今日 Token、估算费用、数据来源和当前额度。通过设备、模型和日期追查统计。日期和费用沿用来源账本。

## 用量口径

Token 低于 1,000 时显示整数，1,000 到不足 100 万时用 `K`，例如 `335.96K`。单日用量达到 100 万后统一用 `M`，例如 20 亿写成 `2000M`。跨日用量按量级显示 `M`、`B` 或 `T`。总览、日历、趋势、设备、模型和小组件使用同一规则。积分余额和用量最多显示两位小数，例如 `12.35`，不足 0.01 的正值显示 `<0.01`。桌面余额的悬停提示提供精确值。

「设置 → 数据连接」集中显示来源、用量同步和额度更新时间。添加设备、管理连接及路径设置都在「设备」页。路径可用表示连接和授权通过检测。额度的新旧以采集时间判断，窗口详情显示实际采集设备和时间。

## 自适应布局

iPhone 与 iPad 共用一个 SwiftUI 工程和同一套界面。页面按可用窗口宽度布局，系统安全区负责标题栏、浮动标签和键盘避让。

| 可用宽度 | 布局 |
| --- | --- |
| 390 pt 及以下 | 收紧内容边距。350 pt 及以下堆叠摘要数值和小号组件预览。 |
| iPad 720 pt 起 | 侧栏提供与 iPhone 底部导航完全一致的五个一级入口（总览、额度、统计、设备、设置），可切换文字与图标模式。较窄的分屏改用系统标签栏。 |
| iPad 960 pt 起 | 总览今日摘要跨列并附今日 Top 3 模型，左侧展示套餐额度与近 7 天脉搏，右侧保留当月用量日历与即将重置。连接详情、额度和模型详情使用双栏。设备页的连接较少时与用量上下排列，多条连接可分栏。 |
| iPad 1200 pt 起 | 扩大侧栏，并限制正文最大宽度。 |

iPhone 与 iPad 固定使用五个同构一级入口：`总览`、`额度`、`统计`、`设备`、`设置`（中英双语分别为 `Overview`、`Quotas`、`Analytics`、`Devices`、`Settings`）。仅「总览」顶栏展示品牌标识，其余一级页展示原生页面标题。周报、月报从「统计」或总览脉搏进入，小组件预览从「设置」进入。二级页面使用原生返回并隐藏标签栏。导航位置与筛选随窗口尺寸变化保留。辅助功能大字号自动降级为单列。

## 视觉、双语与交互

- 深浅双主题与桌面端 2.5（克制精密仪器风）及 macOS 菜单栏保持同源，由 `scripts/generate-apple-palette.py` 从 `Electron/src/renderer/design-tokens.css` 与 `Sources/TokenMeterApp/Resources/token-heatmap-bands.json` 生成，完整色板、圆角、阈值与双语术语见 [design-tokens.md](design-tokens.md)。
- 支持 `跟随系统 / 简体中文 / English` 三档语言切换，设置通过 App Group 同步至全部 WidgetKit 小组件，日期、星期、倒计时与文案统一跟随所选语言。
- 金额采用紧凑格式 `≈ $42.85` 配合 `API 等值` / `API eq.` 微标，未知价格显式标注 `† N 条未知价格` / `† N unpriced`（绝不抹零）。
- 全 App 与全部小组件统一使用精致连续圆角进度条与跨端一致的额度健康阈值：`≤ 20%`（含 `0%`）珊瑚红、`21%–44%` 琥珀黄、`≥ 45%` 翠绿，过期或未知为中性灰。
- 导航、侧栏、标签栏、工具栏、菜单、分段选择、系统分享和抽屉使用原生 SwiftUI；iOS / iPadOS 26 独立操作按平台规范采用 Liquid Glass，iOS 17–18 自动回退系统原生控件。数值、图表与进度条保持实底，抽屉顶栏统一提供显式关闭按钮。
- **总览**聚焦此刻态势：今日用量 Hero（含缓存命中率、较昨日对比、API 等值与未知价格提示及紧凑 Top 3 模型）、可直达对应窗口详情的 2×2 套餐额度卡（含重置倒计时、可用估值与防缩水信号）、近 7 天轻量脉搏（含周报入口）。
- **统计**提供两段切换：`趋势与日历`（支持近 12 个月翻月查看的 7 档绝对色阶月历热力图、选中日详情抽屉、周报与月报快捷入口、近 7 天趋势）与 `模型排行`（统一时间筛选、Token/费用排序、模型详情与并发分设备拆解、趋势折线图）。周报与月报（含 `ImageRenderer` 分享长图）包含每日走势、用量分析、紧凑 Top 5 主要模型列表及多设备时的主要设备列表。
- **额度**顶部可切换「额度与估值」和「Token 方案」。账号卡显示剩余百分比、倒计时、连续进度条、可用 Token、可用与整窗 API 等值及相对历史均值的变化。默认方案的整窗值另列。窗口详情展示本轮整窗、近 N 轮均值和较均值的变化，N 按实际可比历史轮数计算。每 5% 分段的走势图最多显示含本轮在内的 4 轮。近期样本提供 API 缓存命中率和可展开的模型用量。「Token 方案」支持编辑单池或 Antigravity 双池模型配比并设置默认方案。
- **额度估算**在本轮缺少有效样本时沿用[同一账号和额度的历史依据](../device-sync.md#额度窗口的估算依据)。可用量、整窗方案和本轮实际消耗分别展示。只有首次使用且确认完全无历史才提示「样本积累中」。
- **Codex 重置卡**位于「额度」的账号卡内。卡片到期时间与额度自然重置时间分别显示。[确认面板和操作状态](design-tokens.md#7-设计稿画板总览与高清预览)沿用当前页面的底色。其他设备完成用卡并更新读数后，手机从同一来源刷新额度页和总览。
- **设备与设置**：设备详情继承上游统计周期避免数字跳变；「设置」包含「外观与语言」（主题与界面语言切换）、可点击直达连接路径管理的「数据连接」、以及「小组件预览」。
- **配对、连接路径与小组件**：12 位配对码连接、多路径测速与自动择优/按优先级策略、以及 8 款主屏与 2 款锁屏小组件均沿用上述 2.5 双主题色板、统一健康阈值与 App Group 双语同步，并保持旧 `models` / `calendar` 深链接兼容。

### 模型供应商图标

模型供应商与 Coding Agent 分开标识。首页及已合并的模型列表从应用内的 `ModelVendor*.imageset` 加载图标。以下图标取自相应品牌站点、站点图标或官方项目。

- [OpenAI Blossom](https://openai.com/brand/) · [Anthropic](https://www.anthropic.com/) · [Google 四色 G](https://design.google/library/google-ai-era-visual-identity) · [xAI](https://x.ai/logo.webp)
- [阿里云](https://www.alibabacloud.com/) · [DeepSeek](https://github.com/deepseek-ai/DeepSeek-V2/blob/main/figures/logo.svg) · [智谱 Z.ai](https://z.ai/) · [月之暗面](https://www.moonshot.cn/)
- [MiniMax](https://www.minimax.io/) · [Meta](https://about.meta.com/brand/resources/meta/company-brand/) · [Mistral](https://mistral.ai/brand/)

Hermes Agent 的头像从 [Nous Research 的官方轮廓](https://github.com/NousResearch/hermes-agent/blob/main/assets/nous-girl-black.svg)取头部和头发。桌面与移动端共用透明底图形，随浅色和深色外观切换颜色。
