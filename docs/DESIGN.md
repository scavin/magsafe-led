# MagSafe LED API 开发方案与技术规格

> 版本：v0.2-draft（细化评审版）  
> 状态：设计定稿待 Phase 1 真机验证  
> 开源协议：MIT（独立实现 IOKit / AppleSMC 访问层，不复用第三方 GPL 代码）

---

## 一、项目定位与非目标

将 Apple Silicon MacBook 的 MagSafe 3 充电线指示灯封装为安全、轻量、可编程的物理通知灯，为 CLI 脚本、自动化工具及 AI Agent 提供统一控制接口。

### 核心目标

- **独立运行**：无需安装 MagHue 或其他第三方常驻工具。
- **核心无图形界面**：核心服务与主程序以 CLI、本地 IPC、可选 HTTP API 与后续 MCP Server 为主；另附一个极简独立的原生 Demo 控制开关（`magsafe-led-demo`），仅供演示与手工测试，不常驻后台。
- **零第三方运行时依赖**：纯 Swift + macOS 系统框架（IOKit、Foundation、Network.framework）。
- **最小权限与安全优先**：仅操作 `ACLC` 单个 SMC 键，严控 root 边界与本地提权风险。
- **低资源占用**：事件驱动，无空闲轮询，无后台常驻网络监听。

### 明确非目标

- 不提供常驻菜单栏图标或完整桌面管理 GUI 应用（仅提供极简可选的独立 Demo 开关窗口，用于快速测试与演示）。
- 不管理电池健康或电池充电上限（不触碰充电电流、电压或电池控制键）。
- 不监听其他应用的通知正文、邮件或消息内容。
- 不支持自定义 RGB 颜色（硬件仅支持绿、橙、灭及少数原生模式）。
- 不开放任意 SMC 键值读写接口。
- 不提供云服务、远程控制、遥测或联网功能。

### 命名规范

- 项目名：MagSafe LED API
- SwiftPM Package 名：`magsafe-led`
- 主 CLI：`magsafe-led`
- root Helper：`magsafe-led-helper`
- 可选 HTTP 服务：`magsafe-led-api`
- 可选原生 Demo 控制开关：`magsafe-led-demo`
- LaunchDaemon Label：`com.appinn.magsafe-led`

---

## 二、系统架构

```text
第三方应用 / AI Agent / 自动化工具 / Shell 脚本 / 演示测试
                    │
    ┌───────────────┼───────────────┬──────────────────┐
    ▼               ▼               ▼                  ▼
magsafe-led   magsafe-led-demo  magsafe-led-api   MCP Server (v0.3)
(普通用户)    (普通用户, 可选)   (普通用户, 可选)   (普通用户)
    └───────────────┼───────────────┴──────────────────┘
                    ▼
    Unix Domain Socket (NDJSON + Peer UID 校验)
                    │
                    ▼
        magsafe-led-helper (root:wheel)
    ┌───────────────────────────────────┐
    │  IPCServer ──► Authorization      │
    │       │                           │
    │       ▼                           │
    │  TaskScheduler (串行 Actor)       │
    │       │         ▲                 │
    │       │         │ 电源/睡眠事件    │
    │       ▼         │                 │
    │  LEDController  PowerMonitor      │
    │       │                           │
    │       ▼                           │
    │  AppleSMCClient (仅限 ACLC 枚举)  │
    └───────────────────────────────────┘
                    │
                    ▼
          IOKit / AppleSMC / ACLC
                    │
                    ▼
           MagSafe 3 指示灯
```

### 组件权限边界

| 组件 | 运行权限 | 安装路径（发布态） | 职责 |
| :--- | :--- | :--- | :--- |
| `magsafe-led` | 普通用户 | `/usr/local/bin/magsafe-led` | CLI 参数解析、IPC 客户端、`--direct` 调试模式、服务安装/卸载 |
| `magsafe-led-helper` | `root:wheel` | `/Library/PrivilegedHelperTools/magsafe-led-helper` | Unix Socket 服务端、对端身份校验、串行调度、电源/睡眠监控、SMC `ACLC` 读写 |
| `magsafe-led-api` | 普通用户 | `/usr/local/bin/magsafe-led-api` | 本地 HTTP/1.1 API 网关（v0.2），通过 IPC 调用 Helper，绝不以 root 运行 |
| `magsafe-led-demo` | 普通用户 | 可选本地运行（不随核心默认安装） | 极简原生 macOS 按钮面板（v0.1），直接走本地 IPC 演示绿/橙/灭/闪烁/恢复 |

> **关键安全边界**：LaunchDaemon 指向的 `magsafe-led-helper` 二进制必须安装到仅 `root:wheel` 可写的 `/Library/PrivilegedHelperTools/`，禁止指向普通用户可写的目录（如 Homebrew 的 `/opt/homebrew/bin`），避免本地提权风险。

---

## 三、技术选型与开源协议

| 项目 | 选型 | 说明 |
| :--- | :--- | :--- |
| 开发语言 | Swift 6（启用严格并发检查） | 利用 `actor` 和值类型从编译期隔离并发风险 |
| 构建管理 | Swift Package Manager | 无外部依赖，原生编译 `arm64` |
| 硬件访问 | IOKit（`AppleSMC`、`IOPowerSources`、`IORegisterForSystemPower`） | 独立净室编写，不复制第三方源码 |
| 后台服务 | `launchd` LaunchDaemon | 使用现代 `launchctl bootstrap` / `bootout` 管理 |
| 本地 IPC | Unix Domain Socket（`AF_UNIX`, `SOCK_STREAM`） | NDJSON 帧格式 + `LOCAL_PEERCRED` 校验 |
| HTTP 服务（v0.2） | Apple `Network.framework`（`NWListener`） | 零第三方依赖，仅监听 `127.0.0.1` |
| 目标平台 | ARM64，最低 macOS 14（实机验证环境 macOS 27.2.1） | 配备 MagSafe 3 的 Apple Silicon MacBook |
| 开源协议 | **MIT** | 独立实现全部代码，便于商业与开源项目集成 |

### 参考资料与净室实现边界

以下社区公开信息仅用于了解 `ACLC` 键值行为和电源事件边界，**不直接复制任何源码**：

- Apple IOKit 公开接口：`IOServiceMatching("AppleSMC")`、`IOServiceOpen`、`IOConnectCallStructMethod`
- 社区公开 `ACLC` 键及 `ui8` 参数研究（Stack Overflow #75738532、MagHue、batt、battery 等公开讨论）

---

## 四、硬件控制层设计（LEDCore）

### 1. 编译期最小权限约束

`LEDCore` 不暴露通用的 `readSMC(key:)` / `writeSMC(key:bytes:)` 公开 API。对外（以及面向 Helper）仅暴露受类型约束的协议与枚举：

```swift
public enum ACLCMode: UInt8, Sendable, Codable, CaseIterable {
    case systemControl      = 0x00 // 恢复 macOS 控制
    case off                = 0x01 // 熄灭
    case green              = 0x03 // 绿色常亮
    case amber              = 0x04 // 橙色常亮
    case amberBlinkSlow     = 0x06 // 硬件橙色慢闪（受限/高级模式）
    case amberBlinkFast     = 0x07 // 硬件橙色快闪（受限/高级模式）
    case amberBlinkOnceOff  = 0x25 // 硬件橙色闪烁后熄灭（受限/高级模式）
}

public protocol SMCLEDTransport: Sendable {
    func probe() throws -> HardwareProbeResult
    func readACLC() throws -> UInt8
    func writeACLC(_ mode: ACLCMode) throws
}
```

- **白名单在类型层强校验**：即使上层协议解析出现逻辑漏洞，底层也无法向 SMC 写入 `ACLC` 以外的任何键或非法字节值。
- **硬件橙色闪烁告警防护**：由于 macOS 可能使用橙色闪烁指示 MagSafe 充电故障，普通 `blink amber` 命令默认采用**软件定时切换 `0x04` / `0x01`**，不直接触发 `0x06`/`0x07`；硬件原生模式仅在探测或显式标志下可用，并受严格时长上限约束。

### 2. 电源与睡眠监控

Helper 通过系统框架监听两类硬件事件：

1. **睡眠 / 唤醒**：通过 `IORegisterForSystemPower` 注册系统电源通知：
   - `kIOMessageSystemWillSleep`：立即取消当前任务，尝试同步写入 `ACLC = 0x00` 恢复系统控制，随后调用 `IOAllowPowerChange`。
   - `kIOMessageSystemHasPoweredOn`：保持系统控制（不恢复睡眠前中断的任务）。
2. **外部电源状态变更**：通过 `IOPSNotificationCreateRunLoopSource` 监听电源变化：
   - 检测到外部电源断开时，立即取消当前自定义灯光任务并清理队列中标记为“需通电”的任务。
   - 重新连接电源时默认维持系统控制，不主动抢占。
   - **MagSafe vs USB-C 区分**：结合 `IOPSCopyPowerSourcesInfo` 与 `IOPSCopyExternalPowerAdapterDetails()`（以及必要的 IORegistry 只读属性）探测当前供电来源；若仅接入 USB-C 而未接入 MagSafe 3，状态接口需如实反映（具体字段在 Phase 1 真机确认）。

### 3. Phase 1 真机验证清单（macOS 27.2.1）

以下行为依赖非公开 SMC 规范，必须在进入 v0.1 开发前逐项真机验证并记录结论：

| 编号 | 验证项 | 关注点 |
| :--- | :--- | :--- |
| H1 | `ACLC` 键类型与长度 | 确认 `kSMCGetKeyInfo` 返回类型为 `ui8`、长度 `1` 字节 |
| H2 | 读 `ACLC` 权限要求 | 普通用户是否可读 `ACLC`（决定 `probe`/`status` 在无 Helper 时的降级能力） |
| H3 | 读回值语义 | 正常充电时读 `ACLC` 返回 `0x00` 还是实际颜色？写入 `0x03`/`0x04`/`0x01` 后是否能原样读回？（直接决定“外部修改检测”方案） |
| H4 | 全量状态值验证 | `0x00`、`0x01`、`0x03`、`0x04`、`0x06`、`0x07`、`0x25` 的物理表现与响应延迟 |
| H5 | 绿橙交替闪烁稳定性 | 250ms / 300ms / 500ms 间隔下连续切换 30 秒是否掉帧、卡死或触发 SMC 异常 |
| H6 | 恢复系统控制有效性 | 写入 `0x00` 后，指示灯是否立即正确恢复当前电量对应的绿/橙状态 |
| H7 | 拔插 MagSafe 与睡眠唤醒 | 覆盖状态中拔线再插、合盖睡眠再唤醒，系统是否自动接管或需显式写 `0x00` |
| H8 | MagSafe + USB-C 共存 | 同时接 USB-C 电源或仅接 USB-C 时，`ACLC` 读写行为及电源适配器信息字段表现 |

---

## 五、本地 IPC 协议与权限模型（LEDProtocol）

### 1. Socket 目录与文件权限

| 路径 | 属主 | 权限 | 用途 |
| :--- | :--- | :--- | :--- |
| `/var/run/magsafe-led` | `root:wheel` | `0755` | 运行时目录（重启自动清理，启动时使用 `lstat` 校验非符号链接） |
| `/var/run/magsafe-led/magsafe-led.sock` | `root:wheel` | `0666` | Unix Domain Socket（访问控制由 Helper 强制校验内核对端 UID） |
| `/var/run/magsafe-led/smc.lock` | `root:wheel` | `0600` | `flock` 互斥锁，防止 `--direct` 与 Helper 并发操作 SMC |
| `/Library/Application Support/magsafe-led/config.json` | `root:wheel` | `0644` | Helper 最小配置（仅存放授权 UID 白名单） |

### 2. 对端身份校验（Authorization）

Helper 接受每个 Unix Socket 连接后，**在读取任何业务数据前**执行内核级身份校验：

1. 调用 `getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, &xucred, &len)`（或 `LOCAL_PEERPID` 辅助日志审计）获取内核验证的客户端有效 UID（`cr_uid`）。
2. 校验规则：
   - 始终允许 `uid == 0`（root，便于卸载时发送 `reset`）。
   - 检查 `cr_uid` 是否位于 `config.json` 的 `allowed_uids` 白名单中。
   - `sudo magsafe-led install` 默认将 `$SUDO_UID`（执行安装的桌面用户 UID）写入 `allowed_uids`；拒绝其他低权限系统账号（如 `_www`、`_spotlight`、其他本地用户）访问。
3. 未通过校验时立即返回 `UNAUTHORIZED` 错误并关闭连接。

### 3. 传输帧格式与连接限制

- **帧格式**：NDJSON（单条 UTF-8 JSON + `\n`），单请求一响应，简单、可调试、零粘包歧义。
- **硬性限额**（由 `LEDProtocol` 与 `IPCServer` 双重强制）：
  - 单条消息最大字节数：`16 KB`（超限立即断开并返回 `PAYLOAD_TOO_LARGE`）
  - 单连接读取超时：`2 秒`
  - 最大并发连接数：`32`
  - 单 UID 速率限制：令牌桶（突发容量 `10`，稳态补充 `2 次/秒`；高频请求返回 `RATE_LIMITED`）

### 4. 请求与响应 Schema

#### 请求格式

```json
{
  "protocol_version": 1,
  "request_id": "req-01",
  "command": "blink",
  "payload": {
    "colors": ["green", "amber"],
    "interval_ms": 500,
    "duration_ms": 5000,
    "priority": "normal",
    "policy": "enqueue",
    "dedupe_key": "ai-agent-confirm"
  }
}
```

支持的 `command` 列表：

- `probe`：硬件与电源状态探测
- `status`：当前指示灯逻辑状态、运行中任务与队列摘要
- `led`：单色常亮 / 熄灭（`mode`: `green` | `amber` | `off`，带 `duration_ms` 或显式 `persist`）
- `blink`：单色或交替闪烁（`colors`、`interval_ms`、`count` / `duration_ms` / 显式 `persist` 三选一）
- `pattern`：自定义序列（`steps: [{color, duration_ms}]`、`repeat`）
- `queue`：查询等待队列详情
- `stop`：停止当前任务并恢复系统控制（可选 `clear_queue: true`）
- `reset`：立即清空队列并写入 `ACLC = 0x00` 恢复系统控制

#### 响应格式

成功：

```json
{
  "protocol_version": 1,
  "request_id": "req-01",
  "ok": true,
  "data": {
    "task_id": "t-1042",
    "state": "running",
    "queue_position": 0
  }
}
```

失败：

```json
{
  "protocol_version": 1,
  "request_id": "req-01",
  "ok": false,
  "error": {
    "code": "INVALID_ARGUMENT",
    "message": "interval_ms must be >= 250"
  }
}
```

#### 标准错误码与 CLI 退出码映射

| 错误码 | 含义 | CLI 退出码 |
| :--- | :--- | :--- |
| （成功） | 请求执行或入队成功 | `0` |
| `INTERNAL_ERROR` / `SMC_ERROR` | 内部异常或 SMC 读写失败 | `1` |
| `INVALID_ARGUMENT` / `PAYLOAD_TOO_LARGE` | 参数非法、超限时限或消息过大 | `2` |
| `UNAUTHORIZED` / `HELPER_UNAVAILABLE` | UID 未授权或 Helper 未运行 | `3` |
| `HARDWARE_UNSUPPORTED` / `NO_POWER` | 设备不支持 ACLC 或未接外部电源 | `4` |
| `QUEUE_FULL` / `RATE_LIMITED` / `CONFLICT` | 队列满、触发限流或并发锁冲突 | `5` |

---

## 六、任务调度与状态机设计（TaskScheduler）

所有 SMC 写入操作集中在一个 Swift `actor` 串行调度器中执行，保证同一时间至多有一个任务控制指示灯。

### 1. 默认参数与硬性上限

| 参数 | 默认值 | 允许范围 / 上限 | 说明 |
| :--- | :--- | :--- | :--- |
| 默认通知时长（`led` / `blink`） | `5000 ms`（5 秒） | `250 ms` ~ `60000 ms` | 基础控制命令默认有限时长，到期自动 `reset` |
| 显式持续模式（`--persist`） | 关闭 | 最长 `3600 s`（1 小时）安全熔断 | 适用于 `led` 与 `blink`，需显式声明；睡眠、拔电、服务退出仍强制恢复系统控制 |
| 闪烁间隔（`interval_ms`） | `500 ms` | `250 ms` ~ `10000 ms` | 保护 SMC 总线，防止过高频率写入 |
| `blink` 默认次数 | `3` 次（未传 duration / persist 时） | `1` ~ `60` 次，总时长 `<= 60 s` | `--count`、`--duration`、`--persist` 互斥 |
| `pattern` 步数与重复 | `repeat = 1` | 步数 `<= 64`，`repeat <= 20`，总时长 `<= 60 s` | 防止 `steps × repeat` 绕过总时长限制 |
| 最大队列长度 | `32` | 固定上限 `32` | 队满返回 `QUEUE_FULL` |
| 任务完成后默认动作 | 恢复系统控制 | 写入 `ACLC = 0x00` | 当队列为空时自动归还控制权 |

### 2. 优先级、抢占与事件合并

- **优先级**：`low` (0) < `normal` (1，默认) < `high` (2) < `urgent` (3)。
- **调度策略（`policy`）**：
  - `enqueue`（默认）：按优先级插入队列；若新任务优先级**严格高于**当前运行任务，则立即终止当前任务并执行新任务（被中断的瞬时通知任务直接丢弃，不事后重放）。
  - `replace`：终止当前同级或低级任务并立即执行（不清空更高优先级任务）。
  - `coalesce`：若队列中已存在相同 `dedupe_key` 的等待任务，更新该任务参数并保持队列位置，避免高频重复通知堆积。

### 3. 定时精度与外部修改检测

- **单调时钟**：所有步进延时使用 `ContinuousClock` / `DispatchSourceTimer`，不受系统墙钟（NTP）校时影响。
- **外部修改检测**（已由 Phase 1 验证项 H3 证实可行）：
  - 实测 `0x01`/`0x03`/`0x04` 写入后读回值与写入值 100% 一致。在多步任务（`blink` / `pattern`）每次写入下一帧前先 `readACLC()`，若返回值与调度器记录的“上一次写入值”不一致，则判定系统或其他程序接管了指示灯，立即停止当前自定义任务，不再争抢控制权。
- **生产写入集合收敛**（基于 Phase 1 H4 实测）：
  - 实测 `0x25` 会读回 `0x05` 并可能延迟 `0x00` 恢复，因此生产环境（Helper / CLI / Demo / API）仅使用 `0x00`、`0x01`、`0x03`、`0x04` 四个确定性状态值，所有闪烁与序列均由软件单调时钟驱动。

### 4. 异常与生命周期恢复

- **Helper 启动时**：先获取 `smc.lock` 文件锁，立即尝试写入 `ACLC = 0x00` 清除可能由上次崩溃遗留的覆盖状态，随后打开 Unix Socket 监听。
- **Helper 正常退出（`SIGTERM` / `SIGINT`）**：取消调度任务，同步写入 `ACLC = 0x00`，关闭并清理 socket 文件，释放 `smc.lock`。
- **Helper 异常崩溃**：由 `launchd` 配置 `KeepAlive: { Crashed: true }` 自动重启，并在启动钩子中执行 `ACLC = 0x00` 恢复。
- **卸载时**：先请求 Helper 执行 `reset`（若 Helper 已停止则以 root 直接写 `0x00`），再执行 `launchctl bootout` 并清理文件。

---

## 七、CLI 接口规范（LEDCLI）

### 1. 命令总览

```bash
# 硬件探测与状态
magsafe-led probe [--json]
magsafe-led status [--json]
magsafe-led version

# 基础控制（默认持续 5s 后自动 reset；需长期覆盖必须显式指定 --persist）
magsafe-led green  [--duration 5s | --persist] [--priority normal] [--json]
magsafe-led amber  [--duration 5s | --persist] [--priority normal] [--json]
magsafe-led off    [--duration 5s | --persist] [--priority normal] [--json]
magsafe-led reset  [--json]

# 闪烁控制（--count、--duration、--persist 互斥）
magsafe-led blink green     [--count 3 | --duration 5s | --persist] [--interval 500ms]
magsafe-led blink amber     [--count 3 | --duration 5s | --persist] [--interval 500ms]
magsafe-led blink alternate [--count 5 | --duration 5s | --persist] [--interval 500ms]

# 自定义灯光序列
magsafe-led pattern "green:500ms,amber:500ms,off:200ms" [--repeat 3]

# 调度选项（可用于 green/amber/off/blink/pattern）
#   --priority low|normal|high|urgent
#   --policy enqueue|replace|coalesce
#   --dedupe-key <string>

# 任务管理
magsafe-led queue [--json]
magsafe-led stop [--clear-queue] [--json]

# 服务管理
sudo magsafe-led install [--allow-uid <uid>]
sudo magsafe-led uninstall [--purge-config]
magsafe-led service status [--json]

# 直接硬件测试模式（无需安装常驻服务）
sudo magsafe-led --direct probe
sudo magsafe-led --direct green --duration 5s
sudo magsafe-led --direct blink alternate --duration 5s
```

### 2. `--direct` 模式互斥约束

- `--direct` 模式以非阻塞方式尝试获取 `/var/run/magsafe-led/smc.lock`（`flock(LOCK_EX | LOCK_NB)`），并检查 Helper socket 是否存活。
- 若 Helper 正在运行或锁已被占用，`--direct` 模式**立即报错退出（退出码 `5`）**，提示用户改用常规 IPC 模式或先停止服务，严禁与 Helper 并发操作 SMC。
- `--direct` 模式退出前（包括捕获 `SIGINT`/`SIGTERM`）确保执行 `ACLC = 0x00` 恢复系统控制。

### 3. 时长字符串语法

CLI 支持清晰的人类可读时长格式：`250ms`、`500ms`、`5s`、`1m`（解析为毫秒整数后按协议限额校验，拒绝负数、零值、小数溢出及未知单位）。

---

## 八、极简原生 Demo 控制开关（v0.1 / LEDDemo）

为方便真机演示、手工回归测试以及作为 IPC 客户端参考实现，项目在 v0.1 阶段附带一个极简、独立的原生 macOS 小窗口工具 `magsafe-led-demo`（基于 SwiftUI / AppKit，零第三方依赖，不常驻菜单栏，不默认安装到系统路径）。

### 1. 界面与按钮定义

窗口保持绝对克制，仅提供 5 个主控制按钮和 1 行底部状态提示：

| 按钮 | 发送的 IPC 指令 | 行为说明 |
| :--- | :--- | :--- |
| **绿色（Green）** | `led`（`mode: green`, `persist: true`, `policy: replace`） | 立即切换为绿灯常亮并保持 |
| **橙色（Amber）** | `led`（`mode: amber`, `persist: true`, `policy: replace`） | 立即切换为橙灯常亮并保持 |
| **关闭（Off）** | `led`（`mode: off`, `persist: true`, `policy: replace`） | 立即熄灭指示灯并保持 |
| **闪烁（Blink）** | `blink`（`colors: ["green", "amber"]`, `interval_ms: 500`, `persist: true`, `policy: replace`） | 立即进入持续绿橙交替闪烁（可选极简下拉/分段切换绿闪、橙闪、交替） |
| **恢复系统（Reset）** | `reset` | 停止所有任务并将指示灯交还 macOS |

底部状态行仅展示当前选中状态及 Helper 连接状态（未安装或未启动 Helper 时给出明确提示，不请求提权）。

### 2. 交互与安全生命周期

- **普通用户权限运行**：复用 `LEDProtocol` 的 `IPCClient` 直接通过 Unix Domain Socket 与 Helper 通信，无需弹窗输密码，不直接访问 SMC。
- **即时抢占切换**：每个控制按钮均携带 `policy: "replace"`，点按任意按钮立即覆盖上一个状态，无队列堆积延迟。
- **退出自动恢复**：关闭 Demo 窗口（即退出应用）或触发 `applicationWillTerminate` 时，自动向 Helper 发送一次 `reset`，确保演示结束不遗留指示灯覆盖状态；若进程异常崩溃，仍由 Helper 的 `persist` 1 小时安全熔断上限以及睡眠/拔电监听兜底。

---

## 九、HTTP API 设计（v0.2 / LEDAPI）

HTTP 服务为独立可选组件 `magsafe-led-api`，以**普通用户权限**运行，仅作为本地 IPC 的 HTTP 网关，默认关闭。

### 1. 网络与安全约束

- **监听地址**：默认且强制绑定 `127.0.0.1:8765`（不提供一键监听 `0.0.0.0` 的默认选项）。
- **Token 身份验证**：
  - 使用 `magsafe-led api init` 生成 256-bit 随机 Bearer Token，保存至 `~/.config/magsafe-led/api-token`（权限 `0600`）。
  - 服务从文件或环境变量 `MAGSAFE_API_TOKEN` 读取 Token，拒绝通过命令行参数传入（防止 `ps` 泄露）；校验使用常量时间比较。
- **浏览器侧防护**：
  - 校验 `Host` Header，仅允许 `127.0.0.1:<port>` 与 `localhost:<port>`（防御 DNS Rebinding）。
  - 默认不启用宽泛 CORS（不返回 `Access-Control-Allow-Origin: *`）。
- **请求限制**：Body 上限 `16 KB`，Header 超时 `2 秒`，仅允许 `application/json`（POST 接口）。

### 2. 接口清单

| 方法 | 路径 | 说明 |
| :--- | :--- | :--- |
| `GET` | `/v1/status` | 查询指示灯逻辑状态、硬件连接与当前任务 |
| `GET` | `/v1/capabilities` | 查询设备支持的能力、模式列表与参数限额 |
| `GET` | `/v1/queue` | 查询当前任务队列 |
| `POST` | `/v1/led` | 单色控制（`mode`, `duration_ms`, `priority`, `policy`, `dedupe_key`） |
| `POST` | `/v1/blink` | 闪烁控制（`colors`, `interval_ms`, `count` / `duration_ms`, 调度选项） |
| `POST` | `/v1/pattern` | 序列控制（`steps`, `repeat`, 调度选项） |
| `POST` | `/v1/stop` | 停止当前任务（可选 `clear_queue`） |
| `POST` | `/v1/reset` | 清空队列并恢复系统控制 |

> HTTP 状态码映射：`200` / `202` 成功、`400` 参数错误、`401` Token 无效、`409` 状态冲突、`413` 请求体过大、`429` 触发限流或队满、`503` Helper 不可用或硬件不支持。

---

## 十、安全威胁模型与防护矩阵

| 威胁面 | 潜在风险 | 落地防护措施 |
| :--- | :--- | :--- |
| 任意 SMC 写入 | 损坏电源管理或修改电池参数 | `LEDCore` 类型层仅暴露 `ACLCMode` 白名单，无通用 SMC 写入函数 |
| 本地提权（二进制替换） | 普通用户篡改 root daemon 执行文件 | Helper 安装于 `/Library/PrivilegedHelperTools/`，属主 `root:wheel`，权限 `0755` |
| 本地提权（符号链接/路径劫持） | root 进程写入用户可控路径 | 仅操作 `/var/run/magsafe-led` 与 `/Library/Application Support/magsafe-led`，全路径校验 `root:wheel` 与 `O_NOFOLLOW` / `lstat` |
| 命令注入 | 客户端传入参数被当作 Shell 执行 | Helper 不调用任何子进程或 Shell，所有参数结构化 JSON 强类型解析 |
| 未授权本地用户访问 | 同机其他账号或后台服务操控指示灯 | 内核级 `LOCAL_PEERCRED` 校验 `cr_uid`，仅放行 `root` 与安装时授权 UID 白名单 |
| DoS / SMC 总线过载 | 死循环脚本高频写入或发送超大 JSON | 单帧 `16 KB` 上限、连接数 `32` 上限、单 UID 令牌桶限流、队列上限 `32`、最小间隔 `250 ms` |
| 充电故障告警被遮蔽 | 长期覆盖指示灯掩盖系统故障红/橙闪 | 基础命令默认 `5 s` 自动恢复、`--persist` 需显式声明且带熔断上限，睡眠/拔电/退出必 `reset` |
| 网页跨站触发本地 API | 恶意网页通过 `localhost` 发起请求 | HTTP 默认关闭、强制 Bearer Token、校验 `Host` Header、禁用宽泛 CORS |
| 隐私与合规 | 监听敏感通知或规避系统安全机制 | 不监听应用通知、不联网、无遥测、不要求关闭 SIP、发布包附 SHA-256 校验 |

---

## 十一、项目目录结构

```text
magsafe-led/
├── Package.swift                  # SwiftPM 定义（Swift 6，arm64，macOS 14+）
├── LICENSE                        # MIT
├── README.md
├── README.zh-CN.md
├── SECURITY.md
├── docs/
│   ├── DESIGN.md                  # 本开发方案与技术规格
│   └── HARDWARE_REPORT.md         # Phase 1 真机验证记录（待实测后生成）
├── Sources/
│   ├── LEDCore/
│   │   ├── ACLCMode.swift         # ACLC 合法状态白名单枚举
│   │   ├── SMCTransport.swift     # 硬件访问协议（便于 Mock 测试）
│   │   ├── AppleSMCClient.swift   # 独立实现的 IOKit/AppleSMC 访问层
│   │   ├── PowerMonitor.swift     # 电源状态、MagSafe 探测与睡眠事件监听
│   │   └── LEDController.swift    # 高层灯光操作与互斥锁管理
│   ├── LEDProtocol/
│   │   ├── Limits.swift           # 全局安全限额常量
│   │   ├── Request.swift          # IPC 请求模型与校验
│   │   ├── Response.swift         # IPC 响应模型与错误码
│   │   ├── PatternParser.swift    # CLI 序列与时长解析器
│   │   └── IPCClient.swift        # 共享 Unix Domain Socket 客户端（CLI / Demo / API 共用）
│   ├── LEDHelper/
│   │   ├── Authorization.swift    # LOCAL_PEERCRED UID 校验与白名单配置读取
│   │   ├── RateLimiter.swift      # 按 UID 令牌桶限流
│   │   ├── TaskScheduler.swift    # 串行 Actor 调度器（优先级/合并/恢复）
│   │   ├── IPCServer.swift        # Unix Domain Socket NDJSON 服务端
│   │   └── main.swift             # 信号处理、启动恢复与事件循环
│   ├── LEDCLI/
│   │   ├── ServiceManager.swift   # install / uninstall / service status
│   │   ├── DirectRunner.swift     # --direct 独立调试模式
│   │   └── main.swift             # CLI 命令分发与 JSON/文本格式化输出
│   ├── LEDDemo/                   # 可选极简原生控制开关（v0.1，不随核心默认安装）
│   │   ├── DemoView.swift         # 绿/橙/关/闪烁/恢复 极简按钮窗口
│   │   └── main.swift             # App 生命周期与退出自动 reset
│   └── LEDAPI/                    # 第三阶段（v0.2）
│       ├── HTTPServer.swift       # 基于 Network.framework 的本地 HTTP/1.1 服务
│       ├── AuthMiddleware.swift   # Bearer Token 与 Host Header 校验
│       └── main.swift
├── Tests/
│   ├── LEDCoreTests/              # MockSMC 行为、枚举边界、锁互斥测试
│   ├── LEDProtocolTests/          # JSON 编解码、参数限额、序列解析测试
│   ├── SchedulerTests/            # 优先级抢占、事件合并、超时、外部篡改检测、恢复测试
│   └── SecurityTests/             # 未授权 UID、超长帧、高频限流、符号链接防护测试
├── scripts/
│   ├── build.sh                   # Release 编译与 SHA-256 生成
│   ├── install.sh                 # 打包安装辅助脚本
│   └── uninstall.sh               # 安全卸载与恢复脚本
├── packaging/
│   └── com.appinn.magsafe-led.plist
└── examples/                      # v0.2/v0.3 集成示例（n8n、快捷指令、AI Agent 等）
```

---

## 十二、测试方案

### 1. 自动化单元测试（全程使用 `MockSMCTransport`，不触碰真实硬件）

- **协议与解析层（`LEDProtocolTests`）**：时长解析、`pattern` 语法、超长/畸形 JSON、边界值（`interval < 250ms`、`steps > 64`、总时长 `> 60s`）。
- **调度器（`SchedulerTests`）**：串行互斥、高优先级打断低优先级、`coalesce` 去重合并、队满拒绝、睡眠/拔电事件取消并写入 `0x00`、外部修改读回检测自动中止。
- **安全与权限（`SecurityTests`）**：非白名单 UID 拒绝、超 `16 KB` 消息截断关闭、高频突发触发 `RATE_LIMITED`、符号链接路径拒绝、HTTP Token 与 `Host` 校验（v0.2）。

### 2. 真机硬件兼容性测试（`--direct` 与完整安装态）

- 覆盖第四章 Phase 1 验证清单 H1–H8。
- 验证完整生命周期：`install` -> 普通用户无 `sudo` 调用 -> 并发多终端请求 -> `kill -9` Helper 验证 launchd 自动重启并恢复系统控制 -> `uninstall` 验证完全清理与指示灯恢复。

---

## 十三、分阶段开发路线

### 第一阶段：硬件验证（PoC）

- 初始化 `Package.swift`、`LEDCore`（独立实现 `AppleSMCClient`）及最小 `magsafe-led --direct` 命令行入口。
- 在本机 **macOS 27.2.1 (arm64)** 完成 H1–H8 全部真机验证，并沉淀为 `docs/HARDWARE_REPORT.md`。
- 不安装常驻 LaunchDaemon。

### 第二阶段：v0.1（独立 CLI + 安全 Helper + 原生 Demo 开关）

- 实现 `LEDProtocol`（含共享 `IPCClient`）、`LEDHelper`（IPCServer、Authorization、RateLimiter、TaskScheduler、PowerMonitor）、完整 `LEDCLI`（含 `install`/`uninstall`/`service status`）。
- 实现可选极简原生控制开关 `LEDDemo`（`magsafe-led-demo`：绿灯 / 橙灯 / 关闭 / 闪烁 / 恢复系统，关闭窗口自动 `reset`）。
- 补齐 `LEDCoreTests`、`LEDProtocolTests`、`SchedulerTests`、`SecurityTests` 全部自动化测试。
- 完成安全自审与打包脚本（含 SHA-256 校验）。

### 第三阶段：v0.2（本地 HTTP API 与自动化集成）

- 实现基于 `Network.framework` 的 `magsafe-led-api`（Token 认证、Host/CORS 防护）。
- 提供 n8n、Home Assistant、Apple 快捷指令与 Shell Hook 示例。

### 第四阶段：v0.3（AI Agent 与桌面生态）

- 封装 MCP Server（供 Codex / Claude Code 等 Agent 直接调用）。
- 扩展 Raycast / Alfred / Keyboard Maestro 集成及 Homebrew 分发支持。
