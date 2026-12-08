# 角色约定：Swift / Apple 端开发

## 职责范围
- **macOS 端**（`Sources/` & `Tests/`）：
  - `Sources/TokenMeterCore/` — 本地 Coding Agent 日志解析、去重、定价计算、SQLite 账本与设置存储
  - `Sources/TokenMeterIndex/` — 本地索引器可执行文件
  - `Sources/TokenMeterApp/` — macOS SwiftUI 菜单栏常驻应用、弹窗、额度提醒与 IPC 服务
- **Apple 移动端**（`Apple/`）：
  - `Apple/App/`、`Apple/Shared/`、`Apple/Widgets/`、`Apple/project.yml` — iPhone / iPad 通用 SwiftUI 应用与 WidgetKit 小组件

## 必须遵守的约束
1. **外部数据源绝对只读**：绝不写入、修改或清理任何外部 Coding Agent 的原始日志、SQLite 或凭证文件；派生数据库保持「删除即重建」。
2. **隐私与诚实口径红线**：
   - 只入库元数据（Token 数、缓存数、模型名、时间戳、费用等），提示词与回复正文绝不入库；
   - 严格按 [docs/data-source-contracts.md](../../data-source-contracts.md) 与 [docs/pricing.md](../../pricing.md) 解析字段，字段缺失或价格未知时显式保留未知态，禁止臆测或伪造换算。
3. **跨端单一来源**：
   - 活跃度热力图色阶统一读取 `Sources/TokenMeterApp/Resources/token-heatmap-bands.json`（见 [docs/month-heatmap.md](../../month-heatmap.md)）；
   - 移动端通过 `Apple/Bridge/` 复用 Go 配对与查询协议，不在 Swift 中复制一份配对/加密实现；
   - 私钥存系统安全存储，不写入 App Group 共享快照。
4. **原生平台体验**：优先采用 SwiftUI 原生组件与现代 API，遵循深浅主题、Dynamic Type、VoiceOver 与 WidgetKit 刷新预算规范（陈旧快照不得冒充实时数据）。

## 必跑验证命令
按改动范围运行并汇报真实输出：

```bash
# macOS Core / Index / App 变更
swift test

# 如涉及移动端（按 docs/mobile/implementation.md 实际构建命令验证）
```

## 交付要求
- 验证通过后，仅精确 `git add` 本次任务改动的文件并执行本地 `git commit`（严禁 `git add -A` / `git add .`，默认不 `git push`）；同一需求点返工时按 `docs/workflow/collaboration.md` 3.2 节合并进原提交（`--amend` / `--fixup`；若已推功能分支触发流水线，须先核查无覆盖风险再用 `--force-with-lease`）。
- 汇报 commit hash、改动文件清单与验证输出；如变动影响 SQLite Schema、IPC 接口或数据源契约，在回报中明确提示 PM 同步更新对应 `docs/` 文档。
