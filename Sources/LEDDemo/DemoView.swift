import Foundation
import LEDProtocol
import SwiftUI

enum DemoSelection: String, Equatable {
    case system = "系统控制"
    case green = "绿灯常亮"
    case amber = "橙灯常亮"
    case off = "指示灯关闭"
    case blink = "闪烁中"
}

enum BlinkVariant: String, CaseIterable, Identifiable {
    case alternate = "绿橙交替"
    case green = "绿色闪烁"
    case amber = "橙色闪烁"

    var id: String { rawValue }

    var colors: [LEDColor] {
        switch self {
        case .alternate: return [.green, .amber]
        case .green: return [.green]
        case .amber: return [.amber]
        }
    }
}

@MainActor
final class DemoController: ObservableObject {
    @Published var selection: DemoSelection = .system
    @Published var blinkVariant: BlinkVariant = .alternate
    @Published var helperConnected: Bool = false
    @Published var statusMessage: String = "正在连接后台服务..."
    @Published var isBusy: Bool = false

    private let client = IPCClient()

    func refreshStatus() {
        let client = self.client
        Task.detached {
            let reachable = client.isReachable()
            if !reachable {
                await MainActor.run {
                    self.helperConnected = false
                    self.statusMessage = "未连接 Helper（请先运行 sudo magsafe-led install）"
                }
                return
            }

            do {
                let resp = try client.send(IPCRequest(command: .status))
                await MainActor.run {
                    self.helperConnected = true
                    if resp.ok, let st = resp.data?.status {
                        let power = st.powerConnected ? "已接电源" : "未接电源"
                        self.statusMessage = "服务正常 · \(power) · 当前: \(st.currentModeName)"
                    } else {
                        self.statusMessage = resp.error?.message ?? "服务响应异常"
                    }
                }
            } catch {
                await MainActor.run {
                    self.helperConnected = false
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    func selectSolid(_ color: LEDColor) {
        let targetSelection: DemoSelection
        switch color {
        case .green: targetSelection = .green
        case .amber: targetSelection = .amber
        case .off: targetSelection = .off
        }

        let req = IPCRequest(
            command: .led,
            payload: IPCRequestPayload(
                priority: .normal,
                policy: .replace,
                mode: color,
                persist: true
            )
        )
        sendControl(req, optimisticSelection: targetSelection)
    }

    func selectBlink() {
        let req = IPCRequest(
            command: .blink,
            payload: IPCRequestPayload(
                priority: .normal,
                policy: .replace,
                persist: true,
                colors: blinkVariant.colors,
                intervalMs: ProtocolLimits.defaultIntervalMs
            )
        )
        sendControl(req, optimisticSelection: .blink)
    }

    func selectReset() {
        let req = IPCRequest(command: .reset)
        sendControl(req, optimisticSelection: .system)
    }

    /// Synchronously restores macOS LED control when the demo window closes or exits.
    nonisolated func resetSynchronouslyForExit() {
        let client = IPCClient()
        if client.isReachable() {
            _ = try? client.send(IPCRequest(command: .reset))
        }
    }

    private func sendControl(_ request: IPCRequest, optimisticSelection: DemoSelection) {
        isBusy = true
        let client = self.client

        Task.detached {
            do {
                let resp = try client.send(request)
                await MainActor.run {
                    self.isBusy = false
                    if resp.ok {
                        self.helperConnected = true
                        self.selection = optimisticSelection
                        self.statusMessage = "已切换：\(optimisticSelection.rawValue)"
                    } else {
                        let msg = resp.error?.message ?? "执行失败"
                        self.statusMessage = "错误：\(msg)"
                    }
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.helperConnected = false
                    self.statusMessage = "连接失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

struct DemoView: View {
    @ObservedObject var controller: DemoController

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 10, height: 10)
                Text("MagSafe LED Demo")
                    .font(.headline)
                Spacer()
                Text(controller.selection.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                switchButton(
                    title: "绿色",
                    dotColor: .green,
                    isSelected: controller.selection == .green
                ) {
                    controller.selectSolid(.green)
                }

                switchButton(
                    title: "橙色",
                    dotColor: .orange,
                    isSelected: controller.selection == .amber
                ) {
                    controller.selectSolid(.amber)
                }

                switchButton(
                    title: "关闭",
                    dotColor: .gray,
                    isSelected: controller.selection == .off
                ) {
                    controller.selectSolid(.off)
                }

                switchButton(
                    title: "闪烁",
                    dotColor: .yellow,
                    isSelected: controller.selection == .blink
                ) {
                    controller.selectBlink()
                }
            }

            Picker("闪烁模式", selection: $controller.blinkVariant) {
                ForEach(BlinkVariant.allCases) { variant in
                    Text(variant.rawValue).tag(variant)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: controller.blinkVariant) { _, _ in
                if controller.selection == .blink {
                    controller.selectBlink()
                }
            }

            Button {
                controller.selectReset()
            } label: {
                Text("恢复系统控制")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(controller.selection == .system ? .accentColor : .secondary)

            Divider()

            HStack(spacing: 6) {
                Circle()
                    .fill(controller.helperConnected ? Color.green : Color.red)
                    .frame(width: 7, height: 7)
                Text(controller.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                Button("刷新") {
                    controller.refreshStatus()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear {
            controller.refreshStatus()
        }
    }

    private var indicatorColor: Color {
        switch controller.selection {
        case .green: return .green
        case .amber: return .orange
        case .off: return .gray
        case .blink: return .yellow
        case .system: return .blue
        }
    }

    @ViewBuilder
    private func switchButton(
        title: String,
        dotColor: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 10, height: 10)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? dotColor : nil)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? dotColor : Color.clear, lineWidth: 1.5)
        )
    }
}
