# 角色约定：Electron 桌面端开发

## 职责范围
- 负责 `Electron/` 下的全部实现与测试：
  - 渲染层：`Electron/src/renderer/`（React + TypeScript + Vite + Tailwind v4 + shadcn/ui + uPlot）
  - 主进程与 IPC：`Electron/src/main/`、`Electron/src/preload.ts`、`Electron/src/shared/`
  - 单元测试：`Electron/src/**/*.test.{ts,tsx}`（Vitest + Testing Library）

## 必须遵守的约束
1. **复用组件库，严禁造轮子**：
   - 通用交互控件（Button、Input、Select、Popover、Calendar、Switch、Dialog 等）优先复用或按规范扩展 `Electron/src/renderer/components/ui/`（基于 `shadcn/ui` + `radix-ui`）。
   - 严禁在业务页面里手搓重复的基础表单/浮层组件；新增通用基础组件前如涉及新增 npm 依赖，先确认 Spec 授权或向 PM 询问。
2. **遵守 Tailwind v4 与手写 CSS 共存铁律**（见 `Electron/src/renderer/tailwind.css`）：
   - 在尚未整体迁移完毕前，严禁随意引入 Tailwind 全局 `preflight` 破坏既有页面排版；
   - 所有颜色与语义色通过 CSS Token 变量驱动，跟随 `<html data-theme="dark|light">` 自动切换，严禁在组件中硬编码脱离主题的色值。
3. **只读数据与统计口径红线**：
   - 主进程读取本机 SQLite 与 CLI 输出遵循只读与既有口径（[docs/data-source-contracts.md](../../data-source-contracts.md)、[docs/device-sync.md](../../device-sync.md)、[docs/pricing.md](../../pricing.md)）；
   - 不在渲染层私自重算与来源不一致的账目，不把未知成本或空值静默显示为 `0`。
4. **跨端契约边界**：
   - 如发现需要修改 Swift 索引器数据库 Schema、IPC Socket 协议或 Go CLI 输出字段，禁止跨目录擅自修改，通过 `ask` 上报 PM 统一协调。

## 必跑验证命令
每次交付前按改动范围运行并汇报真实输出：

```bash
npm run typecheck --prefix Electron
npm test --prefix Electron
npm run build --prefix Electron
```

## 交付要求
- 验证通过后，仅精确 `git add` 本次任务改动的文件并执行本地 `git commit`（严禁 `git add -A` / `git add .`，默认不 `git push`）；同一需求点返工时按 `docs/workflow/collaboration.md` 3.2 节合并进原提交（`--amend` / `--fixup`；若已推功能分支触发流水线，须先核查无覆盖风险再用 `--force-with-lease`）。
- 汇报 commit hash、改动文件清单、关键实现说明、上述命令真实输出，以及视觉/交互自测情况（若改 UI，说明深浅主题与窄屏检查结果）。
