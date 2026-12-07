# Mac 分发

`scripts/build-app.sh` 生成应用，`bash scripts/package-release.sh` 消费同一份应用，在 `build/release/` 生成 DMG、自动更新 ZIP 和各自的 SHA-256。也可传入应用路径和输出目录。输出目录中已有同名产物时拒绝覆盖。

版本来自应用的 Info.plist，架构来自主可执行文件，Intel 后缀沿用更新器要求的 `x64`。DMG 包含应用与 Applications 快捷入口；ZIP 保留 TokenMeter.app 顶层目录。发布 workflow 复用此脚本。可生成哪些架构取决于构建环境，不能把单架构包当作通用包。

## 本机签名

在 Mac 上安装时，`scripts/install-app.sh` 会使用钥匙串里唯一有效的 `Apple Development` 签名身份。机器有多个签名身份时，可用 `TOKEN_METER_MAC_SIGNING_IDENTITY` 指定证书指纹。需要单独构建应用或 macOS CLI 时，把同一个变量传给构建脚本。后台 CLI 的签名标识固定为 `com.luwei.tokenmeter.node`。本机已使用证书签名的版本只接受符合原签名要求的替换。普通公开构建默认采用临时签名，适用于本机开发和受控测试。

## 公开分发门槛

面向普通用户的正式包需要 Apple Developer Program 下的 Developer ID Application 证书，对嵌套 Electron、原生模块和主应用按由内到外顺序签名，配置 Hardened Runtime，再通过 notarytool 提交并装订公证票据。凭证只进入钥匙串或 CI secrets。正式验收还包括在没有开发环境的 Mac 上测试下载、Gatekeeper、首次启动和应用内更新。不得通过关闭系统安全检查作为安装流程。

签名、公证需要独立接入验证，当前发布流程尚未实现。发行说明必须明确未公证状态，不能把临时签名产物宣传为已通过 Apple 验证。

## 产品优先级

客户端交付顺序、成本约束和商业化任务统一维护在[产品任务列表](roadmap.md)。Mac 签名、公证和分发完善可以延后，不阻塞 iPhone / iPad 应用与小组件的本地开发。
