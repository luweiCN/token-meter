# TokenMeter 文档总索引

> 本目录维护 TokenMeter 的协作流程、业务与协议契约、设计规范及路线图。开始任务前请先按需查阅对应权威文档，避免重复提问或破坏跨端口径。

## 1. 协作流程（Orca 多角色）

| 文档 | 说明 |
|---|---|
| [workflow/collaboration.md](workflow/collaboration.md) | Orca 多角色协作流程、编排命令、标签命名、模型选择与收口策略 |
| [workflow/spec-template.md](workflow/spec-template.md) | PM 向 `.orca-dispatch/` 落盘派单 Spec 的标准模板 |
| [workflow/roles/designer.md](workflow/roles/designer.md) | UI/UX 设计师角色职责、交付标准与边界 |
| [workflow/roles/electron-dev.md](workflow/roles/electron-dev.md) | Electron 桌面端开发职责、组件/样式铁律与验证命令 |
| [workflow/roles/swift-dev.md](workflow/roles/swift-dev.md) | Swift / Apple 端开发职责（macOS 菜单栏、索引器、iOS/iPad/Widget） |
| [workflow/roles/go-cli-dev.md](workflow/roles/go-cli-dev.md) | Go CLI、多机同步、配对与中继开发职责 |

## 2. 权威数据与协议契约

改动对应模块前必读，变更口径或协议时必须同步更新：

| 文档 | 说明 |
|---|---|
| [data-source-contracts.md](data-source-contracts.md) | 本地 Coding Agent 数据源字段、优先级、去重规则与验证边界 |
| [pricing.md](pricing.md) | 模型定价来源、多档价格匹配与成本计算口径 |
| [month-heatmap.md](month-heatmap.md) | 跨端 Token 活跃度色阶（唯一来源 `Sources/TokenMeterApp/Resources/token-heatmap-bands.json`） |
| [device-sync.md](device-sync.md) | 跨平台 CLI、多设备同步与汇总统计口径 |
| [device-pairing.md](device-pairing.md) | 设备邀请、Ed25519 身份与配对加密协议 |
| [relay.md](relay.md) | 公网 HTTPS 中继协议、流量与安全边界 |
| [antigravity-quota.md](antigravity-quota.md) | Antigravity 订阅额度采集与展示规则 |
| [codex-reset-credit-automation.md](codex-reset-credit-automation.md) | Codex 重置卡手动使用、到期前自动使用与结果核对 |
| [realtime-session-scanning.md](realtime-session-scanning.md) | 实时会话四态状态机、PID 存活巡检、`FSEvents` 增量扫描与 `appLanguage` 跨端契约 |
| [cross-device-session-monitoring.md](cross-device-session-monitoring.md) | 跨设备零侵入会话状态监控行业调研（JSON-RPC/ACP、`OSC 7501`、OTLP、进程关联）与演进方案 |

## 3. 设计文档、规划与分发

| 文档 | 说明 |
|---|---|
| [product-ia-architecture.md](product-ia-architecture.md) | 全端统一 5 支柱产品信息架构、未来扩展槽位与移动端精修路线 |
| [desktop/redesign-prd.md](desktop/redesign-prd.md) | Electron 桌面端 2.5 全面重构产品与信息架构方案 |
| [desktop/design-tokens.md](desktop/design-tokens.md) | [桌面端完整设计](https://pendeck.luwei.host/d/token-meter/desktop)、深浅主题与 Tailwind v4 和 Swift `MBTheme` 色板映射 |
| [roadmap.md](roadmap.md) | 产品任务列表、多端优先级与验收边界 |
| [distribution.md](distribution.md) | macOS 签名、公证、DMG 与自动更新 ZIP 分发打包规范 |
| [form-controls-design-brief.md](form-controls-design-brief.md) | Electron 基础表单/筛选控件交互规范（历史初版参考） |
| [settings-page-design-brief.md](settings-page-design-brief.md) | Electron 设置页 6 分组布局与信息架构说明 |
| [menubar-styles-design-brief.md](menubar-styles-design-brief.md) | macOS 菜单栏额度组件样式族设计需求 |
| [menubar-appearance-settings-design-brief.md](menubar-appearance-settings-design-brief.md) | 设置页「菜单栏外观」卡片设计需求 |
| [mobile/design.md](mobile/design.md) | [移动端完整设计](https://pendeck.luwei.host/d/token-meter/mobile)、iPhone 和 iPad 交互及小组件画板索引 |
| [mobile/design-tokens.md](mobile/design-tokens.md) | 移动端 2.5 深浅双主题 SwiftUI 色板映射、5 入口架构、统一额度阈值与中英双语术语规范 |
| [mobile/implementation.md](mobile/implementation.md) | Apple 移动端工程、本地运行与验收方案 |

## 4. 历史方案归档

- `docs/superpowers/specs/` 与 `docs/superpowers/plans/` 存放历史迭代的设计稿与实施计划，**仅供背景追溯**；现行权威规则一律以上方顶层文档与当前代码实现为准，不再回头维护归档文件。
