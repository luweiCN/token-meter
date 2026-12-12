# TokenMeter Mobile 2.5 — Design Tokens、信息架构与双语交互规范

> 本规范适用于 TokenMeter 的 iPhone、iPad 和 WidgetKit 界面。窗口详情以 [PenDeck 画板](#7-设计稿画板总览与高清预览) 为准，跨端色板与[桌面端规范](../desktop/design-tokens.md)同源。

---

## 1. 视觉方向与原生平台原则

- **跨端家族统一，保持原生 iOS / iPadOS 质感**：视觉语言 100% 承接桌面端 2.5「克制精密仪器风」——深炭黑 / 石墨灰深色画布（默认）与温润瓷白原生浅色主题（非机械反色）；依靠极细 `1pt` 中性分隔线与微弱表面阶梯建立层次，数据语义色（青、紫、绿、琥珀、珊瑚红）仅用于数据、额度健康与同步状态。
- **遵循 HIG 与 iOS 26 Liquid Glass**：
  - 导航壳层、iPhone 悬浮胶囊底部栏、iPad 侧栏、分段控件、系统菜单、原生分享面板与 Sheet 毛玻璃顶栏均使用原生 SwiftUI 语义控件（iOS / iPadOS 26 独立操作按平台规范采用 `glassProminent` / `glass`，iOS 17–18 自动回退系统原生样式）；
  - 数值卡片、图表、热力图与进度条保持**实底表面**，保证高频扫读与高对比度，不做 Web 套壳或装饰性渐变。
- **数据诚实性优先**：
  - 金额统一采用紧凑格式 `≈ $42.85`（或 `$42.85`），配合克制的 `API 等值` / `API eq.` 语义微标，区分估算 API 等值与真实订阅账单；
  - 存在未知价格记录时显示明确琥珀微标（`† 2 条未知价格` / `† 2 unpriced`），**严禁抹零为 `$0`**；
  - 缓存、离线、待更新、过期窗口与部分来源缺失必须显式标注。
- **只读客户端边界**：严守现有只读同步协议，不引入协议未下发的移动端实时会话、项目列表、跨端方案同步或 CNY 币种切换。

---

## 2. SwiftUI `MeterColors` 双主题精确映射

主 App 与 WidgetKit 扩展共用 `Apple/Shared/MeterColors.swift` 中的语义色。

| `MeterColors` 槽位 | 对应桌面 Token | Dark（默认） | Light（原生瓷白） | 用途说明 |
| --- | --- | --- | --- | --- |
| `canvas` | `--bg` | `0x0B0D11` | `0xF5F6F8` | 页面主画布底色 |
| `sidebar` *(新增)* | `--sidebar-bg` | `0x0E1116` | `0xF9FAFB` | iPad 左侧导航栏底色 |
| `surface` | `--surface` | `0x12161D` | `0xFFFFFF` | 卡片主表面、Widget 实底 |
| `hero` | `--surface` | `0x12161D` | `0xFFFFFF` | Hero 卡主底（靠排版层级与微边线区分，不再使用深海蓝底） |
| `raised` | `--surface-2` | `0x181D26` | `0xF0F2F5` | 卡内嵌条、Top 模型行卡、进度条轨道、Widget 子项底 |
| `selection` | `--tint-accent` / `--surface-2` | `0x22D3EE` @ 10% | `0x0891B2` @ 8% | 选中态胶囊底、iPad 侧栏/列表高亮底 |
| `line` | `--border` | `0x222936` | `0xE3E7EE` | 卡片外描边、内部分隔线（`1px / 0.5pt–1pt`） |
| `edge` / `heroEdge` | `--border-strong` | `0x2E3748` | `0xCBD3DF` | 浮层/Sheet 描边、选中态分段边框、Home Indicator |
| `title` / `text` | `--fg` | `0xF1F5F9` | `0x0F172A` | 主标题、模型名、关键读数（~16.1:1 / ~17.8:1） |
| `secondary` *(新增)* | `--fg-secondary` | `0x94A3B8` | `0x475569` | 次级标签、区块标题、来源设备行（~6.7:1 / ~7.0:1） |
| `muted` | `--fg-muted` | `0x738299` | `0x64748B` | 辅助说明、重置时间、缓存命中率、未选中 Tab（~4.7:1 / ~4.8:1） |
| `token` | `--accent` | `0x22D3EE` | `0x0891B2` | Token 主读数、选中导航色、链接强调 |
| `primary` | `--accent-solid` | `0x06B6D4` | `0x0891B2` | 主按钮、主题选择器和窗口详情选中项的实色背景 |
| `onPrimary` | `--on-accent` | `0x04151C` | `0xFFFFFF` | 实色主背景上的文字，深色主题用深字，浅色主题用白字 |
| `cost` | `--cost` | `0xA78BFA` | `0x7C3AED` | API 等值花费、可用估值、整窗估值、积分余额 |
| `costFill` *(新增)* | `--tint-cost` | `0xA78BFA` @ 11% | `0x7C3AED` @ 8% | `API 等值` / `Credits` 微标底色 |
| `tokenBar` | — | `0x1B3E4B` | `0xBAE6FD` | 近 7 天柱图非今日柱（今日柱使用 `token`） |
| `costBar` | — | `0x4C3D7A` | `0xDDD6FE` | 费用柱图非今日柱（今日柱使用 `cost`） |
| `success` | `--ok` | `0x34D399` | `0x059669` | 健康额度（`≥ 45%`）、已同步、稳定信号、缓存命中率 |
| `successFill` | `--tint-ok` | `0x34D399` @ 10% | `0x059669` @ 8% | 绿微标底色 |
| `warning` | `--warn` | `0xFBBF24` | `0xB45309` | 偏紧额度（`21%–44%`）、缩水预警、缓存态、未知价格警示 |
| `warningFill` | `--tint-warn` | `0xFBBF24` @ 10% | `0xD97706` @ 9% | 琥珀微标底色 |
| `danger` | `--danger` | `0xF87171` | `0xDC2626` | 低余量（`≤ 20%`）、已用尽、错误 |
| `dangerFill` | `--tint-danger` | `0xF87171` @ 12% | `0xDC2626` @ 8% | 珊瑚红微标底色 |

### 2.1 供应商视觉标识微点（仅用于卡片头与模型行辨识）

| 供应商 / 品牌 | Dark | Light |
| --- | --- | --- |
| Anthropic / Claude | `0xD97757` | `0xC26646` |
| OpenAI / Codex | `0x34D399` | `0x059669` |
| Google / Antigravity | `0x22D3EE` | `0x0891B2` |

### 2.2 跨端热力图绝对色阶（单一真相源）

移动端月历热力图与 365 天用量小组件严格从 [`Sources/TokenMeterApp/Resources/token-heatmap-bands.json`](../../Sources/TokenMeterApp/Resources/token-heatmap-bands.json) 生成，禁止独立维护色值：

| `minimumTokens` | 语义 | Dark | Light | 文字墨色规则 |
| --- | --- | --- | --- | --- |
| `0` | 零用量 | `#181D26` | `#ECEFF4` | 使用 `muted` |
| `1` | 1+ | `#4d7c97` | `#5289ac` | 按相对亮度自动取白/深炭 |
| `100,000,000` | 100M+ | `#4c8dd8` | `#3476be` | 同上 |
| `300,000,000` | 300M+ | `#2ba2b5` | `#00798f` | 同上 |
| `600,000,000` | 600M+ | `#45b68b` | `#087559` | 同上 |
| `1,000,000,000` | 1B+ | `#d0ad48` | `#866200` | 同上 |
| `2,000,000,000` | 2B+ | `#f4a5a0` | `#b82f39` | 同上 |

- 未来日期不参与分档，仅显示极淡中性边框；今日格增加 `1.5pt` `token` 描边高亮；点选日期在月历中加高对比轮廓并在下方或抽屉显示明细。

---

## 3. 圆角、间距与排版标尺

### 3.1 圆角阶梯（收敛臃肿旧圆角）

| 元素类型 | 圆角 | 说明 |
| --- | --- | --- |
| 主卡片 / Hero 卡 / 设置分组卡 | `14–16pt` | 取代旧版 `20pt`，紧凑利落 |
| 紧凑网格卡（总览额度 2×2、即将重置、3 格对比卡） | `12–14pt` | 与主卡片保持清晰层级 |
| 卡内嵌条 / Top 模型行 / 快捷报表按钮 / 分段外框 | `8–10pt` | 嵌套内圆角与父容器保持同心感 |
| 微标 / 信号胶囊 / 热力图日历格 | `4–6pt` | 状态胶囊（含圆点）可用 `10pt` |
| 连续进度条 / 胶囊按钮 / iOS 26 底栏 | `height / 2`（全胶囊） | 悬浮底栏高度 `56–58pt`，圆角 `28–29pt` |
| Sheet 顶部外圆角 | 系统原生（约 `26–28pt`） | 保持系统原生呈现 |
| 主屏 Widget 外圆角 | 系统容器圆角（`ContainerRelativeShape`） | 内部子卡 `10pt` |

### 3.2 间距与触控基准

- **iPhone 内容水平边距**：`16pt`（`≤ 375pt` 屏幕可微收至 `14pt`）；区块纵向间距 `10–14pt`；卡片内边距 `11–15pt`；
- **iPad 横屏分栏**：左侧导航栏固定 `232pt`（可收起至 `64pt` 图标轨），主内容边距 `22pt`，双栏卡片列间距 `14pt`；
- **最小触控热区**：所有按钮、关闭键、设置行、可点额度卡与模型行均保持 `≥ 44×44pt` 有效点击热区（视觉圆形图标按钮 `30–32pt` 需扩展 `.contentShape` 命中区）。

### 3.3 字号与等宽数字规范

全部 Token 数、美元金额、百分比、倒计时与日期序号强制 `.monospacedDigit()`（关键数字优先 `.design(.monospaced)`），后台刷新原位更新绝不抖动：

| 角色 | 字号 / 字重 | 字体语义 | 适用场景 |
| --- | --- | --- | --- |
| Hero Metric | `32–34pt / Bold` | Mono (`monospacedDigit`) | 总览今日总 Token |
| Primary KPI | `20–24pt / Bold` | Mono (`monospacedDigit`) | 额度剩余 %、本月累计、小组件主数字 |
| Page Title | `20pt / Bold` | System Sans | 一级页原生标题（额度 / 统计 / 设备 / 设置） |
| Card / Sheet Title | `14–16pt / Semibold–Bold` | System Sans | Hero 标题、供应商卡头、Sheet 顶栏标题 |
| Section / Body | `12–13pt / Medium–Semibold` | System Sans | 区块标题、分段控件、设置行标题、窗口名 |
| Model / Metric Row | `11–12pt / Medium–Semibold` | Mono | 模型名、Top 3 Token、估值金额 |
| Caption / Badge / Tab | `9–11pt / Medium–Semibold` | System Sans / Mono | 底部 Tab 标签（`10pt`）、缩水/状态微标、倒计时、缓存命中率 |

---

## 4. 全端统一额度健康阈值与进度条规范

### 4.1 阈值函数（主 App + WidgetKit 统一单一来源）

同步重构 `Apple/App/QuotaPage.swift` 的 `quotaTone(_:at:)` 与 `Apple/Shared/MeterWidgetFace.swift` 的 `quotaInk(_:)`，**严禁主 App 与小组件各自维护不同阈值**：

| 条件 | 语义态 | 颜色槽位 | 说明 |
| --- | --- | --- | --- |
| 已过重置时间或 `remainingPercent == nil` | `neutral` | `MeterColors.muted` | 过期 / 待刷新 / 未知 |
| `remainingPercent <= 20`（含 `0%`） | `danger` | `MeterColors.danger` | 低余量 / 已用尽（修正旧版小组件 `0%` 显黄的缺陷） |
| `21 <= remainingPercent <= 44` | `warning` | `MeterColors.warning` | 余量偏紧 |
| `remainingPercent >= 45` | `success` | `MeterColors.success` | 健康余量（修正旧版小组件健康态用青色的问题） |

### 4.2 连续圆角进度条

- 全 App（总览额度卡、额度页窗口行、窗口详情抽屉）与全部主屏小组件统一采用**精致连续圆角进度条**（高 `5–7pt`，轨道 `MeterColors.raised`，前景为对应健康色），彻底取代旧版 `QuotaMeter` 的 20 格粗颗粒胶囊；
- 锁屏圆形组件使用 `Gauge(.accessoryCircular)` 连续弧环，全彩预览与主屏保持统一健康色逻辑，锁屏单色态由系统渲染。

---

## 5. 固定 5 Tab 信息架构与页面交互规范

### 5.1 固定 5 个一级入口（iPhone / iPad 100% 同构）

彻底移除旧版「8 选 5 自定义底部栏」配置与空态「其他页面」兜底菜单。iPhone 底部 Tab 与 iPad 左侧栏固定为以下 5 项（顺序一致）：

| 顺序 | 标识符 | 中文 | English | SF Symbol |
| --- | --- | --- | --- | --- |
| 1 | `overview` | `总览` | `Overview` | `square.grid.2x2` |
| 2 | `quotas` | `额度` | `Quotas` | `gauge.with.dots.needle.33percent` |
| 3 | `analytics` | `统计` | `Analytics` | `chart.bar.xaxis` |
| 4 | `devices` | `设备` | `Devices` | `laptopcomputer` |
| 5 | `settings` | `设置` | `Settings` | `gearshape` |

### 5.2 顶栏清爽原则

- **仅「总览」**在 iPhone 顶栏左侧展示轻量 `TokenMeter` 品牌标识（iPad 品牌标识位于侧栏顶部）；
- 其余 4 个一级页（`额度`、`统计`、`设备`、`设置`）顶栏仅显示原生清晰页面标题，不再全站重复挂品牌 Logo；
- **移除总览右上角「深浅切换」按钮**（主题切换统一收口在「设置 → 外观与语言」），总览右上角仅保留清爽的刷新按钮。

### 5.3 各核心页面与抽屉要点

1. **总览（此刻态势，瘦身聚焦）**：
   - **今日用量 Hero 卡**：日期 + 同步态微标（`已同步 / 缓存`）+ 今日总 Token + 较昨日变化 + `≈ $` + `API 等值` 微标 + `† N 条未知价格`（仅存在未知价格时显示）+ 来源设备与缓存命中率 + 紧凑 **今日 Top 3 模型微行**（点击直达模型详情）；
   - **套餐额度（最多 4 张 2×2 紧凑卡）**：每张卡**直接可点击**打开对应窗口详情抽屉；卡片呈现供应商、窗口标签、剩余 %、**重置倒计时**、连续进度条、`≈ $` 可用估值及精简信号微标（`较近4轮 -14%` / `稳定 +2%` / `低余量`）；
   - **近 7 天轻量脉搏**：7 天累计 Token 与费用 + 7 柱轻量图 + 右上角 `周报 ›`；
   - **移出总览**：重型月历热力图、底部重复「设备用量」与「近 7 天常用模型」不再堆在 iPhone 总览（iPad 横屏宽屏总览右侧保留 12 月热力图与即将重置，充分利用双栏空间）。
2. **额度（核心防缩水护城河）**：
   - 去掉顶部巨型「额度预估」跳板卡，页顶采用原生两段分段控件：`额度与估值 | Token 方案`（`Quotas | Plans`）；
   - `额度与估值` 视图：
     - 顶部紧凑「即将重置」3 格横向条卡（倒计时 + 剩余 %，点击直达对应窗口详情）；
     - 供应商账户卡**第一层直接亮出**：窗口名 + 倒计时 + 剩余 % + 连续进度条 + **`可用 ≈ $88` + `整窗 ≈ $142` + 防缩水徽章（`较近4轮 -14%` / `稳定 +2%` / `样本积累中`）**；设定默认 Token 方案时在进度条下方嵌入一行安静的模型余量预估条（单模型单行、多模型紧凑枚举）。
   - **窗口详情抽屉（`QuotaDetailSheet`）**：
     - 顶部毛玻璃导航栏增加**显式圆形关闭按钮（`×`）**，支持点按关闭与手势下拉关闭；
     - 顶部标签只显示窗口名或「余额」。整排保留 `line` 边框，选中项使用 `primary` 实底与 `onPrimary` 文字，深色保留 `edge` 内描边，浅色保留轻阴影。两项等宽，超过两项时单行横滑并定位到选中项，辅助功能大字号使用系统菜单。余量、估值或余额显示在下方详情卡。
     - **3 格轮次对比汇总**（置于 4 轮折线图上方）：`本轮整窗` | `近 4 轮均值` | `较均值`（缩水超阈值时附琥珀微描边警示）；
     - `估算依据 · 近 4 轮走势` 折线图（`0%–100%` 每 5% 分段）+ **近期样本（5% 分段归因卡）** + `本窗模型明细`：
       - 每条 5% 样本行除消耗进度、采集设备/时间与 API 等值费用外，必须补充两项关键归因信息：
         1. **API 缓存命中率**：以翠绿微标或清晰绿字展示该 5% 分段的加权缓存命中率（`缓存命中 89.2%` / `Cache 89.2%`）；该分段无输入缓存读数时显式标注 `缓存命中 —` / `Cache —`，禁止隐藏或抹零；
         2. **模型用量（`模型用量` / `Model usage`）**：首条最近样本默认展开，在分隔线下方以 `模型用量` 标签列举该分段内各模型的 Token 与费用明细（如 `claude-opus-4-6 · 14.2M · $4.80`、`claude-sonnet-4-5 · 8.6M · $2.30`）；其余历史样本默认折叠为单行紧凑摘要（`模型用量：Opus 13.8M · Sonnet 6.2M`），点按即可展开全量明细。
   - **Token 方案主视图与编辑抽屉（`09-iPhone-Quota-Plans-Dark`）**：
     - 页顶分段切至 `Token 方案` 后，顶部并排提供供应商选择器、方案选择器与 `⋯` 操作菜单；
     - Antigravity 双池（`Gemini 池` + `Claude / GPT 池`）在同一张预估 Hero 卡内汇总总预计可用 Token 与 API 等值费用，并按池分组展示各模型配比、近 14 天实测缓存命中率与折算综合单价（`$/1M`）；
     - 编辑方案抽屉采用原生毛玻璃顶栏（`取消` / `编辑方案` / 实心青色 `保存`），包含方案名称、参考账号、默认开关、`预算比例 | Token 数量` 分段与配比行，底部固定毛玻璃实时预估条。
3. **统计（新增一级分析承接页，含模型排行、模型详情、报表与日期抽屉）**：
   - 顶栏右侧提供原生分享按钮（`趋势与日历`）或日期范围胶囊菜单（`模型排行`），页顶分段切换：`趋势与日历 | 模型排行`（`Trends | Models`）；
   - `趋势与日历`：本月汇总卡（带月份切换 + `周报 / 月报` 快捷入口）+ 月历热力图（点日期弹出「日期详情抽屉」：`12-iPhone-Reports-And-DaySheet-Dark` 右屏，毛玻璃顶栏带活跃档位色块、日期星期与显式圆形关闭键 `×`，内含当日 Token / 费用 / 缓存命中率 3 格汇总、当日模型用量与多设备拆分）+ 选中日期快览条 + 近 7 天趋势（含 `Token | 花费` 切换）；
   - `周报 / 月报`（`12-iPhone-Reports-And-DaySheet-Dark` 左屏）：顶栏突出 `分享月报` 按钮，内含周期同比 Hero 卡、每日 Token & 费用组合走势图与 2×2 用量分析洞察卡（日均、峰值日、主力模型、缓存读取占比）；
   - `模型排行` 与 `模型详情`（`10-iPhone-Models-And-Detail-Dark`）：排行页提供日期范围菜单、总 Token / 总估算费用双汇总卡、`按 Token | 按费用` 排序分段与 Agent 筛选；点按任意模型进入无底栏原生二级「模型详情」页，展示占比 Hero 卡（含输入/输出/缓存 3 格）、30 天平滑趋势折线图（带选中点读数与 `Token | 费用` 切换）及分设备拆解卡。
4. **设备与连接路径（`11-iPhone-Devices-And-Connection-Dark`）**：
   - 「设备」一级页采用无 Logo 原生顶栏（`设备` + 实心 `+` 添加 + 刷新）、日期范围与 `Token | 费用` 切换、设备合计卡、带占比条与缓存命中率的设备排行，以及底部可点「我的连接」来源卡；
   - 「连接路径详情」二级页（可从「设备 → 我的连接」或「设置 → 数据连接」直达）：状态与实测延迟 Hero 卡（带 `立即测速` 与 `刷新用量` 操作）、可用路径列表（局域网直连 / 公网中继、可达状态与毫秒数、独立 `⋯` 菜单）、选路策略（`自动择优 | 按优先级顺序`），以及页底红色危险操作「移除此数据来源」。
5. **设置**：
   - **外观与语言**：`主题外观`（`跟随系统 / 深色 / 浅色`）+ **新增 `界面语言`（`跟随系统 / 简体中文 / English`）**；
   - **数据连接**：`当前来源`、`连接路径` 由旧版只读文本改为**可点击行（带右箭头 `›`）**，点击直达连接路径管理与测速页；保留最近同步时间行；
   - **移除「底部导航」入口**；保留「小组件预览」入口与精简关于行。
6. **WidgetKit 小组件（全彩深色 / 原生浅色 / 锁屏）**：
   - 全部 8 款主屏小组件与 2 款锁屏小组件切至 2.5 双主题色板、统一红/黄/绿额度阈值与连续进度条，支持中英双语自适应与防截断。

---

## 6. 中英双语规范（`system | zh-CN | en`）与防溢出约束

与桌面端 `Electron/src/renderer/i18n/` 及菜单栏 `Sources/TokenMeterApp/MenuBarStrings.swift` 保持术语 100% 同源：

### 6.1 核心双语术语对照表

| 场景 / 位置 | 简体中文 (`zh-CN`) | English (`en`) | 窄屏防溢出说明 |
| --- | --- | --- | --- |
| 底部 Tab 1–5 | `总览` / `额度` / `统计` / `设备` / `设置` | `Overview` / `Quotas` / `Analytics` / `Devices` / `Settings` | 375–393pt 下 10pt 单行，严禁折行 |
| 总览顶卡标题 | `今日用量` | `Today` | 避免使用 `Today's Usage` 挤压日期 |
| 同步态徽章 | `已同步` / `缓存` | `Synced` / `Cached` | 固定不换行 |
| 费用语义微标 | `API 等值` | `API eq.` | 始终使用缩写 `API eq.` |
| 未知价格警示 | `† N 条未知价格` | `† N unpriced` | 窄屏使用短写，省略 `events` |
| 缓存命中率 | `缓存命中 89.4%` | `Cache hit 89.4%` | — |
| 额度页分段 | `额度与估值` \| `Token 方案` | `Quotas` \| `Plans` | 移动端分段用短标签，避免 `Quotas & Valuation` 过宽 |
| 统计页分段 | `趋势与日历` \| `模型排行` | `Trends` \| `Models` | 同上，保证两段等宽舒适留白 |
| 即将重置 | `即将重置` | `Upcoming Resets` | — |
| 重置倒计时 | `2d 14h 重置` | `2d 14h` / `Resets in 2d 14h` | 2×2 窄卡内英文省去 `Resets in` 直接写 `2d 14h` |
| 估值与防缩水 | `可用 ≈ $88` / `整窗 ≈ $142` | `Avail. ≈ $88` / `Full ≈ $142` | 2×2 窄卡内直接写 `≈ $88` |
| 缩水 / 稳定微标 | `较近4轮 -14%` / `稳定 +2%` / `样本积累中` / `低余量` | `-14% 4-rd` / `Stable +2%` / `Collecting` / `Low` | 详情抽屉内可用完整写法 `-14.0% vs 4-rd avg` |
| 3 格轮次对比 | `本轮整窗` / `近 4 轮均值` / `较均值` | `Current` / `4-rd avg` / `vs. avg` | 等宽 3 列零截断 |
| 窗口详情区块 | `官方余量` / `估算依据` / `本窗模型明细` | `Official Remaining` / `Valuation Basis` / `Window Models` | — |
| 近期样本归因 | `近期样本 · 5% 分段` / `缓存命中 89.2%` / `缓存命中 —` / `模型用量` | `Recent samples · 5%` / `Cache 89.2%` / `Cache —` / `Model usage` | 折叠行英文摘要可用 `Models: Opus 13.8M · Sonnet 6.2M` |
| Token 方案编辑 | `编辑方案` / `预算比例` \| `Token 数量` / `实时预估` | `Edit Plan` / `Budget %` \| `Token count` / `Live estimate` | 分段短标签确保 375–393pt 单行 |
| 连接路径管理 | `我的连接` / `连接路径` / `立即测速` / `自动择优` \| `按优先级顺序` / `移除此数据来源` | `My Connection` / `Connection Paths` / `Test Latency` / `Auto Best` \| `Priority Order` / `Remove Source` | — |
| 报表与日期抽屉 | `周报` / `月报` / `分享月报` / `多设备拆分` | `Weekly` / `Monthly` / `Share` / `By Device` | 顶栏分享按钮英文用短标签 `Share` 防挤压标题 |
| 设置分区与控件 | `外观与语言` / `数据连接` / `当前来源` / `连接路径` / `小组件预览` | `Appearance & Language` / `Data Connection` / `Active Source` / `Connection Paths` / `Widget Gallery` | — |
| 主题与语言选项 | `跟随系统` / `深色` / `浅色` · `简体中文` / `English` | `System` / `Dark` / `Light` · `简体中文` / `English` | 语言名始终使用端名（Endonym） |

### 6.2 窄屏与动态字号（Dynamic Type）开发铁律

- 所有底部 Tab、分段控件、状态微标与数值读数设置 `.lineLimit(1)` + `.minimumScaleFactor(0.8)`（金额与百分比允许下探至 `0.7`）；
- 模型名与长设备名使用 `.lineLimit(1)` + `.truncationMode(.middle)`，保护右侧 Token、金额与倒计时列不被挤压；
- `dynamicTypeSize.isAccessibilitySize` 时，2×2 额度网格自动降级为单列，双列 KPI 自动垂直堆叠；
- 日期、星期与相对时间格式化统一跟随用户选择的 `AppLanguage` 对应 `Locale`（`zh_CN` / `en_US`），不硬编码中文。

---

## 7. 设计稿画板总览与高清预览

- 窗口详情见 PenDeck `token-meter/mobile` 第 5 版的「窗口详情」页 `o4yq3`，含中文深色窗口 `VQJFb`、英文浅色窗口 `PbufU`、中文浅色余额 `x1Cia` 和英文深色大字号菜单 `nBktc`。[查看画板](https://pendeck.luwei.host/d/token-meter/mobile)
- [2.5 整页设计参考](token-meter-mobile.pen)
- **高清逐画板预览图目录**：`docs/mobile/previews/`

| 序号 | 画板名称 | 尺寸 | 覆盖核心场景 | 预览图 |
| --- | --- | --- | --- | --- |
| 1 | `01-iPhone-Overview-Dark` | `393×852` | 总览 · 深色 · 中文（瘦身后首屏、紧凑 Top 3、可点 2×2 额度卡含倒计时/估值/缩水微标、7 天脉搏、固定 5 Tab Liquid Glass 底栏） | [01-iPhone-Overview-Dark.png](previews/01-iPhone-Overview-Dark.png) |
| 2 | `02-iPhone-Overview-Light-EN` | `393×852` | 总览 · 原生瓷白浅色 · English（浅色主色对比度、未知价格警示、英文 5 Tab 与窄卡零溢出验证） | [02-iPhone-Overview-Light-EN.png](previews/02-iPhone-Overview-Light-EN.png) |
| 3 | `03-iPhone-Quotas-Dark` | `393×852` | 额度 · 深色 · 中文（原生无 Logo 顶栏、分段 `额度与估值 \| Token 方案`、紧凑即将重置、一层估值/缩水信号与连续进度条） | [03-iPhone-Quotas-Dark.png](previews/03-iPhone-Quotas-Dark.png) |
| 4 | `04-iPhone-Quota-Detail-Sheet-Dark` | `393×852` | 额度窗口详情抽屉 · 深色 · 中文（毛玻璃顶栏显式关闭键 `×`、窗口切换、3 格轮次对比、4 轮防缩水折线图、**5% 近期样本含 API 缓存命中率与展开/折叠模型用量明细**、本窗模型明细） | [04-iPhone-Quota-Detail-Sheet-Dark.png](previews/04-iPhone-Quota-Detail-Sheet-Dark.png) |
| 5 | `05-iPhone-Analytics-Dark` | `393×852` | 统计 · 深色 · 中文（分段 `趋势与日历 \| 模型排行`、本月汇总与周报/月报入口、7 档绝对色阶月历热力图、选中日快览与近 7 天趋势） | [05-iPhone-Analytics-Dark.png](previews/05-iPhone-Analytics-Dark.png) |
| 6 | `06-iPhone-Settings-Dark-Light` | `820×852` | 设置页 · 深色中文 & 原生浅色英文双屏对照（主题 + 语言切换、可点击「数据连接 ›」、移除自定义底栏、浅色 `OnPrimary` 纯白对比度验证） | [06-iPhone-Settings-Dark-Light.png](previews/06-iPhone-Settings-Dark-Light.png) |
| 7 | `07-iPad-Overview-Dark` | `1194×834` | iPad 横屏 · 深色 · 中文（同构 5 项左侧栏、全宽 Hero 含 Top 3、双栏额度/脉搏 + 12 月热力图 + 即将重置） | [07-iPad-Overview-Dark.png](previews/07-iPad-Overview-Dark.png) |
| 8 | `08-Widgets-Dark-Light` | `880×740` | WidgetKit · 深色中文 & 原生浅色英文双主题对照（今日用量、下一次重置、4 账户统一红黄绿阈值、365 天 7 档热力图、锁屏圆形与矩形组件） | [08-Widgets-Dark-Light.png](previews/08-Widgets-Dark-Light.png) |
| 9 | `09-iPhone-Quota-Plans-Dark` | `820×852` | Token 方案与编辑抽屉 · 深色 · 中文（左屏 Antigravity 双池预估与缓存折算单价，右屏编辑方案抽屉含预算比例/Token 数量分段与底部实时预估） | [09-iPhone-Quota-Plans-Dark.png](previews/09-iPhone-Quota-Plans-Dark.png) |
| 10 | `10-iPhone-Models-And-Detail-Dark` | `820×852` | 模型排行与模型详情 · 深色 · 中文（左屏统计模型排行含日期范围与排序，右屏模型详情二级页含占比 Hero、30 天平滑趋势折线图与分设备拆解） | [10-iPhone-Models-And-Detail-Dark.png](previews/10-iPhone-Models-And-Detail-Dark.png) |
| 11 | `11-iPhone-Devices-And-Connection-Dark` | `820×852` | 设备页与连接路径详情 · 深色 · 中文（左屏设备用量排行与我的连接来源卡，右屏连接状态/延迟测速、局域网/中继路径管理、选路策略与移除来源） | [11-iPhone-Devices-And-Connection-Dark.png](previews/11-iPhone-Devices-And-Connection-Dark.png) |
| 12 | `12-iPhone-Reports-And-DaySheet-Dark` | `820×852` | 月报与日历日期详情抽屉 · 深色 · 中文（左屏月报周期同比、每日双指标走势、2×2 用量分析与分享月报，右屏日期详情抽屉含显式关闭键与模型/多设备明细） | [12-iPhone-Reports-And-DaySheet-Dark.png](previews/12-iPhone-Reports-And-DaySheet-Dark.png) |
