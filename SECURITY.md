# Security Policy

## 权限最小化边界

- **仅写入单个 SMC 键**：底层 `LEDCore` 通过 Swift 类型系统将 SMC 写入严格限制为 `ACLC` 键的合法白名单枚举值；生产控制仅使用 `0x00`（恢复系统控制）、`0x01`（熄灭）、`0x03`（绿）、`0x04`（橙），不触碰电池充电上限、电压、电流或任何其他 SMC 键。
- **独立 root Helper**：仅 `magsafe-led-helper` 以 `root:wheel` 运行，并强制安装于仅 root 可写的 `/Library/PrivilegedHelperTools/magsafe-led-helper`。CLI（`magsafe-led`）和演示开关（`magsafe-led-demo`）均以普通用户权限运行。
- **内核级 IPC 身份校验**：Helper 在读取任何请求体之前，通过 `LOCAL_PEERCRED` 校验连接方内核有效 UID，仅放行 `root` 与 `/Library/Application Support/magsafe-led/config.json` 白名单中的本地用户。
- **路径与输入防护**：关键目录与配置文件使用 `lstat` 与 `O_NOFOLLOW` 防范符号链接攻击；IPC 单帧上限 `16 KB`、并发连接上限 `32`、按 UID 令牌桶限流，Helper 不执行任何 Shell 或子进程。
- **充电故障提示保护**：常规控制命令默认 5 秒自动归还 macOS 系统控制；显式 `--persist` 带 1 小时安全熔断上限；系统睡眠、拔除电源、检测到外部修改指示灯及服务退出时均自动停止自定义任务或恢复系统控制。
