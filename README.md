# MagSafe LED API

Turn the Apple Silicon MacBook MagSafe 3 charging cable LED into a safe, lightweight, programmable physical notification light for CLI scripts, automation workflows, and AI Agents.

[中文文档 (README.zh-CN.md)](README.zh-CN.md) · [Architecture & Design (docs/DESIGN.md)](docs/DESIGN.md) · [Security Policy (SECURITY.md)](SECURITY.md)

## Highlights

- **Standalone & Zero Third-Party Dependencies**: Pure Swift 6 + macOS system frameworks (`IOKit`, `Network.framework`, `AppKit`/`SwiftUI`).
- **Clean-Room MIT License**: Independent `AppleSMC` `ACLC` implementation; does not touch battery charge limits or charging current.
- **Least-Privilege Security Model**:
  - Only `magsafe-led-helper` runs as `root:wheel` from `/Library/PrivilegedHelperTools/`.
  - Compile-time whitelist restricts SMC writes exclusively to `ACLC` (`0x00`, `0x01`, `0x03`, `0x04`).
  - Local Unix Domain Socket enforces kernel-verified `LOCAL_PEERCRED` UID allowlist, 16 KB frame cap, and per-UID token-bucket rate limiting.
  - Temporary overrides auto-restore macOS control after completion, on sleep, on power disconnect, or on external LED takeover.
- **Complete Interface Suite**:
  - `magsafe-led`: Unprivileged CLI (`green`, `amber`, `off`, `blink`, `pattern`, `queue`, `stop`, `reset`, `--json`, `--direct`)
  - `magsafe-led-api`: Optional loopback-only (`127.0.0.1:8765`) HTTP/1.1 API with 256-bit Bearer Token & DNS rebinding protection
  - `magsafe-led-mcp`: Native stdio JSON-RPC 2.0 MCP Server for Claude Code, Codex, and Antigravity
  - `magsafe-led-demo`: Minimal native macOS 5-button control window (Green / Amber / Off / Blink / Reset; auto-resets on close)

## Requirements

- Apple Silicon MacBook with **MagSafe 3**
- macOS 14+ (hardware-verified on macOS 27.2.1 `arm64`)
- Xcode / Swift 6 toolchain (to build from source)

## Quick Start

### 1. Build & Install

```bash
./scripts/build.sh
./scripts/install.sh
```

`install.sh` requires `sudo` once to install the privileged helper into `/Library/PrivilegedHelperTools/` and authorize your current macOS user UID. Afterward, all CLI, HTTP API, MCP, and Demo commands run without `sudo`.

### 2. CLI Usage

```bash
# Hardware probe & service status
magsafe-led probe
magsafe-led status
magsafe-led service status

# Solid colors (auto-restores macOS control after 5s by default)
magsafe-led green
magsafe-led amber --duration 10s
magsafe-led off --duration 3s
magsafe-led reset

# Blink & custom sequences
magsafe-led blink green --count 3
magsafe-led blink alternate --interval 500ms --duration 5s
magsafe-led pattern "green:500ms,amber:500ms,off:250ms" --repeat 3

# Queue & JSON output
magsafe-led queue
magsafe-led stop --clear-queue
magsafe-led status --json
```

### 3. Minimal Native Demo Switch

```bash
./dist/magsafe-led-demo
```

### 4. Optional Local HTTP API

```bash
# Generate 256-bit Bearer token at ~/.config/magsafe-led/api-token (mode 0600)
magsafe-led api init

# Start loopback-only HTTP server (non-root)
magsafe-led-api

# Example call
TOKEN="$(cat ~/.config/magsafe-led/api-token)"
curl -X POST http://127.0.0.1:8765/v1/blink \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"colors":["green","amber"],"interval_ms":500,"duration_ms":5000}'
```

### 5. MCP Server (AI Agents)

Register `/usr/local/bin/magsafe-led-mcp` as a stdio MCP server (see [examples/mcp/README.md](examples/mcp/README.md) for Claude Code, Codex, and Antigravity configs):

```bash
claude mcp add magsafe-led -- /usr/local/bin/magsafe-led-mcp
```

### 6. Uninstall

```bash
./scripts/uninstall.sh
# Add --purge-config to also remove /Library/Application Support/magsafe-led
```

## Integrations & Examples

- **AI Agent Completion Light Demo (Claude Code / Codex / MCP)**: [examples/agent-notify-demo/README.md](examples/agent-notify-demo/README.md)
- AI Agents / MCP Reference: [examples/mcp/README.md](examples/mcp/README.md)
- HTTP `curl` Cheatsheet: [examples/curl-cheatsheet.sh](examples/curl-cheatsheet.sh)
- n8n Workflow: [examples/n8n/magsafe-led-notify.json](examples/n8n/magsafe-led-notify.json)
- Home Assistant: [examples/home-assistant/configuration.yaml](examples/home-assistant/configuration.yaml)
- Apple Shortcuts: [examples/shortcuts/README.md](examples/shortcuts/README.md)
- Raycast / Alfred / Keyboard Maestro: `examples/raycast/`, `examples/alfred/`, `examples/keyboard-maestro/`
- Homebrew Formula template: [packaging/homebrew/magsafe-led.rb](packaging/homebrew/magsafe-led.rb)

## Testing

```bash
swift test
```

All unit, scheduler, security, HTTP, and MCP tests run against mock SMC transports without touching real hardware.

## License

MIT License — see [LICENSE](LICENSE).
