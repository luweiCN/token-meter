# 派单 Spec 模板

> 使用方式：PM 复制本模板内容，落盘至 `.orca-dispatch/<YYYYMMDD>-<role>-<slug>.md`，通过 `--spec-file` 派发给下游 Worker。删去模板中不适用或注释性提示，保持 Spec 自包含、无歧义。

---

```markdown
# 任务：<简明任务标题>

## 1. 角色与边界
- **执行角色**：<UI/UX 设计师 | Electron 桌面端开发 | Swift/Apple 开发 | Go CLI/同步开发>
- **必读规范**：
  - `AGENTS.md`
  - `docs/workflow/roles/<role>.md`
  - <本任务涉及的权威契约/设计文档路径，精准列出，避免无关阅读>

## 2. 背景与目标
- **要解决的问题**：<1-3 句说清业务背景与当前痛点>
- **预期结果**：<可观察、可验收的最终效果>
- **明确不做（Out of Scope）**：<防止过度设计或越界改动>

## 3. 改动范围与约束
- **允许修改的路径**：
  - `<path/or/dir>`
- **禁止触碰的边界**：
  - 不修改无关端点的代码与依赖
  - 不破坏既有跨端契约（如涉及契约疑问，先通过 `ask` 向 PM 确认，禁止自行拍板）
  - <补充本任务特有约束，例如：复用 `Electron/src/renderer/components/ui/`，不手搓基础组件 / 保持深浅双主题 Token 映射等>

## 4. 具体要求
1. <清晰、可执行的条目，必要时附参考文件路径或行号>
2. <交互状态 / 边界态 / 空态 / 错误态要求>
3. <单测与回归保护要求>

## 5. 验收标准与必跑命令
完成前必须实际运行以下检查并保留真实输出：
- [ ] `<命令 1，例如 npm run typecheck --prefix Electron>`
- [ ] `<命令 2，例如 npm test --prefix Electron>`
- [ ] `<命令 3，例如 npm run build --prefix Electron>`
- [ ] <功能/视觉/交互验收点>

## 6. 交付要求
- 全部必跑验证通过后，**仅精确 `git add` 本次任务改动的文件**并执行本地 `git commit`（严禁 `git add -A` / `git add .`，默认不 `git push`）。
- **一需求点一 Commit**：若本任务是针对同一需求点的返工或追改，且原提交位于 `HEAD` 并未 `push`，使用 `git commit --amend --no-edit`（或更新提交说明）合入同一个 commit；若未 `push` 但不在 `HEAD`，使用 `git commit --fixup <原commit>`；若原提交已为触发流水线推送到个人功能分支，须先 `git fetch` 确认远端无额外提交不会被覆盖或丢失，再使用 `git push --force-with-lease`（严禁裸 `--force`，严禁强推共享/保护分支）。
- 完成后向 PM 汇报：
  1. 本次 commit hash、提交信息（注明新建还是 `amend`/`fixup`）、实际改动文件清单及核心变更摘要；
  2. 上述每条验证命令的真实执行结果（通过/失败与关键输出）；
  3. 遇到的取舍、遗留风险或需要 PM 同步更新的文档项。
```
