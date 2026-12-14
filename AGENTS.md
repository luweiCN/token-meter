# TokenMeter

TokenMeter 在本机采集用量与额度，支持设备间加密同步。按改动范围查阅[文档索引](docs/README.md)。

- 外部工具的日志和数据库只读。只记录用量元数据，不保存提示词、回复正文或凭据。缺少价格、未上报用量和过期快照分别标明，不能用零代替未知值。
- [数据来源与去重](docs/data-source-contracts.md)、[定价](docs/pricing.md)和[热力图色阶](docs/month-heatmap.md)跨端共用。改动统计口径、快照格式或 IPC 时，同步更新对应契约和读写两端。
- `CLI/`、`internal/` 和 `cmd/token-meter-relay/` 负责采集、配对与同步。设备私钥与服务商凭据只留本机，中继无法读取同步内容。协议见[设备配对](docs/device-pairing.md)、[设备同步](docs/device-sync.md)和[中继](docs/relay.md)。
- `Electron/` 桌面端复用 shadcn/ui 和[主题变量](docs/desktop/design-tokens.md)。`Sources/` 包含 macOS 菜单栏与索引器，`Apple/` 是 SwiftUI 应用和小组件，通过 `Apple/Bridge/` 复用 Go 协议。移动端参见[设计规范](docs/mobile/design-tokens.md)。
