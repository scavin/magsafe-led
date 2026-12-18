# AI Agent / MCP Server 集成指南

`magsafe-led-mcp` 是零依赖的原生 stdio JSON-RPC 2.0 MCP Server，以普通用户权限运行并通过本地 Unix Socket 与 `magsafe-led-helper` 通信。

前提：已运行 `./scripts/install.sh`（会将 `magsafe-led` 与 `magsafe-led-mcp` 安装至 `/usr/local/bin/`）。

## 暴露的 MCP 工具

| 工具名 | 用途 |
| :--- | :--- |
| `magsafe_led_notify` | 语义化通知预设：`task_done`（绿橙交替 10 次）、`needs_attention`（绿橙交替 5 秒）、`error`（橙闪 4 次）、`working`（绿灯脉冲 2 秒） |
| `magsafe_led_status` | 查询指示灯当前状态、电源连接、电量与任务队列 |
| `magsafe_led_set` | 单色常亮/熄灭（默认 5 秒自动恢复系统控制） |
| `magsafe_led_blink` | 单色或交替闪烁 |
| `magsafe_led_pattern` | 自定义灯光序列 |
| `magsafe_led_stop` | 停止当前任务 |
| `magsafe_led_reset` | 清空队列并立即恢复 macOS 系统控制 |

---

## 1. Claude Code 接入

### 方式 A：注册为 MCP Server（让 Agent 主动调用）

```bash
claude mcp add magsafe-led -- /usr/local/bin/magsafe-led-mcp
```

### 方式 B：通过 Claude Code Hooks 自动触发（零 Token 消耗，推荐）

在 `~/.claude/settings.json` 中配置：

```json
{
  "hooks": {
    "Stop": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "/usr/local/bin/magsafe-led blink green --count 3 --interval 400ms"
          }
        ]
      }
    ],
    "Notification": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "/usr/local/bin/magsafe-led blink alternate --interval 500ms --duration 5s --priority high --policy coalesce --dedupe-key claude-confirm"
          }
        ]
      }
    ]
  }
}
```

---

## 2. Codex CLI 接入

在 `~/.codex/config.toml` 中添加：

```toml
[mcp_servers.magsafe-led]
command = "/usr/local/bin/magsafe-led-mcp"
args = []
```

---

## 3. Antigravity / 通用 MCP 客户端 JSON 配置

```json
{
  "mcpServers": {
    "magsafe-led": {
      "command": "/usr/local/bin/magsafe-led-mcp",
      "args": []
    }
  }
}
```

---

## 4. 终端快速冒烟测试 MCP 协议

```bash
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1.0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"magsafe_led_notify","arguments":{"event":"task_done"}}}' \
  | /usr/local/bin/magsafe-led-mcp
```
