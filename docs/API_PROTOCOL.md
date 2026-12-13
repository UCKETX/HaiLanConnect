# HaiLanConnect API 与 WebSocket 通信协议文档 (v2.0.0)

## 1. 传输安全、鉴权与权限分级 (RBAC)

- **监听与内置 TLS**：插件内嵌单端口 Netty 服务（默认 `0.0.0.0:25580`），同时承载 HTTPS REST API 与 WSS WebSocket (`/ws`)。
  - 默认启用内置 TLS（`tls.enabled: true`, `tls.mode: auto`）：首次启动通过 JDK `keytool` 生成 10 年期 ECDSA P-256 自签名证书至 `plugins/HaiLanConnect/certs/hailan-tls.p12`，并在控制台日志与 `/hailan status` 输出公开的 **SHA-256 指纹** 供客户端 TOFU 核对与固定。
  - 也支持 `tls.mode: custom` 加载自有 PEM 证书链与私钥，或在 `127.0.0.1` 配合 Nginx/Caddy 反向代理关闭内置 TLS。
- **鉴权方式**（除 `/api/ping` 外全部强制校验，**严格拒绝 `?token=` 查询参数**，防止密钥进入日志与代理记录）：
  - HTTP 请求头：`Authorization: Bearer <token>` 或 `X-Api-Key: <token>`
  - WebSocket 握手：仅支持在升级请求头携带 `Authorization: Bearer <token>` 或 `X-Api-Key: <token>`
- **多设备密钥与三级权限角色 (RBAC)**：
  - `viewer`（只读监控）：允许读取 `/api/v1/auth/me`、`/api/v1/overview`、玩家/经济/权限组只读接口及 WS `metrics`/`players_changed`，禁止读写控制台及一切写操作（返回 `HTTP 403`）。
  - `moderator`（运维协管）：拥有 `viewer` 全部权限 + `POST /api/v1/players/action`（除 `op`/`deop` 外），禁止 OP、经济修改、LuckPerms 修改与控制台访问。
  - `admin`（管理员）：全部读写接口、实时控制台日志流与指令执行权限。
  - 在 `config.yml` 移除某设备密钥并执行 `/hailan reload` 后，服务端会立即关闭对应 WebSocket 连接完成吊销。
- **防爆破限流**：同一 IP 60 秒内认证失败达 10 次触发 60 秒冷却（返回 `HTTP 429`）。
- **统一响应封装**：
  ```json
  {
    "ok": true,
    "code": 200,
    "message": "OK",
    "data": {}
  }
  ```

---

## 2. HTTP REST 接口清单

### 2.1 状态、鉴权身份、VPS 监控与热力图
| 方法 | 路径 | 最低角色 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/ping` | 公开 | 无需鉴权的存活探测，返回插件名称（`HaiLanConnect`）、版本、服务器名称与 `tlsEnabled` |
| `GET` | `/api/v1/auth/me` | `viewer` | 返回当前已认证密钥的 `tokenId`、`role` 与 `permissions`（绝不返回密钥原文） |
| `GET` | `/api/v1/overview` | `viewer` | 完整概览：Paper 指标（TPS/MSPT/在线人数/世界区块实体/开服时长）、VPS 指标（CPU/Load/RAM/Swap/宿主机时长）、JVM 堆内存、Vault / LuckPerms / `banProvider` 联动状态、`heatmap`（近 60 次实时负载矩阵 + 7×12 周活跃热力图）及 `auth` 角色信息 |

### 2.2 玩家管理、白名单与封禁联动
| 方法 | 路径 | 最低角色 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/v1/players` | `viewer` | 获取全部在线玩家详细信息、当前封禁后端名称（`banProvider`）以及合并去重后的活跃封禁列表（支持 LiteBans / LibertyBans / AdvancedBan / 原版 Paper） |
| `GET` | `/api/v1/players/lookup?query=<nameOrUuid>` | `viewer` | 查询指定在线或离线玩家详情（封禁态同步校验外置封禁插件与原版） |
| `POST` | `/api/v1/players/action` | `moderator`（`op`/`deop` 需 `admin`） | 执行玩家管理动作（`ban` / `unban` / `kick` 自动路由至 LiteBans 等外置封禁插件或自定义命令模板；`unban` 支持传入 `reason` 并提供默认理由以兼容 LiteBans `require_unban_unmute_reason`） |
| `GET` | `/api/v1/whitelist` | `viewer` | 获取服务器白名单开关（`enabled`）、严格强制模式（`enforced`）及白名单玩家列表 |
| `POST` | `/api/v1/whitelist/toggle` | `moderator` | 更新白名单开关与强制模式：`{"enabled": true, "enforced": false}` |
| `POST` | `/api/v1/whitelist/add` | `moderator` | 添加玩家到白名单（支持玩家名或 UUID）：`{"player": "Steve"}` |
| `POST` | `/api/v1/whitelist/remove` | `moderator` | 将玩家移出白名单（支持玩家名或 UUID）：`{"player": "Steve"}` |

`POST /api/v1/players/action` 请求体：
```json
{
  "target": "Steve",
  "action": "kick | ban | unban | gamemode | heal | feed | op | deop | msg | tp | broadcast",
  "reason": "可选原因（kick/ban/unban）",
  "value": "模式名 / 私信内容 / 公告内容 / 传送目标玩家或 world,x,y,z",
  "durationMinutes": 0
}
```

### 2.3 经济管理（纯 Vault 对接）
> 插件本身不注册也不内置任何经济实现，直接通过 Vault API 对接 EssentialsX、XConomy、CMI 等第三方经济插件。未检测到 Vault 经济插件时返回 `HTTP 503`。

| 方法 | 路径 | 最低角色 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/v1/economy/status` | `viewer` | 查询 Vault 经济接入状态与当前经济插件名称 |
| `GET` | `/api/v1/economy/top?limit=30` | `viewer` | 获取玩家财富排行榜（内置 10 秒缓存，余额变更后自动失效） |
| `GET` | `/api/v1/economy/balance?player=<nameOrUuid>` | `viewer` | 查询指定玩家余额 |
| `POST` | `/api/v1/economy/modify` | `admin` | 修改余额：`{"player": "Steve", "operation": "add|remove|set", "amount": 1000}` |

### 2.4 LuckPerms 权限组管理
| 方法 | 路径 | 最低角色 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/v1/luckperms/groups` | `viewer` | 列出所有权限组（按权重降序，含前后缀、父级继承与权限节点列表） |
| `POST` | `/api/v1/luckperms/groups/create` | `admin` | 创建权限组：`{"name": "vip", "weight": 10}` |
| `POST` | `/api/v1/luckperms/groups/delete` | `admin` | 删除权限组：`{"name": "vip"}`（禁止删除 `default`） |
| `POST` | `/api/v1/luckperms/groups/modify` | `admin` | 编辑权限组（`add_perm`, `set_perm`, `remove_perm`, `set_prefix`, `set_suffix`, `set_weight`, `add_parent`, `remove_parent`） |
| `GET` | `/api/v1/luckperms/user?player=<nameOrUuid>` | `viewer` | 查询玩家主权限组、所有继承组、独立权限节点与前后缀 |
| `POST` | `/api/v1/luckperms/user/modify` | `admin` | 编辑玩家权限（支持 `durationSeconds` 临时期限） |

### 2.5 控制台
| 方法 | 路径 | 最低角色 | 说明 |
| --- | --- | --- | --- |
| `GET` | `/api/v1/console/history?limit=200` | `admin` | 拉取最近环形缓冲日志（已脱敏全部配置密钥） |
| `POST` | `/api/v1/console/command` | `admin` | 在主线程安全执行控制台指令：`{"command": "say hello"}` |

---

## 3. WebSocket 实时事件 (`/ws`)

服务端推送信封：`{"type": "<event>", "data": ...}`

- `hello`：握手成功后立即下发 `{ pluginVersion, auth, overview, history }`（非 `admin` 角色的 `history` 为空列表）
- `metrics`：按 `push-interval-seconds`（默认 2 秒）周期推送最新 `overview`（含 `heatmap`）
- `console_log`：Log4j2 实时捕获的单条日志 `{ id, timestampMs, level, logger, thread, message }`（仅下发给 `admin` 会话，且已脱敏全部密钥）
- `players_changed`：玩家加入/退出时实时通知 `{ event: "join"|"quit", player, onlineCount, timestampMs }`
- `pong`：心跳响应

客户端上行消息：
- `{"type": "ping"}`
- `{"type": "command", "command": "tps"}`（仅 `admin` 角色允许执行，其余角色返回 `executed: false` 与权限错误）
