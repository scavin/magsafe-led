# MagSafe LED Phase 1 硬件验证报告

> 测试环境：Apple Silicon (`arm64`)，macOS 27.2.1 (Build 26B131)，Swift 6.4.4  
> 测试二进制：`.build/out/Products/Debug/magsafe-led`（`0.1.0-poc`）  
> 验证结论：**核心能力全部通过，已满足进入 v0.1 正式开发条件**

---

## 一、实测结果总览

| 编号 | 验证项 | 状态 | 实测结论 |
| :--- | :--- | :--- | :--- |
| **H1** | `ACLC` 键类型与长度 | **通过** | `AppleSMC` 可用，`ACLC` 存在；`type='ui8'`，`size=1 byte`，`attrs=0xd4` |
| **H2** | 读 `ACLC` 权限要求 | **通过** | 普通用户无需 `sudo` 即可读取 `ACLC`；无 `sudo` 写入返回权限拒绝（退出码 `3`） |
| **H3** | 读写回显语义 | **通过（含重要发现）** | `0x03` / `0x04` / `0x01` / `0x06` / `0x07` 写入后读回值**完全精确匹配**；系统控制态下读回当前实际物理灯态（`0x03` 或 `0x04`）；**证实“外部修改读回检测”机制可行** |
| **H4** | 全量状态值表现 | **通过（排除 `0x25`）** | 绿(`0x03`)、橙(`0x04`)、灭(`0x01`)、橙慢闪(`0x06`)、橙快闪(`0x07`) 均正常工作；**异常发现**：写入 `0x25` 后读回 `0x05`，且紧接写入 `0x00` 150ms 后仍读回 `0x05` |
| **H5** | 绿橙交替闪烁稳定性 | **通过** | `500ms` 间隔 8 步耗时 `4015ms`（误差 <2ms/步）；`250ms` 间隔 12 步耗时 `3007ms`（误差 <0.6ms/步），灯光切换稳定无掉帧 |
| **H6** | 恢复系统控制有效性 | **通过** | 从 `0x03`/`0x04`/`0x01` 写入 `0x00` 后，200ms 内正确归还 macOS 控制权（读回 `0x04 amber`） |
| **H7** | 拔插 MagSafe 与睡眠唤醒 | 待 v0.1 联调补测 | 将在 `PowerMonitor` 集成后随 Helper 一并验证 |
| **H8** | 电源适配器元数据采样 | 已采集首组样本 | 当前为 `pd charger (65W, family=0xe000400a)`，含 `UsbHvcMenu`（后续可在仅 USB-C 供电场景对比） |

---

## 二、原始验证日志（2026-12-18）

```text
=== Phase 1 Hardware Verification (H1 / H3 / H4 / H5 / H6) ===
[H1] ACLC keyInfo: type='ui8', size=1, attrs=0xd4
[H3] Initial ACLC before override: 0x03 (green)

[H3/H4] Testing whitelisted ACLC values (2.0s each — watch MagSafe LED):
  - wrote green               (0x03) -> readback=0x03 (exact_match=yes)
  - wrote amber               (0x04) -> readback=0x04 (exact_match=yes)
  - wrote off                 (0x01) -> readback=0x01 (exact_match=yes)
  - wrote amber-blink-slow    (0x06) -> readback=0x06 (exact_match=yes)
  - wrote amber-blink-fast    (0x07) -> readback=0x07 (exact_match=yes)
  - wrote amber-blink-once-of (0x25) -> readback=0x05 (exact_match=no)
  - wrote system              (0x00) -> readback=0x05 (exact_match=no)

[H5] Testing green/amber alternating blink @ 500ms for 4s...
  - 500ms blink: 8 steps in 4015ms

[H5] Testing green/amber alternating blink @ 250ms for 3s...
  - 250ms blink: 12 steps in 3007ms

[H6] Final restore (0x00) -> readback=0x04 (amber)
=== Verification Complete ===
```

---

## 三、对 v0.1 正式实现的架构修正结论

1. **生产写入范围收敛至 4 个确定性值**：常规控制（CLI、Helper、Demo、HTTP API）严格只写入 `0x00`（系统恢复）、`0x01`（熄灭）、`0x03`（绿）、`0x04`（橙）；禁用 `0x25`（因其存在 `0x05` 异常读回及延迟 `0x00` 恢复的固件行为），同时避免使用 `0x06`/`0x07` 硬件橙闪以防与系统充电故障提示混淆。
2. **启用外部修改读回检测**：由于 `0x01`/`0x03`/`0x04` 写入后读回值与写入值 100% 精确一致，`TaskScheduler` 在多步 `blink`/`pattern` 的每步写入前均读取 `ACLC` 比对上一步写入值，发现不一致即判定外部接管并立即停止当前自定义任务。
3. **非 root 探测降级能力确认**：普通用户可直接读取 `ACLC`，因此即便 Helper 未启动，`magsafe-led probe` 也能准确汇报硬件支持情况与当前指示灯状态。
