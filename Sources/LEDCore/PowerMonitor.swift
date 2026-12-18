import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

public enum SystemPowerEvent: Sendable, Equatable {
    case systemWillSleep
    case systemDidWake
    case powerDisconnected
    case powerConnected
}

/// Read-only power source and external power adapter inspector.
public enum PowerMonitor {
    public static func currentPowerStatus() -> PowerStatus {
        var isConnectedToAC = false
        var powerSourceState = "Unknown"
        var batteryPercent: Int?
        var isCharging: Bool?

        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                    powerSourceState = state
                    if state == kIOPSACPowerValue as String {
                        isConnectedToAC = true
                    }
                }
                if let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                   let max = desc[kIOPSMaxCapacityKey as String] as? Int,
                   max > 0 {
                    batteryPercent = Int((Double(current) / Double(max) * 100.0).rounded())
                }
                if let charging = desc[kIOPSIsChargingKey as String] as? Bool {
                    isCharging = charging
                }
            }
        }

        var adapterName: String?
        var adapterDescription: String?
        var adapterFamilyCode: Int?
        var adapterWatts: Int?
        var adapterDetailsRaw: [String: String] = [:]

        if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            isConnectedToAC = true
            adapterName = details["Name"] as? String
            adapterDescription = details["Description"] as? String
            adapterFamilyCode = details[kIOPSPowerAdapterFamilyKey as String] as? Int
            adapterWatts = details[kIOPSPowerAdapterWattsKey as String] as? Int

            for (key, value) in details {
                adapterDetailsRaw[key] = String(describing: value)
            }
        }

        return PowerStatus(
            isConnectedToAC: isConnectedToAC,
            powerSourceState: powerSourceState,
            batteryPercent: batteryPercent,
            isCharging: isCharging,
            adapterName: adapterName,
            adapterDescription: adapterDescription,
            adapterFamilyCode: adapterFamilyCode,
            adapterWatts: adapterWatts,
            adapterDetailsRaw: adapterDetailsRaw
        )
    }
}

/// Observes macOS sleep/wake notifications and AC power attach/detach events on a dedicated background RunLoop.
public final class SystemPowerEventObserver: @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (SystemPowerEvent) -> Void
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifierObject: io_object_t = 0
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var lastACConnected: Bool
    private var isStopped = false

    public init(onEvent: @escaping @Sendable (SystemPowerEvent) -> Void) {
        self.handler = onEvent
        self.lastACConnected = PowerMonitor.currentPowerStatus().isConnectedToAC
    }

    deinit {
        stop()
    }

    public func start() {
        lock.lock()
        guard thread == nil && !isStopped else {
            lock.unlock()
            return
        }
        let worker = Thread { [weak self] in
            self?.runObserverLoop()
        }
        worker.name = "com.appinn.magsafe-led.power-observer"
        self.thread = worker
        lock.unlock()
        worker.start()
    }

    public func stop() {
        lock.lock()
        isStopped = true
        let rl = runLoop
        lock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
    }

    private func runObserverLoop() {
        let rl = CFRunLoopGetCurrent()
        lock.lock()
        self.runLoop = rl
        let stopped = isStopped
        lock.unlock()

        guard !stopped else { return }

        let contextPtr = Unmanaged.passUnretained(self).toOpaque()

        var localNotifyPort: IONotificationPortRef?
        var localNotifier: io_object_t = 0
        let sleepCallback: IOServiceInterestCallback = { refCon, _, messageType, messageArgument in
            guard let refCon else { return }
            let observer = Unmanaged<SystemPowerEventObserver>.fromOpaque(refCon).takeUnretainedValue()
            observer.handleSystemPowerMessage(messageType: messageType, messageArgument: messageArgument)
        }

        let port = IORegisterForSystemPower(contextPtr, &localNotifyPort, sleepCallback, &localNotifier)
        if port != 0, let localNotifyPort {
            lock.lock()
            self.rootPort = port
            self.notifyPort = localNotifyPort
            self.notifierObject = localNotifier
            lock.unlock()

            CFRunLoopAddSource(
                rl,
                IONotificationPortGetRunLoopSource(localNotifyPort).takeUnretainedValue(),
                .defaultMode
            )
        }

        let psCallback: IOPowerSourceCallbackType = { refCon in
            guard let refCon else { return }
            let observer = Unmanaged<SystemPowerEventObserver>.fromOpaque(refCon).takeUnretainedValue()
            observer.handlePowerSourceChange()
        }

        if let source = IOPSNotificationCreateRunLoopSource(psCallback, contextPtr)?.takeRetainedValue() {
            lock.lock()
            self.powerSourceRunLoopSource = source
            lock.unlock()
            CFRunLoopAddSource(rl, source, .defaultMode)
        }

        CFRunLoopRun()

        // Cleanup on loop exit
        lock.lock()
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(rl, source, .defaultMode)
            powerSourceRunLoopSource = nil
        }
        if notifierObject != 0 {
            var obj = notifierObject
            IODeregisterForSystemPower(&obj)
            notifierObject = 0
        }
        if let localPort = notifyPort {
            CFRunLoopRemoveSource(rl, IONotificationPortGetRunLoopSource(localPort).takeUnretainedValue(), .defaultMode)
            IONotificationPortDestroy(localPort)
            notifyPort = nil
        }
        if rootPort != 0 {
            IOServiceClose(rootPort)
            rootPort = 0
        }
        runLoop = nil
        lock.unlock()
    }

    private func handleSystemPowerMessage(messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        // Constants from IOKit/IOMessage.h:
        // kIOMessageCanSystemSleep   = 0xE0000270
        // kIOMessageSystemWillSleep  = 0xE0000280
        // kIOMessageSystemHasPoweredOn = 0xE0000300
        let canSleep: UInt32 = 0xE0000270
        let willSleep: UInt32 = 0xE0000280
        let hasPoweredOn: UInt32 = 0xE0000300

        switch messageType {
        case canSleep:
            allowPowerChange(messageArgument)
        case willSleep:
            handler(.systemWillSleep)
            allowPowerChange(messageArgument)
        case hasPoweredOn:
            handler(.systemDidWake)
        default:
            break
        }
    }

    private func allowPowerChange(_ messageArgument: UnsafeMutableRawPointer?) {
        lock.lock()
        let port = rootPort
        lock.unlock()
        guard port != 0 else { return }
        let notificationID = Int(bitPattern: messageArgument)
        IOAllowPowerChange(port, notificationID)
    }

    private func handlePowerSourceChange() {
        let nowConnected = PowerMonitor.currentPowerStatus().isConnectedToAC
        lock.lock()
        let previous = lastACConnected
        lastACConnected = nowConnected
        lock.unlock()

        if previous != nowConnected {
            handler(nowConnected ? .powerConnected : .powerDisconnected)
        }
    }
}
