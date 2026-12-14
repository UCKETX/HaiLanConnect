<div align="center">

# HaiLanConnect

**Paper 1.21.x 远程运维桥接插件 & 液态玻璃 Android 客户端**

[![Build & Test](https://github.com/sknv120/HaiLanConnect/actions/workflows/build.yml/badge.svg)](https://github.com/sknv120/HaiLanConnect/actions/workflows/build.yml)
[![Release](https://img.shields.io/github/v/release/sknv120/HaiLanConnect?color=007AFF&label=Release)](https://github.com/sknv120/HaiLanConnect/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-10B981.svg)](LICENSE)
[![Paper 1.21.x](https://img.shields.io/badge/Paper-1.21.x%20%7C%20Java%2021-F59E0B.svg)](plugin/)
[![Flutter 3.50.3](https://img.shields.io/badge/Flutter-3.50.3%20%7C%20Material%203-02569B.svg)](android-app/)

</div>

---

一套面向 Minecraft Java **Paper 1.21.x**（兼容 Purpur / Leaves）的现代远程管理方案，由内置 TLS + RBAC 权限分级的 **Paper 桥接插件 (`plugin/`)** 与采用 **Material Design 3 液态玻璃视觉与物理弹簧动效** 的 **Android 客户端 (`android-app/`)** 组成。

## 界面预览

> 以下截图均由 CI 在真机比例下通过内置交互式 **演示模式 (Demo Mode)** 自动渲染生成。

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/dashboard-light.png" alt="仪表盘与 7 日活跃热力图（浅色）" width="240" /><br />
      <sub><b>仪表盘 · 7 日活跃热力图（浅色）</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/dashboard-dark.png" alt="实时监控与 VPS 指标（深色）" width="240" /><br />
      <sub><b>VPS / JVM 实时监控（深色）</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/heatmap-dark.png" alt="60 采样实时负载热力矩阵（深色）" width="240" /><br />
      <sub><b>实时负载矩阵 & 内存占比（深色）</b></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/players-light.png" alt="在线玩家与 LuckPerms 权限组" width="240" /><br />
      <sub><b>玩家状态 & LuckPerms 权限</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/economy-light.png" alt="Vault 经济排行榜" width="240" /><br />
      <sub><b>纯 Vault 经济排行 & 余额管理</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/console-dark.png" alt="实时流式控制台" width="240" /><br />
      <sub><b>Log4j2 流式控制台 & 快捷指令</b></sub>
    </td>
  </tr>
</table>

---

## 核心特性

### 1. 零信任传输安全与多角色分级 (`v2.0.0`)
- **开箱即用的内置 TLS (`HTTPS + WSS`)**：单端口默认启用 Netty TLS（纯 JDK JSSE，支持 TLS 1.3 / 1.2）。首次启动自动生成 10 年期 ECDSA P-256 自签名证书，并在日志与 `/hailan status` 展示公开 **SHA-256 指纹**；同时支持 `custom` 模式加载 Let's Encrypt / ZeroSSL PEM 证书。
- **App 端 TOFU 证书指纹固定**：Android 客户端首次连接自签名服务器时自动弹出 **SHA-256 指纹核对浮层**，确认后永久固定指纹；若远端证书发生非预期变更会立即拦截并展示红色 MITM 警告。
- **硬件加密密钥存储 + 请求头鉴权**：彻底移除 `?token=` URL 查询参数鉴权；Android 端使用 `flutter_secure_storage` 将认证密钥存入 **Android Keystore (RSA OAEP + AES-GCM)**，绝不落盘到明文 `SharedPreferences`（老版本升级时自动迁移并清除旧明文）。
- **多设备可吊销密钥与三级 RBAC**：在 `config.yml` 的 `security.tokens` 中可按设备发放 `viewer`（只读监控）、`moderator`（运维协管：禁 OP / 经济 / 权限 / 控制台）、`admin`（完整管理）密钥；删除密钥并 `/hailan reload` 即可瞬间踢下线对应 WebSocket 会话。
- **严防密钥泄露**：认证密钥**绝对不会**输出到控制台、日志或聊天栏；`ConsoleService` 自动脱敏所有已配置密钥；内置 IP 白名单与 60 秒 10 次失败 429 防爆破限流。

### 2. Paper 1.21 桥接插件 (`plugin/`)
- **VPS 与服务端深度监控**：跨平台实时采集宿主机 **CPU 负载 / 核心数 / Load Average**、**物理内存 & Swap** 与 **VPS 运行时间**（支持 Linux `/proc`、Windows CIM/WMIC 与 macOS `sysctl`），同步监控 **MC 开服运行时长**、**JVM 堆内存**、**TPS (1m/5m/15m)**、**MSPT**、在线人数、世界 / 区块 / 实体数。
- **7 日活跃与实时负载热力图持久化**：即使没有手机连接也轻量采集 `7日 × 12时段` 周活跃矩阵，原子落盘至 `plugins/HaiLanConnect/heatmap-cache.json`，重启不丢数据。
- **纯 Vault 经济管理**：直接通过 **Vault API** 对接 EssentialsX、XConomy、CMI 等经济插件，支持财富排行（10 秒缓存）、余额查询与增/扣/设余额。
- **LuckPerms v5 权限组管理**：查看 / 创建 / 删除权限组（保护 `default` 组与防循环继承）、权重与前后缀编辑、已有权限节点一键切换 `true` / `false` 开关与搜索过滤、玩家主组与永久 / 限时继承组管理，自动推送多服同步更新。
- **多封禁插件与白名单无缝管理**：自动检测并原生联动 **LiteBans**（异步读取数据库活跃封禁、支持解封理由与命名空间指令）、**LibertyBans**、**AdvancedBan**、**CMI**、**EssentialsX** 与原版 Paper 封禁列表，支持 `bans.provider: custom` 自定义模板；内置服务器**白名单开关、`enforce-whitelist` 强制模式及增删玩家**管理。
- **玩家控制与流式控制台**：在线 / 离线玩家查询、踢出、永久 / 限时封禁、解封、游戏模式切换、回血饱食、传送、OP 管理、私信、全服公告，以及 Log4j2 实时控制台日志流与主线程安全指令执行。

### 3. LeviLamina 基岩版原生插件 (`levilamina-plugin/`)
- 面向 **BDS 1.26.60 / LeviLamina 26.60.9** 的原生 C++20 插件，内置 Boost.Beast + OpenSSL 3 单端口 HTTPS/WSS 服务端与 10 年期 ECDSA 自签证书生成，与 Android 客户端 100% 协议兼容。
- 支持 Windows 宿主机与 BDS 进程监控、`Level::$tick` 精确 TPS/MSPT、热力图持久化、实时控制台流与密钥脱敏、在线/离线玩家管理与持久化封禁，以及自动对接 **LegacyMoney (LLMoney)** 或可配置 **计分板** 经济后端。详见 [levilamina-plugin/README.md](levilamina-plugin/README.md)。

### 4. 液态玻璃 Android 客户端 (`android-app/`)
- **高刷满帧液态玻璃引擎**：自研单次离屏降采样图集引擎（`HaiLanGlassHost`）与严格槽位钳位 GLSL 折射着色器（`shaders/hailan_glass.frag`），零 `BackdropFilter` 打断渲染通道，配合 60Hz 背景捕获节流与 `RepaintBoundary` 隔离，120Hz 旗舰稳跑无卡顿。
- **物理弹簧动效与顶部胶囊通知**：真实 `SpringSimulation` 物理弹簧驱动的页面切换、交错入场、滚动数字与顶部胶囊提示（`FlToast`），支持上滑关闭且绝不遮挡底部导航栏。
- **内置可交互演示模式（Demo Mode）**：无需先装服务端，打开 App 即可一键体验完整热力图、实时曲线、经济 / 权限编辑与控制台指令。

---

## 快速开始

### 下载发布版
前往 [**GitHub Releases**](https://github.com/sknv120/HaiLanConnect/releases) 下载对应版本的：
- `HaiLanConnect-<version>.jar`（Paper 1.21.x 插件）
- `HaiLanConnect-Android-release.apk`（正式签名 Android 客户端）

### 服务端部署
1. 将 `HaiLanConnect-<version>.jar` 放入 Paper 1.21.x 服务端的 `plugins/` 目录（按需安装 **Vault + 经济插件** 及 **LuckPerms**）。
2. 启动服务端，自动生成 `plugins/HaiLanConnect/config.yml`（默认开启内置 TLS 并生成 32 位随机主密钥）与自签名证书 `plugins/HaiLanConnect/certs/hailan-tls.p12`。
3. 防火墙放行桥接端口（默认 TCP `25580`）。
4. 直接打开 `plugins/HaiLanConnect/config.yml` 查看 `security.token`（也可在 `security.tokens` 添加 `viewer` / `moderator` 设备密钥，保存后执行 `/hailan reload` 生效）。
5. 打开 Android App，点击 **添加服务器**，填入 **服务器地址 + 端口号 + 认证密钥 (Token)**；首次连接时核对弹窗中的 **SHA-256 指纹**（与服务端 `/hailan status` 输出一致）并点击信任固定即可！

### 常用服务端指令（权限 `hailanconnect.admin`，默认 OP；别名 `/hlc`、`/hailanconnect`、`/lianjie`）
- `/hailan status` — 查看监听地址、TLS 模式、证书 SHA-256 指纹、密钥数、在线客户端数与 Vault / LuckPerms / 封禁后端联动状态
- `/hailan reload` — 重载配置与密钥列表并平滑重启服务（立即踢下线已吊销密钥的会话）

---

## 本地测试与构建

```bash
# 插件端：运行 JUnit 5 + Mockito 全套测试并打 Shadow JAR（需 Java 21 + Gradle 8.12）
cd plugin
gradle test shadowJar

# Android 端：静态分析 + 单元/组件测试 + 打包 APK（锁定 Flutter 3.50.3）
cd android-app
flutter pub get
flutter analyze --no-fatal-infos
flutter test
flutter build apk --release
```

### 发布签名环境变量（Android Release）
仓库 CI 在推送 `v*` 标签时会强制校验以下 GitHub Actions Secrets，杜绝误发 debug 签名包：
- `ANDROID_KEYSTORE_BASE64`（正式签名 `.p12` / `.jks` 文件的 Base64 编码）
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

---

## 目录结构

```text
HaiLanConnect/
├── LICENSE                       # MIT 开源许可证
├── VERSION                       # 双端统一版本号单一来源
├── .github/workflows/build.yml   # 锁定工具链的自动化测试、预览渲染、签名打包与 Release 流水线
├── docs/
│   ├── API_PROTOCOL.md           # HTTP REST + WebSocket + RBAC 协议文档
│   └── screenshots/              # README 展示截图
├── plugin/                       # Paper 1.21.x (Java 21) 插件与 JUnit 5 测试套件
├── levilamina-plugin/            # Bedrock LeviLamina 26.60.9 (C++20 / xmake) 原生插件
└── android-app/                  # Flutter (Material 3 · Liquid Glass) Android 客户端与测试套件
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
