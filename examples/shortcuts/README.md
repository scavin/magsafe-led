# Apple 快捷指令（Shortcuts）集成示例

## 方式 A：直接调用 CLI（推荐，无需开启 HTTP 服务）

在 macOS「快捷指令」中添加 **运行 Shell 脚本**（Run Shell Script）操作：

```bash
/usr/local/bin/magsafe-led blink alternate --interval 500ms --duration 5s
```

适合番茄钟结束、聚焦模式切换、定时提醒等纯本机触发场景。

## 方式 B：调用本地 HTTP API（`magsafe-led-api`）

1. 先初始化并启动 HTTP API：
   ```bash
   magsafe-led api init
   magsafe-led-api
   ```
2. 在「快捷指令」中添加 **获取 URL 内容**（Get Contents of URL）：
   - **URL**：`http://127.0.0.1:8765/v1/blink`
   - **方法**：`POST`
   - **标头（Headers）**：
     - `Authorization`：`Bearer <你的 ~/.config/magsafe-led/api-token 内容>`
     - `Content-Type`：`application/json`
   - **请求体（JSON）**：
     - `colors`（数组）：`green`, `amber`
     - `interval_ms`（数字）：`500`
     - `duration_ms`（数字）：`5000`
     - `priority`（文本）：`normal`
