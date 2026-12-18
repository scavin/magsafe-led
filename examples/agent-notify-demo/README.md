# AI Agent 完工物理灯光通知 Demo（Antigravity / Claude Code / Codex / MCP）

让 MacBook 的 MagSafe 3 充电线指示灯成为 AI Agent 的物理状态灯：当你切去干别的或离开工位时，抬头看一眼充电线就知道 Agent 是**干完了**、**卡在确认弹窗**还是**报错了**。

## 灯光语义约定

| Agent 状态 | MCP `event` | 物理灯效 | 自动恢复 |
| :--- | :--- | :--- | :--- |
| 开始执行长任务 | `working` | 绿灯脉冲 2 秒 | 是 |
| 等待人工确认 / 权限审批 | `needs_attention` | **绿橙交替闪烁 5 秒**（高优先级） | 是 |
| 编译 / 测试失败 | `error` | **橙灯快闪 4 次**（高优先级） | 是 |
| 任务顺利完成 | `task_done` | **绿橙交替闪烁 10 次（约 8 秒）** | 是 |

---

## 一、先看效果：15 秒实时 MCP 演练

直接运行演练脚本，它会真实通过 `magsafe-led-mcp`（JSON-RPC 2.0 over stdio）完整跑一遍 Agent 生命周期（开始干活 → 等待确认 → 测试报错 → 修复完成）：

```bash
cd /path/to/magsafe-led
./examples/agent-notify-demo/simulate-agent.sh
```

> 按 `Ctrl+C` 会立即调用 `magsafe_led_reset` 恢复系统控制。

---

## 二、接入 Claude Code（推荐：MCP + Hooks 双保险）

### 1. 注册 MCP Server（让 Claude 可按语义主动打灯）

```bash
claude mcp add magsafe-led -- /usr/local/bin/magsafe-led-mcp
```

### 2. 配置 Hooks（100% 确定性触发，零 Token 消耗）

编辑 `~/.claude/settings.json`，把路径指向仓库里的 `agent-led-notify.sh`（可先将其复制到 `~/.local/bin/agent-led-notify.sh`）：

```json
{
  "hooks": {
    "Stop": [
      {
        "matcher": "",
        "hooks": [
          {
            "type": "command",
            "command": "\"/path/to/magsafe-led/examples/agent-notify-demo/agent-led-notify.sh\" claude-stop"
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
            "command": "\"/path/to/magsafe-led/examples/agent-notify-demo/agent-led-notify.sh\" claude-notification"
          }
        ]
      }
    ]
  }
}
```

> 即使笔记本拔掉电源或 Helper 暂停，该脚本也始终静默返回退出码 `0`，不会打断 Claude Code。

---

## 三、接入 Codex CLI（MCP + `notify` 回调）

编辑 `~/.codex/config.toml`：

```toml
# 1. 每轮任务结束自动触发 MagSafe 绿橙交替闪烁 10 次（零 Token 消耗）
notify = ["/path/to/magsafe-led/examples/agent-notify-demo/agent-led-notify.sh", "codex"]

# 2. 注册 MCP Server（供 Codex 在等待确认或长任务节点主动控制灯光）
[mcp_servers.magsafe-led]
command = "/usr/local/bin/magsafe-led-mcp"
args = []
```

---

## 四、接入 Antigravity（MCP + 全局生命周期 Hooks）

Antigravity 支持全局配置（`~/.gemini/config/`，对所有项目生效）或单项目配置（`.agents/`）。

### 1. 注册 MCP Server（`~/.gemini/config/mcp_config.json`）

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

### 2. 配置全局 Hooks（`~/.gemini/config/hooks.json`，零 Token 消耗自动触发）

- **`Stop`**：Antigravity 本轮真正执行完毕（`fullyIdle: true`）时自动绿橙交替闪烁 10 次；报错中断时自动橙闪 4 次；如果你手动点取消（`USER_CANCELED`）或仍有后台任务在跑（`fullyIdle: false`），则静默不误报。
- **`PreToolUse`（`ask_question`）**：Antigravity 弹出选择框等你确认时，自动绿橙交替闪烁 5 秒。

```json
{
  "magsafe-led-notify": {
    "Stop": [
      {
        "type": "command",
        "command": "\"/path/to/magsafe-led/examples/agent-notify-demo/agent-led-notify.sh\" antigravity-stop",
        "timeout": 5
      }
    ],
    "PreToolUse": [
      {
        "matcher": "ask_question",
        "hooks": [
          {
            "type": "command",
            "command": "\"/path/to/magsafe-led/examples/agent-notify-demo/agent-led-notify.sh\" antigravity-ask",
            "timeout": 5
          }
        ]
      }
    ]
  }
}
```

---

## 五、给 Agent 的规则片段（`GEMINI.md` / `CLAUDE.md` / `AGENTS.md`）

如果你希望接入了 `magsafe-led-mcp` 的 AI Agent 主动用灯光汇报状态，可以把下面这段粘贴进你的全局 `CLAUDE.md` 或 `AGENTS.md`：

```markdown
## Physical LED Notifications (MagSafe 3 MCP)
When the `magsafe-led` MCP server is available:
- Before asking the user for approval, clarification, or a blocking decision, call `magsafe_led_notify` with `{"event": "needs_attention"}`.
- After finishing a multi-step coding, build, or research task, call `magsafe_led_notify` with `{"event": "task_done"}`.
- If a build/test fails fatally and cannot be auto-fixed, call `magsafe_led_notify` with `{"event": "error"}`.
- Never leave the LED in `persist: true` mode unless explicitly requested by the user.
```

---

## 六、包装任意命令行 / 构建脚本

无需任何配置，直接用 `wrap` 包装任意耗时命令（成功绿闪 3 次、失败橙闪 4 次，完整保留原退出码）：

```bash
./examples/agent-notify-demo/agent-led-notify.sh wrap -- swift test
```

> 默认优先通过 `magsafe-led-mcp` 发送 JSON-RPC 2.0 通知；也可通过 `MAGSAFE_NOTIFY_VIA=cli` 切换为直接调用 `magsafe-led` CLI。
