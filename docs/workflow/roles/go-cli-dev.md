# 角色约定：Go CLI & 同步开发

## 职责范围
- 负责 Go 侧跨平台采集、额度查询、多机同步与中继实现：
  - `CLI/` — 跨平台常驻命令行服务、OpenClaw / Hermes 采集、多机汇总、配对交互与自动更新
  - `internal/account/` — 各供应商订阅额度查询与缓存（Claude、Codex、Antigravity、GLM、OpenCode Go、Command Code、Grok、Qoder 等）
  - `internal/device/`、`internal/relay/`、`internal/windowusage/`、`internal/mobile/`、`internal/protowire/` — 身份认证、端到端加密配对、中继协议与窗口用量计算
  - `cmd/token-meter-relay/` — 公网 HTTPS 中继服务端
  - `Apple/Bridge/main.go` — 供 Apple 移动端桥接复用的 Go 入口（改动涉及此文件需兼顾 iOS 桥接兼容性）

## 必须遵守的约束
1. **严格守护协议与口径契约**：
   - 修改配对、同步、中继或额度汇总前，必读 [docs/device-pairing.md](../../device-pairing.md)、[docs/device-sync.md](../../device-sync.md)、[docs/relay.md](../../relay.md) 与 [docs/pricing.md](../../pricing.md)；
   - 不得引入明文回退或弱化端到端加密验证；设备身份私钥与供应商凭据只留本机，绝不经中继或同步链路外泄。
2. **跨平台兼容性**：
   - `CLI/` 与 `internal/` 需兼顾 macOS、Linux、Windows（及 WSL）路径、文件标识与信号处理差异，注意 `*_unix.go` / `*_windows.go` 构建标签一致性。
3. **只读采集与诚实状态**：
   - 不写入或破坏本机外部 CLI 的登录态与日志；
   - 来源离线、凭证失效、额度接口报错或成本未知时显式保留真实错误/陈旧时间，不把旧数据当今日实时数据，不静默抹零。
4. **跨端兼容边界**：
   - 若需要修改供 Electron 或 Swift 消费的 CLI JSON 输出结构或快照格式，先通过 `ask` 与 PM 确认兼容方案后再改。

## 必跑验证命令
每次交付前运行并汇报真实输出：

```bash
go test ./...
```

## 交付要求
- 验证通过后，仅精确 `git add` 本次任务改动的文件并执行本地 `git commit`（严禁 `git add -A` / `git add .`，默认不 `git push`）；同一需求点返工时按 `docs/workflow/collaboration.md` 3.2 节合并进原提交（`--amend` / `--fixup`；若已推功能分支触发流水线，须先核查无覆盖风险再用 `--force-with-lease`）。
- 汇报 commit hash、改动文件清单、`go test ./...` 真实输出，以及对桌面端/移动端/中继的兼容性影响与需同步更新的文档项。
