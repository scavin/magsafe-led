# MagSafe LED API (v0.3)

[English README](README.md) · [设计方案与技术规格](docs/DESIGN.md) · [安全策略](SECURITY.md)

将 Apple Silicon MacBook 的 MagSafe 3 充电线指示灯变成安全、轻量、可编程的物理通知灯。

- 独立运行，零第三方依赖（纯 Swift 6 + IOKit / Network.framework）
- MIT 开源协议（净室独立实现 AppleSMC 访问层）
- 最小权限架构：仅 `magsafe-led-helper` 需要 root，且仅允许写入 SMC `ACLC` 键
- 完整工具链：`magsafe-led`（CLI）、`magsafe-led-api`（本地 HTTP API）、`magsafe-led-mcp`（原生 MCP Server）、`magsafe-led-demo`（极简 5 按钮原生控制开关）

## 快速开始

### 1. 编译 Release 二进制

```bash
./scripts/build.sh
```

编译产物及 `SHA256SUMS.txt` 将输出至 `dist/`。

### 2. 安装后台服务（仅需一次 `sudo`）

```bash
./scripts/install.sh
```

安装完成后，当前桌面用户即可免 `sudo` 调用全部 CLI 与 Demo 开关。

### 3. CLI 常用命令

```bash
# 探测硬件与服务状态
magsafe-led probe
magsafe-led status
magsafe-led service status

# 基础控制（默认 5 秒后自动恢复系统控制）
magsafe-led green
magsafe-led amber --duration 10s
magsafe-led off --duration 3s
magsafe-led reset

# 闪烁与自定义序列
magsafe-led blink green --count 3
magsafe-led blink alternate --interval 500ms --duration 5s
magsafe-led pattern "green:500ms,amber:500ms,off:250ms" --repeat 3

# 任务队列与控制
magsafe-led queue
magsafe-led stop --clear-queue
magsafe-led status --json
```

### 4. 启动极简原生 Demo 控制开关

```bash
./dist/magsafe-led-demo
# 或开发态直接运行：
swift run magsafe-led-demo
```

提供「绿色」「橙色」「关闭」「闪烁（绿橙交替/绿闪/橙闪）」「恢复系统控制」按钮；切换按钮即时生效，关闭窗口时自动恢复 macOS 系统控制。

### 5. 本地 HTTP API（可选，默认关闭）

```bash
# 1. 生成 256-bit 随机 Bearer Token（保存至 ~/.config/magsafe-led/api-token，权限 0600）
magsafe-led api init

# 2. 以普通用户权限启动本机 HTTP API（默认仅监听 127.0.0.1:8765）
./dist/magsafe-led-api

# 3. 使用 curl 调用示例
TOKEN="$(cat ~/.config/magsafe-led/api-token)"
curl -X POST http://127.0.0.1:8765/v1/blink \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"colors":["green","amber"],"interval_ms":500,"duration_ms":5000}'
```

更多集成示例见 `examples/`（`curl-cheatsheet.sh`、`n8n/`、`home-assistant/`、`shortcuts/`）。

### 6. MCP Server 与 AI Agent 完工灯光通知 Demo

```bash
# 1. 运行实时 MCP 演练（模拟 Agent 开始工作 -> 等待确认 -> 报错 -> 完工绿闪 3 次）
./examples/agent-notify-demo/simulate-agent.sh

# 2. Claude Code 一键接入 MCP
claude mcp add magsafe-led -- /usr/local/bin/magsafe-led-mcp
```

开箱即用的 Claude Code Hooks、Codex CLI `notify` 回调与 `CLAUDE.md` / `AGENTS.md` 提示词模板见 [examples/agent-notify-demo/README.md](examples/agent-notify-demo/README.md)；完整 MCP 工具列表见 [examples/mcp/README.md](examples/mcp/README.md)。Raycast、Alfred、Keyboard Maestro 与 Homebrew Formula 模板分别位于 `examples/` 与 `packaging/homebrew/`。

### 7. 卸载

```bash
./scripts/uninstall.sh
# 如需同时清除白名单配置：
./scripts/uninstall.sh --purge-config
```

## 文档

- 设计方案与技术规格：[docs/DESIGN.md](docs/DESIGN.md)
- Phase 1 真机验证报告：[docs/HARDWARE_REPORT.md](docs/HARDWARE_REPORT.md)
- 安全策略：[SECURITY.md](SECURITY.md)
