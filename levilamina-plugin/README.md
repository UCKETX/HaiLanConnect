# HaiLanConnect - LeviLamina 原生插件

面向 **Minecraft Bedrock Dedicated Server (BDS 1.26.60) + LeviLamina 26.60.9** 的原生 C++20 远程运维桥接插件，与 `HaiLanConnect` Android 客户端保持 100% 通信协议与安全模型兼容。

## 功能概览

- **零信任传输安全与多角色分级 (RBAC)**：
  - 内置基于 Boost.Beast + OpenSSL 3 的单端口 **HTTPS REST + WSS WebSocket (`/ws`)** 服务。
  - 默认启用内置 TLS 1.3/1.2：首次启动自动生成 10 年期 **ECDSA P-256** 自签名证书并计算 **SHA-256 指纹**，支持 Android 端 TOFU 指纹核对与固定；也支持 `custom` 模式加载自定义 PEM 证书链与私钥。
  - 仅支持 `Authorization: Bearer <token>` 与 `X-Api-Key` 请求头鉴权，拒绝 URL `?token=` 传参；支持 `viewer` / `moderator` / `admin` 多设备可吊销密钥、IP 白名单与 60 秒 10 次失败 429 防爆破限流。
- **宿主机与 BDS 深度监控 + 热力图持久化**：
  - 通过 Windows API 实时采集宿主机 CPU、进程 CPU、物理内存与 Swap、进程内存占用与线程数、宿主机运行时间。
  - 挂钩 `Level::$tick` 采集精确 **TPS (1m/5m/15m)** 与 **MSPT**，同步统计在线人数、维度数、已加载区块数与实体总数。
  - 自动维护近 60 次实时负载矩阵与 `7日 × 12时段` 周活跃热力图，原子落盘至数据目录 `heatmap-cache.json`。
- **玩家管理、白名单与封禁系统**：
  - 在线/离线玩家查询（联动 LeviLamina `PlayerInfo`）、踢出、永久/限时封禁（持久化 `bans.json` 并在进服前自动拦截）、解封、切换游戏模式、回血饱食、OP/DeOP、私信、跨维度/玩家传送与全服公告。
  - 完整适配服务器白名单编辑（开关/严格强制模式/增删成员，实时同步 `allowlist.json` 与进服拦截）。
- **经济后端适配**：
  - 支持 `auto`（优先动态探测 `LegacyMoney / LLMoney`，未安装时自动回退至计分板）、`llmoney`、`scoreboard`（默认 `money` 计分板，可自定义名称与货币单位）及 `none`。
  - 权限组接口（`/api/v1/luckperms/*`）按协议返回未连接状态，OP 管理使用 BDS 原生权限。
- **实时控制台日志流与主线程指令执行**：
  - 订阅 `ConsoleOutputtedEvent` 实时捕获 BDS 与全部插件日志，自动剥离颜色码并脱敏全部配置密钥后推送给 `admin` 会话。

## 编译构建（Windows x64 + LLVM clang-cl + xmake）

```powershell
cd levilamina-plugin
xmake f -p windows -a x64 -m release --toolchain=clang-cl -y
xmake
```

构建产物位于 `levilamina-plugin/bin/HaiLanConnect/`（包含 `HaiLanConnect.dll` 与 `manifest.json`）。

## 部署与使用

1. 将 `HaiLanConnect/` 文件夹整体放入 BDS 根目录下的 `plugins/`（或 LeviLamina 指定的 `mods/`）目录。
2. 启动服务器，自动在插件配置目录生成带中文注释的 `config.jsonc`（含自动生成的 32 位高强度随机主密钥）并在数据目录 `certs/` 下生成自签证书。
3. 放行桥接监听端口（默认 TCP `25580`），打开配置文件获取 `security.token`，在 Android App 中添加服务器并核对服务端日志或 `/hailan status` 输出的 **SHA-256 指纹**。
4. 常用命令（OP / 控制台可用，别名 `/hlc`、`/hailanconnect`、`/lianjie`）：
   - `/hailan status` — 查看监听地址、TLS 模式、证书指纹、密钥数、在线客户端数与经济后端状态
   - `/hailan reload` — 重载配置并平滑重启服务（立即踢下线已吊销密钥的会话）
