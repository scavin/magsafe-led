# Keyboard Maestro 集成示例

在 Keyboard Maestro Macro 中添加 **Execute a Shell Script** 动作（选择 `Ignore Results` 或 `Display Results Briefly`）：

- **编译 / 打包完成提醒（绿闪 2 次）**：
  ```bash
  /usr/local/bin/magsafe-led blink green --count 2 --interval 400ms
  ```
- **番茄钟结束提醒（绿橙交替 6 秒）**：
  ```bash
  /usr/local/bin/magsafe-led blink alternate --interval 500ms --duration 6s --priority high
  ```
- **会议中勿扰（熄灭或常亮橙色，可配合退出会议自动 `reset`）**：
  ```bash
  /usr/local/bin/magsafe-led off --persist --policy replace
  # 会议结束 Macro 中执行：
  /usr/local/bin/magsafe-led reset
  ```
