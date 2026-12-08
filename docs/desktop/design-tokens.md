# TokenMeter Desktop 2.5 — Design Tokens & 组件交互规范

> 本文档是 TokenMeter 桌面端全面重构（路线 2.5：**克制精密仪器风**）的权威 Design Tokens 与组件交互规范，与唯一视觉源文件 [token-meter-desktop.pen](token-meter-desktop.pen) 同源对齐，供 Electron（Tailwind v4 + shadcn/ui）与 macOS 菜单栏（SwiftUI `MBTheme`）开发直接落地。

---

## 1. 视觉方向与核心原则

- **基调（路线 2.5：克制精密仪器风）**：彻底告别旧版 Coolnight 偏重青蓝网格与粗描边，改用低饱和深炭黑 / 石墨灰深色画布（默认）与温润瓷白原生浅色主题（非深色机械反色）；依靠极细 1px 中性分隔线与微弱表面阶梯建立层次，让核心指标、防缩水走势和实时状态从安静表面自然浮现。
- **克制的品牌数据语义色**：青色（Token）、柔和紫（API 等值花费 / 整窗估值）、翠绿（健康 / 稳定 / 运行中）、琥珀黄（消耗偏快 / 疑似缩水 / 待确认 / 未知价格）、珊瑚红（低余量 / 耗尽 / 错误）、天蓝（待输入）**仅用于数据可视化、额度健康与实时态**，不用于装饰性导航边框或全屏渐变。
- **数据诚实性优先**：
  - 缺失价格记录必须带琥珀警示标（`† 含 N 条未知价格`），**严禁静默抹零为 `$0`**；
  - 估算费用统一带 `≈` 与 `API 等值` / `API eq.` 语义标签，明确区分于订阅实付账单；
  - 离线或部分来源陈旧设备必须显式标注上次联系时间与来源滞后提示，不做伪造补齐；
  - 多设备态下「实时会话 / 项目 / 会话」标注 `仅本机` / `Local only`，单设备态隐藏设备切换器与冗余角标。

---

## 2. 双主题精确色板（CSS Variables）

以下 Token 取代历史 `Electron/src/renderer/styles.css` 中的 Coolnight 变量，作为 Electron 渲染层唯一主题真相源（通过 `<html data-theme="dark" | "light">` 切换）：

```css
:root,
:root[data-theme="dark"] {
  color-scheme: dark;

  /* ── Surface & Canvas（深炭黑 / 石墨灰阶梯） ── */
  --bg: #0b0d11;
  --sidebar-bg: #0e1116;
  --surface: #12161d;
  --surface-2: #181d26;
  --surface-hover: #1e2531;
  --surface-popover: #151a23;
  --track: #181d26;
  --scrim: rgba(4, 6, 10, 0.62);

  /* ── Hairline Borders（极细中性分隔） ── */
  --border: #222936;
  --border-strong: #2e3748;

  /* ── Typography Hierarchy（均满足 WCAG AA） ── */
  --fg: #f1f5f9;            /* 主文字 ~16.1:1 on --surface */
  --fg-secondary: #94a3b8;  /* 次级标签 ~6.7:1 on --surface */
  --fg-muted: #738299;      /* 辅助说明/时间戳/UUID ~4.7:1 on --surface */

  /* ── Brand & Semantic Data Anchors ── */
  --accent: #22d3ee;        /* Token 主色 / 强调数据 */
  --accent-solid: #06b6d4;  /* Primary Button 实心底 */
  --accent-hover: #0891b2;
  --on-accent: #04151c;     /* Primary Button 文字 */
  --focus: #22d3ee;
  --tint-accent: rgba(34, 211, 238, 0.10);

  --cost: #a78bfa;          /* 估算花费 / 整窗 API 等值 */
  --tint-cost: rgba(167, 139, 250, 0.10);

  --ok: #34d399;            /* 额度健康 / 稳定 / 执行中 */
  --tint-ok: rgba(52, 211, 153, 0.10);

  --warn: #fbbf24;          /* 缩水预警 / 待确认 / 未知价格 */
  --tint-warn: rgba(251, 191, 36, 0.10);

  --danger: #f87171;        /* 低余量 / 用尽 / 报错 */
  --danger-solid: #ef4444;
  --tint-danger: rgba(248, 113, 113, 0.11);

  --info: #38bdf8;          /* 实时会话 · 待输入 */
  --tint-info: rgba(56, 189, 248, 0.10);

  /* ── Elevation ── */
  --shadow-popover: 0 12px 32px rgba(0, 0, 0, 0.45), 0 0 0 1px #2e3748;
  --shadow-drawer: -12px 0 36px rgba(0, 0, 0, 0.50);

  /* ── Chart Series & Stacked Segments ── */
  --s1: #22d3ee;  /* Claude Code / Primary */
  --s2: #a78bfa;  /* Codex CLI / Cost */
  --s3: #34d399;  /* OpenCode / Cache Write */
  --s4: #fbbf24;  /* Antigravity / Caution */
  --s5: #fb7185;  /* Coral */
  --s6: #38bdf8;  /* Sky */
  --chart-grid: #1e2531;
  --chart-axis: #738299;

  /* ── Relative 5-Band Heatmap（花费 / 会话 / 事件模式） ── */
  --heat-0: #181d26;
  --heat-1: #164e63;
  --heat-2: #0e7490;
  --heat-3: #06b6d4;
  --heat-4: #22d3ee;
}

:root[data-theme="light"] {
  color-scheme: light;

  /* ── Surface & Canvas（原生瓷白工作区） ── */
  --bg: #f5f6f8;
  --sidebar-bg: #f9fafb;
  --surface: #ffffff;
  --surface-2: #f0f2f5;
  --surface-hover: #e8ecf1;
  --surface-popover: #ffffff;
  --track: #f0f2f5;
  --scrim: rgba(15, 23, 42, 0.28);

  /* ── Hairline Borders ── */
  --border: #e3e7ee;
  --border-strong: #cbd3df;

  /* ── Typography Hierarchy ── */
  --fg: #0f172a;            /* 主文字 ~17.8:1 on #fff */
  --fg-secondary: #475569;  /* 次级标签 ~7.0:1 on #fff */
  --fg-muted: #64748b;      /* 辅助说明 ~4.8:1 on #fff */

  /* ── Brand & Semantic Data Anchors ── */
  --accent: #0891b2;
  --accent-solid: #0891b2;
  --accent-hover: #0e7490;
  --on-accent: #ffffff;
  --focus: #0891b2;
  --tint-accent: rgba(8, 145, 178, 0.08);

  --cost: #7c3aed;
  --tint-cost: rgba(124, 58, 237, 0.08);

  --ok: #059669;
  --tint-ok: rgba(5, 150, 105, 0.08);

  --warn: #b45309;
  --tint-warn: rgba(217, 119, 6, 0.09);

  --danger: #dc2626;
  --danger-solid: #dc2626;
  --tint-danger: rgba(220, 38, 38, 0.08);

  --info: #0284c7;
  --tint-info: rgba(2, 132, 199, 0.08);

  /* ── Elevation ── */
  --shadow-popover: 0 10px 28px rgba(15, 23, 42, 0.10), 0 0 0 1px #cbd3df;
  --shadow-drawer: -10px 0 30px rgba(15, 23, 42, 0.12);

  /* ── Chart Series & Stacked Segments ── */
  --s1: #0891b2;
  --s2: #7c3aed;
  --s3: #059669;
  --s4: #d97706;
  --s5: #e11d48;
  --s6: #0284c7;
  --chart-grid: #e8ecf1;
  --chart-axis: #64748b;

  /* ── Relative 5-Band Heatmap（花费 / 会话 / 事件模式） ── */
  --heat-0: #eceff4;
  --heat-1: #cffafe;
  --heat-2: #67e8f9;
  --heat-3: #0891b2;
  --heat-4: #155e75;
}
```

### 2.1 供应商视觉标识微点（仅用于卡片头与图例辨识）

| 供应商 | Dark Hex | Light Hex |
| --- | --- | --- |
| Anthropic / Claude | `#D97757` | `#C26646` |
| OpenAI / Codex | `#34D399` | `#059669` |
| Google / Antigravity | `#22D3EE` | `#0891B2` |

---

## 3. Tailwind v4 `@theme inline` 映射

供 `Electron/src/renderer/tailwind.css` 直接对接 shadcn/ui (Radix UI) 语义槽位，深浅切换自动跟随 `<html data-theme>`：

```css
@custom-variant dark (&:where([data-theme="dark"], [data-theme="dark"] *));

@theme inline {
  --color-background: var(--bg);
  --color-foreground: var(--fg);
  --color-sidebar: var(--sidebar-bg);
  --color-card: var(--surface);
  --color-card-foreground: var(--fg);
  --color-popover: var(--surface-popover);
  --color-popover-foreground: var(--fg);
  --color-primary: var(--accent-solid);
  --color-primary-foreground: var(--on-accent);
  --color-secondary: var(--surface-2);
  --color-secondary-foreground: var(--fg);
  --color-muted: var(--surface-2);
  --color-muted-foreground: var(--fg-muted);
  --color-accent: var(--surface-hover);
  --color-accent-foreground: var(--fg);
  --color-destructive: var(--danger-solid);
  --color-destructive-foreground: #ffffff;
  --color-border: var(--border);
  --color-input: var(--border-strong);
  --color-ring: var(--focus);

  /* TokenMeter 语义数据扩展 */
  --color-tm-token: var(--accent);
  --color-tm-cost: var(--cost);
  --color-tm-ok: var(--ok);
  --color-tm-warn: var(--warn);
  --color-tm-danger: var(--danger);
  --color-tm-info: var(--info);

  /* Radius Scale */
  --radius-sm: 0.375rem;  /* 6px: segmented item, small tag */
  --radius-md: 0.5rem;    /* 8px: button, input, select, nav item */
  --radius-lg: 0.75rem;   /* 12px: card, panel */
  --radius-xl: 0.875rem;  /* 14px: modal, showcase container */

  /* Typography */
  --font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Noto Sans SC", system-ui, sans-serif;
  --font-mono: "JetBrains Mono", "SF Mono", ui-monospace, Menlo, monospace;
}
```

---

## 4. Swift `MBTheme` 同步映射（macOS 菜单栏弹窗）

对应 `Sources/TokenMeterApp/PopoverView.swift` 中的 `struct MBTheme`（共 **14** 个颜色字段，保持字段名不变，直接平滑升级色板，实现主窗口与菜单栏弹窗视觉统一）：

| `MBTheme` 字段 | 对应桌面 Token | `MBTheme.dark` | `MBTheme.light` |
| --- | --- | --- | --- |
| `bg` | `--bg` | `Color(hex: 0x0B0D11)` | `Color(hex: 0xF5F6F8)` |
| `surface` | `--surface` | `Color(hex: 0x12161D)` | `Color(hex: 0xFFFFFF)` |
| `surface2` | `--surface-2` | `Color(hex: 0x181D26)` | `Color(hex: 0xF0F2F5)` |
| `fg` | `--fg` | `Color(hex: 0xF1F5F9)` | `Color(hex: 0x0F172A)` |
| `fg2` | `--fg-secondary` | `Color(hex: 0x94A3B8)` | `Color(hex: 0x475569)` |
| `muted` | `--fg-muted` | `Color(hex: 0x738299)` | `Color(hex: 0x64748B)` |
| `border` | `--border` | `Color(hex: 0x222936)` | `Color(hex: 0xE3E7EE)` |
| `accent` | `--accent` | `Color(hex: 0x22D3EE)` | `Color(hex: 0x0891B2)` |
| `onAccent` | `--on-accent` | `Color(hex: 0x04151C)` | `Color(hex: 0xFFFFFF)` |
| `ok` | `--ok` | `Color(hex: 0x34D399)` | `Color(hex: 0x059669)` |
| `warn` | `--warn` | `Color(hex: 0xFBBF24)` | `Color(hex: 0xB45309)` |
| `danger` | `--danger` | `Color(hex: 0xF87171)` | `Color(hex: 0xDC2626)` |
| `tintWarn` | `--tint-warn` | `Color(hex: 0xFBBF24).opacity(0.10)` | `Color(hex: 0xD97706).opacity(0.09)` |
| `tintDanger` | `--tint-danger` | `Color(hex: 0xF87171).opacity(0.11)` | `Color(hex: 0xDC2626).opacity(0.08)` |

> 说明：菜单栏常驻 16 种状态栏样式（`MenuBarStyleViews.swift`）继续使用系统语义色，不在本轮修改范围内。

---

## 5. 跨端热力图色阶对齐（`token-heatmap-bands.json`）

严格遵循 [docs/month-heatmap.md](../month-heatmap.md) 的绝对 Token 阈值语义。**全部 6 个非零活跃档位色值保持完全不变**；仅提议将 **零用量档（`minimumTokens: 0`）** 同步至新画布中性色，消除旧海蓝底色格在新石墨/瓷白卡片上的色相突兀：

| 档位 (`minimumTokens`) | 语义 | Dark 现值 → **建议同步值** | Light 现值 → **建议同步值** | 备注 |
| --- | --- | --- | --- | --- |
| `0` | 零用量 | `#032138` → **`#181D26`** | `#e9f1f7` → **`#ECEFF4`** | **需跨端同步更新 `token-heatmap-bands.json`** |
| `1` | 1+ | `#4d7c97`（不变） | `#5289ac`（不变） | 低档浅蓝 |
| `100,000,000` | 100M+ | `#4c8dd8`（不变） | `#3476be`（不变） | 低档蓝 |
| `300,000,000` | 300M+ | `#2ba2b5`（不变） | `#00798f`（不变） | 中档青 |
| `600,000,000` | 600M+ | `#45b68b`（不变） | `#087559`（不变） | 中高档绿 |
| `1,000,000,000` | 1B+ | `#d0ad48`（不变） | `#866200`（不变） | 高档黄 |
| `2,000,000,000` | 2B+ | `#f4a5a0`（不变） | `#b82f39`（不变） | 峰值红 |

> 当全年热力图切换至「花费 / 会话 / 事件」模式时，使用第 2 节中的 `--heat-0` ~ `--heat-4` 相对 5 档青色阶。

---

## 6. 排版、间距与圆角标尺

### 6.1 字号层级（全部数值强制 `font-variant-numeric: tabular-nums`）

| 角色 | 字号 / 字重 | 字体族 | 适用场景 |
| --- | --- | --- | --- |
| Hero Metric | `34px / 700` | Mono (`tabular-nums`) | 总览今日总 Token、Token 方案整窗总可用 Token |
| Primary KPI | `22–24px / 700` | Mono (`tabular-nums`) | 本周/本月累计、额度剩余 %、分析页周期 KPI |
| Page Title | `18px / 700` | Sans | 顶栏一级页面标题（总览 / 额度 / 用量分析 / 设备 / 设置） |
| Section / Drawer Title | `14–15px / 700` | Sans | 抽屉标题、供应商卡头、设置分区标题 |
| Card Title / Nav | `13px / 600` | Sans | 侧栏导航项、区块小标题、项目/会话主标题 |
| Body / Control | `12px / 500` | Sans / Mono | 按钮、下拉选择、表身、分页 Tab |
| Caption / Badge / Table Header | `10–11px / 500–600` | Sans / Mono | 徽章、重置时间、缓存命中率、表头、UUID 副标签 |

### 6.2 间距与尺寸基准

- **侧栏宽度**：桌面默认 `224px`；窄窗（`720px–959px`）折叠为 `60px` 图标轨（悬停显示 Radix Tooltip）。
- **顶栏高度**：统一固定 `56px`，下边框 `1px solid var(--border)`。
- **右侧滑出抽屉宽度**：`440px–480px`（`≥1280px` 停靠或覆盖均不挤压主表；`<1100px` 统一以带 `var(--scrim)` 遮罩的 Overlay Sheet 滑出）。
- **主内容内边距**：`20px 28px`（分析页高密度视图 `16px 24px`），卡片间网格间距 `12px–16px`，卡片内边距 `14px–18px 18px–22px`。
- **控件标准高度**：主按钮/输入框/下拉选择 `32px`（表单编辑行 `34px`，卡片内轻量操作 `26px–28px`）。

---

## 7. 组件交互状态与响应式/双语开发要点

### 7.1 控件交互状态（shadcn/ui + Radix UI）

- **Hover**：表面抬升至 `--surface-hover`，按钮边框由 `--border` 渐显至 `--border-strong`（`150ms ease`）。
- **Focus-Visible**：统一 `outline: 2px solid var(--focus); outline-offset: 2px;`（输入框使用 `ring-2 ring-ring/40 border-ring`），不得关闭键盘焦点环。
- **Active / Selected**：Tab/导航选中态使用 `--surface-2`（浅色模式在 `--surface-2` 轨道内用实白 `--surface`）+ `1px solid var(--border)`；正在右侧抽屉展开的额度窗口或会话行附加 `1px solid var(--accent)` 强调描边。
- **Disabled**：`opacity: 0.5; pointer-events: none;`。
- **Loading & 增量刷新防抖动**：首次加载使用与卡片/行等高的骨架占位；后台增量刷新时**保留已有读数原位更新**，配合 `tabular-nums` 与固定最小列宽杜绝横向跳动。

### 7.2 实时会话四态脉冲规范

| 状态 | 中文 / English | 主色 Token | 底色 Token | 动效（遵循 `prefers-reduced-motion`） |
| --- | --- | --- | --- | --- |
| Running | `执行中` / `Running` | `--ok` | `--tint-ok` | 轻微脉冲圆点（`2s` 呼吸） |
| Pending Approval | `待确认` / `Approval` | `--warn` | `--tint-warn` | 静态高显琥珀点 + 弱呼吸光晕 |
| Awaiting Input | `待输入` / `Waiting` | `--info` | `--tint-info` | 静态天蓝圆点 |
| Completed | `已结束` / `Done` | `--fg-muted` | `--surface-2` | 静态灰点（总览页自动折叠，全部收口至「用量分析 → 会话」） |

### 7.3 响应式断点与中英双语防溢出（`720px–1440px`）

- **断点策略**：
  - `≥1280px`：完整侧栏（`224px`）+ 3 列额度/会话网格 + 双栏方案编辑器 + 侧滑抽屉；
  - `960px–1279px`：完整侧栏（`224px`）+ 2 列卡片网格 + 抽屉切换为带遮罩覆盖层；
  - `720px–959px`：侧栏自动收起为 `60px` 图标轨（Tooltip 补齐名称）；顶栏筛选控件允许折行至次行筛选条，Hero 与卡片收敛为 1–2 列。
- **中英双语防溢出铁律**（已在 `08-Design-System-Tokens` 实测验证）：
  - 所有导航项、页内 Tab（如 `Quotas & Valuation`、`Token Plans`）、徽章使用 `whitespace-nowrap shrink-0`，容器采用 `min-w-0` + 弹性主区，禁止强行定死窄像素导致英文折两行；
  - 模型名、项目路径、会话标题使用 `truncate` + `title`/Tooltip 展示全文，保护右侧 `Token`、`≈ $`、倒计时列永远不被挤压；
  - 统一使用 `Intl.NumberFormat` / `Intl.DateTimeFormat` / `Intl.RelativeTimeFormat` 跟随 `appLanguage`（`system | zh-CN | en`）格式化。

### 7.4 默认 Token 方案与单/多模型 Token 预估呈现规则

每个供应商（账号/额度池）支持在 `额度 → Token 方案` 中指定一个 **默认方案（`★ 默认`）**。设定默认方案后，`总览` 卡片与 `额度 → 额度与估值` 主界面自动结合该方案配比与近 14 天实测缓存命中率/读写比，将剩余额度折算为具体可用 Token，并在卡片头部保留行内下拉以随时临时切换其他方案。

为解决不同方案包含 **1 个模型 vs 2 个及以上模型** 的展示密度差异，统一遵循以下自适应规则：

| 方案模型数 | 额度主窗口卡片（`03-Quotas-Monitor`） | 总览快览卡片（`01`/`02`）与次级窗口 | 详情抽屉（`03` 右侧） |
| --- | --- | --- | --- |
| **1 个模型**（如 Codex `gpt-5.3-codex`） | 保持紧凑单行，不增加卡片高度：`可用 ≈ $112 · 预计 431M（gpt-5.3-codex）` | 底部单行：`★ 默认方案：gpt-5.3-codex 431M` | 顶部微条展示单模型缓存命中率与余量 |
| **2 个模型**（如 Claude `Opus 60% / Sonnet 40%`） | 主行展示总计 `可用 ≈ $88 · 预计 172M`；进度条下方嵌一条安静的 **模型拆分预估条**（`--bg` 底色、6px 圆角），横向并列展示各模型预计余量与配比：`● Opus 4.6 65M (60%)  ● Sonnet 4.5 107M (40%)` + `按历史缓存预估` | 底部单行紧凑枚举：`★ 默认方案：Opus 65M · Sonnet 107M` | 顶部 `★ 默认方案余量` 条展示各模型余量与合计 |
| **3 个及以上模型**（如 Antigravity 双池） | 主行或紧贴进度条的单行按占比降序展示前 2–3 个模型缩写与预估量（`Opus 83M · Sonnet 111M · Codex 70M`），超出 3 个收敛为 `+N 模型`（悬浮/点开抽屉查看全量） | 优先展示主池前 2 模型（`Pro 51M · Flash 60M`） | 完整列出全部模型及其缓存命中率折算值 |

### 7.5 全年热力图悬浮小窗交互规范

- **满宽排布（禁止右侧常驻拆解栏）**：52 周热力图始终独占卡片 100% 宽度（带 `1月`–`12月` 刻度）；在窄窗（`<960px`）下支持容器横向平滑滚动，绝不被右侧辅助框挤压。
- **沿用既有高效「纯悬浮富明细小窗」交互（零点击、无抽屉、无钉住双弹窗）**：沿用既有 `YearHeatmap.tsx` 与 macOS 菜单栏 `MonthHeatmapView` 经验证的悬浮小窗架构（`createPortal` 挂 `document.body` + `position: fixed`，随视口上下/左右自动防越界翻转），仅升级为 2.5 新视觉 Token（`--surface-popover` + `--border-strong` + `--shadow-popover`，宽 `320–340px`），单窗即可完整容纳当日 5–6 个模型与 5–6 台设备明细：
  - 顶行：日期（`YYYY-MM-DD`）+ 活跃度档位徽章 + 当日缓存命中率；
  - 四栏汇总：`Token` / `花费` / `会话` / `事件`；
  - **`模型` 对齐明细表**：`模型 | Token | 花费 | 命中率`（`tabular-nums`）；
  - **`设备` 对齐明细表**（多设备态显示，超 6 行内部滚动）：`设备 | Token | 花费 | 命中率`（当热力图切换至「会话 / 事件」指标时，模型表按现有契约切换为「项目」明细表）。
- **严格锚定与自动防越界定位规则（禁止硬编码/随意偏置）**：
  - **动态跟随悬浮格/指针**：基于被悬浮格子的实时 `getBoundingClientRect()`（或 Floating UI `offset(10) + flip() + shift({ padding: 12 })`）定位，浮窗小三角箭头始终对准当前悬浮格水平中心；
  - **纵向自动翻转**：默认贴于悬浮格正上方（`bottom = cell.top - 10`）；若上方可用空间不足（`cell.top < popHeight + 16`），自动翻转至悬浮格正下方（`top = cell.bottom + 10`，箭头同步翻至顶部）；
  - **横向视口夹紧**：浮窗 `left` 严格夹在 `[12, window.innerWidth - popWidth - 12]`，窄窗（720px）与边缘格子均永不截断、永不跑偏；页面或热力图发生滚动时立即收起浮窗，避免坐标漂移。

### 7.6 产品文案降噪原则

- **零内部技术术语外露**：界面文案严禁出现底层系统/实现细节（如 `FSEvents`、`appLanguage`、`Intl`、`token-heatmap-bands.json`、`MBTheme`、`Design Tokens`、`工作树归并高密度列表`、`弱化 UUID` 等）。
- **零工程规则说教**：诚实数据提示保持短平快（如 `† 2 条未知价格`、`Codex CLI 数据停留在 12/07 18:20，统计不含此后增量。`），不在徽章或页面底部向用户解释“不抹零为 $0”“已移除冗余表”等内部重构决策。
- **信息靠结构说话**：当顶栏或表头已清晰表达上下文时，不叠加重复的副标题口号或说明长句。

---

## 8. 设计稿画板总览与高清预览

- **唯一 `.pen` 权威源文件**：[docs/desktop/token-meter-desktop.pen](token-meter-desktop.pen)
- **高清逐画板预览图目录**：`docs/desktop/previews/`

| 序号 | 画板名称 | 尺寸 | 覆盖核心场景 | 预览图 |
| --- | --- | --- | --- | --- |
| 1 | `01-Overview-Dark` | `1440×900` | 总览 · 深色 · 多设备合计 + 额度防缩水快览 + 3 态活跃实时会话 + 7 天脉搏 | [01-Overview-Dark.png](previews/01-Overview-Dark.png) |
| 2 | `02-Overview-Light` | `1440×900` | 总览 · 原生浅色 · 单设备零噪音 + 无活跃会话单行收起 + 未知价格警示 | [02-Overview-Light.png](previews/02-Overview-Light.png) |
| 3 | `03-Quotas-Monitor-Dark` | `1440×900` | 额度 · 额度与估值主视图 + 即将重置时间线 + 右侧 4 轮防缩水折线抽屉 | [03-Quotas-Monitor-Dark.png](previews/03-Quotas-Monitor-Dark.png) |
| 4 | `04-Quotas-Plans-Dark` | `1440×900` | 额度 · Token 方案独立工作区（Antigravity 双池配比 + 缓存折算综合单价） | [04-Quotas-Plans-Dark.png](previews/04-Quotas-Plans-Dark.png) |
| 5 | `05-Analytics-Overview-Dark` | `1440×900` | 用量分析 · 统一筛选栏 + 周期 KPI + Agent 堆叠趋势 + 满宽 52 周热力图与悬浮小窗 | [05-Analytics-Overview-Dark.png](previews/05-Analytics-Overview-Dark.png) |
| 6 | `06-Analytics-Detail-Views-Dark` | `1440×952` | 用量分析 · 项目主仓库 worktree 归并列表 + 可读会话表与子代理剖析抽屉 | [06-Analytics-Detail-Views-Dark.png](previews/06-Analytics-Detail-Views-Dark.png) |
| 7a | `07a-Devices-Dark` | `1440×900` | 设备拓扑 · E2EE 连接健康 + 部分来源陈旧警示 + 单机贡献条（无冗余表） | [07a-Devices-Dark.png](previews/07a-Devices-Dark.png) |
| 7b | `07b-Settings-Dark` | `1440×900` | 设置页 · 主窗口主题/多语言/币种 + FSEvents/Hooks 实时状态 + 菜单栏入口 | [07b-Settings-Dark.png](previews/07b-Settings-Dark.png) |
| 8 | `08-Design-System-Tokens` | `1440×1236` | 设计系统 · 深浅双主题色卡 + 跨端热力图色阶 + shadcn 控件集 + 英文防溢出对照 | [08-Design-System-Tokens.png](previews/08-Design-System-Tokens.png) |
