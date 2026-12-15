# V2RayX 重构与维护需求说明

本文档记录本次重构中提出的核心目标、技术约束与使用偏好，便于后续迭代或新开会话时直接作为上下文参考。

## 1. 平台与架构要求
- **目标系统**：确保可在 **macOS 27+**（彻底移除 x86 / Rosetta 2 支持）上原生运行。
- **最低部署版本**：`macOS 26.0+`。
- **CPU 架构**：纯 `arm64`（主程序 `V2RayX`、系统代理助手 `v2rayx_sysconf`、内嵌内核 `v2ray` 均必须为纯 `arm64`，禁止引入 x86_64 二进制）。

## 2. 技术栈与工程结构
- **现代化重写（方案 B）**：采用 **Swift 6（严格并发模式）+ SwiftUI**（`MenuBarExtra`、`@Observable`、现代 macOS API）。
- **就地重构 Xcode 工程**：在现有 `V2RayX.xcodeproj` 中维护 `V2RayX`、`v2rayx_sysconf` 与 `V2RayXTests` 三个 Target；移除旧 Objective-C/XIB 文件及已归档的 `GCDWebServer` 子模块，保留原有图标与 PAC 资源。
- **本地 HTTP 服务**：使用系统 `Network.framework`（`NWListener`）提供 `/proxy.pac` 与 `/config.json`，且严格仅绑定 `127.0.0.1`。

## 3. 内核与去政治化要求
- **首选内核**：`v2fly/v2ray-core` v5（原生 `darwin/arm64`），不再依赖已废弃的 `v2ctl`。
- **CLI 与日志**：
  - 使用 v5 兼容参数启动与校验（`run -c /dev/stdin -format json`、`version`、`test -c <path>`）。
  - 捕获内核 stdout/stderr 写入 `error.log`，避免启动报错无日志可查；重启内核时需等待旧进程退出并按进程实例追踪状态，避免端口冲突和误报异常退出。
- **无政治相关内容**：
  - 不允许包含任何政治相关标语或敏感条目（如 `v2ray-core` 中的 `anti-censorship` 标语、默认 PAC 中的敏感域名）。
  - `V2RayX/dlcore.sh` 默认使用本机 Go 工具链从 `v2fly/v2ray-core` 官方源码编译，并在编译前自动清除相关标语并校验产物；同时在日志和版本输出层做兜底过滤。

## 4. 系统代理提权方案
- **SMAppService + 本地回退**：
  - 使用 Swift 重写原生 ARM64 `v2rayx_sysconf`，同时支持 `SMAppService` LaunchDaemon + XPC（启用后无弹窗修改系统代理）以及本地 ad-hoc 编译时的自动回退（通过 `system.services.systemconfiguration.network` 授权修改系统代理）。
  - 不再使用旧版 `install_helper.sh` / SUID root。
  - PAC 刷新使用带时间戳参数的 URL 单次提交，备份读取免授权，减少授权弹窗次数。

## 5. 协议、配置与使用习惯
- 支持 `VMess`、`VLESS`、`Shadowsocks`、`Trojan` 及自定义 JSON Outbound；导入与生成需完整保留 `mKCP`（含 `header.type`、`seed` 等）与 `QUIC` 等传输层参数。
- 常用本地端口示例：SOCKS5 `1080`（可通过配置界面修改本地 SOCKS5 / HTTP 端口，使用 PAC 模式时需保持 `pac.js` 端口一致）。

## 6. 构建产物路径
- 运行 `./compilefromsource.sh` 时，编译产物输出到项目当前目录下的 **`./build/Release/V2RayX.app`**（使用 `CONFIGURATION_BUILD_DIR="$(pwd)/build/Release"`），而不是仅输出到 Xcode 默认 `DerivedData` 目录。
- 后续修改完成后，应通过 `xcodebuild test`（`V2RayXTests`）及 Release 编译验证。
