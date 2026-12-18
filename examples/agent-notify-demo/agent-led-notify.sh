#!/usr/bin/env bash
# Unified MagSafe 3 physical LED notifier for AI Agents (Claude Code, Codex CLI, etc.).
#
# Usage:
#   agent-led-notify.sh done | attention | error | working | reset
#   agent-led-notify.sh claude-stop              # Claude Code `hooks.Stop`
#   agent-led-notify.sh claude-notification      # Claude Code `hooks.Notification`
#   agent-led-notify.sh antigravity-stop         # Antigravity `hooks.json` Stop (outputs `{}`)
#   agent-led-notify.sh antigravity-ask          # Antigravity `hooks.json` PreToolUse ask_question (outputs `{"decision":"allow"}`)
#   agent-led-notify.sh codex '<json-payload>'   # Codex CLI `~/.codex/config.toml` notify
#   agent-led-notify.sh wrap -- <command...>     # Run any command; green on 0, amber on failure
#
# Environment variables:
#   MAGSAFE_NOTIFY_VIA=mcp|cli   Transport backend (default: mcp if available, else cli)
#   MAGSAFE_LED_MCP=/path/to/magsafe-led-mcp
#   MAGSAFE_LED_CLI=/path/to/magsafe-led

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

find_bin() {
  local name="$1"
  local override="$2"
  if [[ -n "${override}" && -x "${override}" ]]; then
    echo "${override}"
    return 0
  fi
  if command -v "${name}" >/dev/null 2>&1; then
    command -v "${name}"
    return 0
  fi
  if [[ -x "/usr/local/bin/${name}" ]]; then
    echo "/usr/local/bin/${name}"
    return 0
  fi
  if [[ -x "${REPO_ROOT}/dist/${name}" ]]; then
    echo "${REPO_ROOT}/dist/${name}"
    return 0
  fi
  return 1
}

MCP_BIN="$(find_bin "magsafe-led-mcp" "${MAGSAFE_LED_MCP:-}" || true)"
CLI_BIN="$(find_bin "magsafe-led" "${MAGSAFE_LED_CLI:-}" || true)"
VIA="${MAGSAFE_NOTIFY_VIA:-auto}"

trigger_via_mcp() {
  local event="$1"
  local dedupe="$2"
  local priority="$3"
  local tool_req

  if [[ "${event}" == "reset" ]]; then
    tool_req='{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"magsafe_led_reset","arguments":{}}}'
  else
    tool_req=$(printf '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"magsafe_led_notify","arguments":{"event":"%s","priority":"%s","dedupe_key":"%s"}}}' \
      "${event}" "${priority}" "${dedupe}")
  fi

  printf '%s\n%s\n%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"agent-led-notify","version":"0.3.0"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    "${tool_req}" \
    | "${MCP_BIN}" >/dev/null 2>&1 || true
}

trigger_via_cli() {
  local event="$1"
  local dedupe="$2"
  local priority="$3"

  case "${event}" in
    task_done)
      "${CLI_BIN}" blink alternate --count 10 --interval 400ms --priority "${priority}" --dedupe-key "${dedupe}" >/dev/null 2>&1 || true
      ;;
    needs_attention)
      "${CLI_BIN}" blink alternate --interval 500ms --duration 5s --priority "${priority}" --policy coalesce --dedupe-key "${dedupe}" >/dev/null 2>&1 || true
      ;;
    error)
      "${CLI_BIN}" blink amber --count 4 --interval 350ms --priority "${priority}" --dedupe-key "${dedupe}" >/dev/null 2>&1 || true
      ;;
    working)
      "${CLI_BIN}" green --duration 2s --priority "${priority}" --policy coalesce --dedupe-key "${dedupe}" >/dev/null 2>&1 || true
      ;;
    reset)
      "${CLI_BIN}" reset >/dev/null 2>&1 || true
      ;;
  esac
}

emit_event() {
  local event="$1"
  local dedupe="${2:-agent-notify}"
  local priority="${3:-normal}"

  if [[ "${VIA}" == "mcp" || ( "${VIA}" == "auto" && -n "${MCP_BIN}" ) ]]; then
    if [[ -n "${MCP_BIN}" ]]; then
      trigger_via_mcp "${event}" "${dedupe}" "${priority}"
      return 0
    fi
  fi

  if [[ -n "${CLI_BIN}" ]]; then
    trigger_via_cli "${event}" "${dedupe}" "${priority}"
    return 0
  fi

  # Never break the calling agent if binaries are missing or laptop is on battery
  return 0
}

ACTION="${1:-help}"
shift || true

case "${ACTION}" in
  done|task_done)
    emit_event "task_done" "agent-done" "normal"
    ;;
  attention|needs_attention|confirm)
    emit_event "needs_attention" "agent-attention" "high"
    ;;
  error|fail)
    emit_event "error" "agent-error" "high"
    ;;
  working|start)
    emit_event "working" "agent-working" "low"
    ;;
  reset)
    emit_event "reset" "agent-reset" "normal"
    ;;
  claude-stop)
    # Drain stdin JSON from Claude Code hook without failing
    cat >/dev/null 2>&1 || true
    emit_event "task_done" "claude-code-stop" "normal"
    ;;
  claude-notification)
    # Inspect Claude Code notification payload when present
    PAYLOAD="$(cat 2>/dev/null || true)"
    if [[ "${PAYLOAD}" == *"error"* || "${PAYLOAD}" == *"failed"* ]]; then
      emit_event "error" "claude-code-error" "high"
    else
      emit_event "needs_attention" "claude-code-notify" "high"
    fi
    ;;
  antigravity-stop)
    # Antigravity Stop hook receives camelCase JSON on stdin and strictly expects JSON on stdout.
    PAYLOAD="$(cat 2>/dev/null || true)"
    if [[ "${PAYLOAD}" == *'"terminationReason":"USER_CANCELED"'* || "${PAYLOAD}" == *'"terminationReason": "USER_CANCELED"'* ]]; then
      : # Skip blinking when user manually stopped the turn
    elif [[ "${PAYLOAD}" == *'"fullyIdle":false'* || "${PAYLOAD}" == *'"fullyIdle": false'* ]]; then
      : # Background task still running; wait until truly idle
    elif [[ "${PAYLOAD}" == *'"terminationReason":"ERROR"'* || "${PAYLOAD}" == *'"terminationReason": "ERROR"'* ]]; then
      emit_event "error" "antigravity-error" "high"
    else
      emit_event "task_done" "antigravity-stop" "normal"
    fi
    printf '{}\n'
    ;;
  antigravity-ask)
    # Antigravity PreToolUse hook (matcher: "ask_question") -> notify user and allow tool execution.
    cat >/dev/null 2>&1 || true
    emit_event "needs_attention" "antigravity-ask" "high"
    printf '{"decision":"allow"}\n'
    ;;
  codex)
    # Codex CLI passes JSON notification as the final argument (e.g. {"type":"agent-turn-complete",...})
    PAYLOAD="${1:-}"
    if [[ "${PAYLOAD}" == *"error"* || "${PAYLOAD}" == *"failed"* ]]; then
      emit_event "error" "codex-error" "high"
    elif [[ "${PAYLOAD}" == *"approval"* || "${PAYLOAD}" == *"permission"* || "${PAYLOAD}" == *"input"* ]]; then
      emit_event "needs_attention" "codex-attention" "high"
    else
      emit_event "task_done" "codex-turn-complete" "normal"
    fi
    ;;
  wrap)
    if [[ "${1:-}" == "--" ]]; then
      shift
    fi
    if [[ "$#" -eq 0 ]]; then
      echo "Usage: $0 wrap -- <command...>" >&2
      exit 2
    fi
    emit_event "working" "cmd-wrap-start" "low"
    set +e
    "$@"
    CMD_EXIT=$?
    set -e
    if [[ "${CMD_EXIT}" -eq 0 ]]; then
      emit_event "task_done" "cmd-wrap-done" "normal"
    else
      emit_event "error" "cmd-wrap-error" "high"
    fi
    exit "${CMD_EXIT}"
    ;;
  -h|--help|help)
    cat <<'EOF'
agent-led-notify.sh — MagSafe 3 LED notification bridge for AI Agents

Subcommands:
  done | attention | error | working | reset
  claude-stop              Claude Code hooks.Stop handler
  claude-notification      Claude Code hooks.Notification handler
  antigravity-stop         Antigravity hooks.json Stop handler (outputs `{}`)
  antigravity-ask          Antigravity hooks.json PreToolUse ask_question handler
  codex '<json>'           Codex CLI notify handler
  wrap -- <command...>     Run any CLI/Agent command and signal exit status via LED

Env overrides:
  MAGSAFE_NOTIFY_VIA=mcp|cli   Force MCP JSON-RPC or CLI transport (default: auto -> mcp)
EOF
    ;;
  *)
    echo "Unknown subcommand: ${ACTION}" >&2
    exit 2
    ;;
esac
