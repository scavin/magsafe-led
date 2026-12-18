#!/usr/bin/env bash
# Interactive live demo simulating an AI Agent (Claude Code / Codex) lifecycle
# driving the MagSafe 3 LED directly through `magsafe-led-mcp` (JSON-RPC 2.0 over stdio).
#
# Usage:
#   ./examples/agent-notify-demo/simulate-agent.sh           # Run full 4-stage demo
#   ./examples/agent-notify-demo/simulate-agent.sh --quick   # Shorter pauses between stages

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

MCP_BIN="${MAGSAFE_LED_MCP:-}"
if [[ -z "${MCP_BIN}" ]]; then
  if command -v magsafe-led-mcp >/dev/null 2>&1; then
    MCP_BIN="$(command -v magsafe-led-mcp)"
  elif [[ -x "/usr/local/bin/magsafe-led-mcp" ]]; then
    MCP_BIN="/usr/local/bin/magsafe-led-mcp"
  elif [[ -x "${REPO_ROOT}/dist/magsafe-led-mcp" ]]; then
    MCP_BIN="${REPO_ROOT}/dist/magsafe-led-mcp"
  else
    echo "Error: magsafe-led-mcp not found. Run ./scripts/build.sh and ./scripts/install.sh first." >&2
    exit 1
  fi
fi

PAUSE_WORKING=3
PAUSE_ATTENTION=6
PAUSE_ERROR=4
PAUSE_DONE=4
if [[ "${1:-}" == "--quick" ]]; then
  PAUSE_WORKING=2
  PAUSE_ATTENTION=3
  PAUSE_ERROR=3
  PAUSE_DONE=3
fi

call_mcp_tool() {
  local tool_name="$1"
  local args_json="$2"
  local response

  response="$(
    printf '%s\n%s\n%s\n' \
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"simulate-agent-demo","version":"0.3.0"}}}' \
      '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
      "$(printf '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"%s","arguments":%s}}' "${tool_name}" "${args_json}")" \
      | "${MCP_BIN}" | tail -n 1
  )"

  if [[ "${response}" == *'"isError":true'* ]]; then
    echo "  [MCP error] ${response}" >&2
    return 1
  fi
  echo "  [MCP OK] ${tool_name}(${args_json})"
}

cleanup() {
  call_mcp_tool "magsafe_led_reset" "{}" >/dev/null 2>&1 || true
}
trap cleanup INT TERM

echo "========================================================"
echo " MagSafe 3 LED × AI Agent MCP 实时演示"
echo " MCP Server: ${MCP_BIN}"
echo "========================================================"
echo ""

echo "0) 检查当前硬件与服务状态 (magsafe_led_status)..."
call_mcp_tool "magsafe_led_status" "{}"
echo ""

echo "1) [Agent 开始工作] Codex / Claude Code 正在分析仓库并运行编译..."
echo "   -> 指示灯：绿色脉冲 2 秒 (event=working)"
call_mcp_tool "magsafe_led_notify" '{"event":"working","dedupe_key":"demo-agent"}'
sleep "${PAUSE_WORKING}"
echo ""

echo "2) [等待用户确认] Agent 请求执行高风险命令，等待人类批准..."
echo "   -> 指示灯：绿橙交替闪烁 5 秒 (event=needs_attention, priority=high)"
call_mcp_tool "magsafe_led_notify" '{"event":"needs_attention","priority":"high","dedupe_key":"demo-agent"}'
sleep "${PAUSE_ATTENTION}"
echo ""

echo "3) [测试失败] 单元测试报错，Agent 正在自动定位修复..."
echo "   -> 指示灯：橙色闪烁 4 次 (event=error, priority=high)"
call_mcp_tool "magsafe_led_notify" '{"event":"error","priority":"high","dedupe_key":"demo-agent"}'
sleep "${PAUSE_ERROR}"
echo ""

echo "4) [任务完成!] 所有修改通过测试，Agent 交付结果..."
echo "   -> 指示灯：绿色连闪 3 次，随后自动归还 macOS 系统控制 (event=task_done)"
call_mcp_tool "magsafe_led_notify" '{"event":"task_done","dedupe_key":"demo-agent"}'
sleep "${PAUSE_DONE}"
echo ""

echo "演练结束：MagSafe 指示灯已自动恢复 macOS 系统控制。"
