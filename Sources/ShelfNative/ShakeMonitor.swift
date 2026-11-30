import AppKit
import OSLog
import ShelfCore

@MainActor
final class ShakeMonitor {
    private let log = Logger(subsystem: "app.shelf.mac", category: "shake")
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var sampler: Timer?
    private var deadline: TimeInterval = 0
    private var observedChangeCount: Int?
    private var hasFileType = false
    private var gate = ShakeDragGate()
    private var sensitivity = ShakeSensitivity.medium
    var shouldSample: () -> Bool = { true }
    private let onShake: () -> Void

    init(onShake: @escaping () -> Void) {
        self.onShake = onShake
    }

    func start(sensitivity: ShakeSensitivity) -> Bool {
        if self.sensitivity != sensitivity {
            reset()
            self.sensitivity = sensitivity
            gate = ShakeDragGate(sensitivity: sensitivity)
        }
        if globalMonitor != nil { return true }
        // Mouse monitors are delivered on the main thread and need no key-event access.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return }
            self.reset()
            if event.type == .leftMouseDown, self.shouldSample(), self.isFinderClick(event) {
                self.samplePotentialDrag()
            }
        }
        guard globalMonitor != nil else { return false }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.reset()
            return event
        }
        log.debug("Experimental Finder shake monitoring started")
        return true
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        reset()
    }

    private func reset() {
        sampler?.invalidate()
        sampler = nil
        gate.mouseUp()
        observedChangeCount = nil
        hasFileType = false
    }

    private func isFinderClick(_ event: NSEvent) -> Bool {
        let target = event.cgEvent?.getIntegerValueField(.eventTargetUnixProcessID) ?? 0
        if let pid = pid_t(exactly: target), pid > 0,
           NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder" { return true }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    private func samplePotentialDrag() {
        let now = ProcessInfo.processInfo.systemUptime
        let changeCount = NSPasteboard(name: .drag).changeCount
        deadline = now + 30
        observedChangeCount = changeCount
        gate.mouseDown(changeCount: changeCount, timestamp: now)

        // A source can consume dragged events while AppKit tracks a native drag.
        // Only sample during a held Finder click, never while the app is idle.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 0.002
        sampler = timer
        RunLoop.main.add(timer, forMode: .common)
        log.debug("Observed Finder button-down")
    }

    private func sample() {
        let now = ProcessInfo.processInfo.systemUptime
        let leftButtonDown = NSEvent.pressedMouseButtons & 1 != 0
        guard now < deadline, leftButtonDown, shouldSample() else { reset(); return }
        let pasteboard = NSPasteboard(name: .drag)
        let changeCount = pasteboard.changeCount
        if observedChangeCount != changeCount {
            observedChangeCount = changeCount
            hasFileType = pasteboard.types?.contains(.fileURL) == true
            log.debug("Drag pasteboard changed; declares file URL: \(self.hasFileType, privacy: .public)")
        }
        guard hasFileType else { return }
        let point = NSEvent.mouseLocation
        let motion = ShakeSample(timestamp: now, x: point.x, y: point.y)
        if gate.mouseDragged(motion, changeCount: changeCount, hasFileType: hasFileType, leftButtonDown: leftButtonDown) {
            reset()
            log.info("Finder shake candidate summoned Shelf")
            onShake()
        }
    }
}
