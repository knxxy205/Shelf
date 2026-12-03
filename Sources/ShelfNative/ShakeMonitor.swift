import AppKit
import OSLog
import ShelfCore

@MainActor
final class BrowserDragSource {
    static let shared = BrowserDragSource()
    private var frontmost: NSRunningApplication?
    private var isBrowser = false

    func activeBrowser() -> NSRunningApplication? {
        let application = NSWorkspace.shared.frontmostApplication
        if application != frontmost {
            frontmost = application
            isBrowser = application.map(Self.isWebBrowser) ?? false
        }
        return isBrowser ? application : nil
    }

    private static func isWebBrowser(_ application: NSRunningApplication) -> Bool {
        guard let bundleURL = application.bundleURL, let bundle = Bundle(url: bundleURL),
              let schemes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
              let documents = bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]],
              Set(schemes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() })
                .isSuperset(of: ["http", "https"]) else { return false }
        // Download managers also register HTTP(S). Browsers declare HTML documents.
        let webDocumentTypes: Set<String> = ["public.html", "public.xhtml", "html", "htm", "xhtml"]
        return documents.contains { document in
            let types = document["LSItemContentTypes"] as? [String] ?? []
            let extensions = document["CFBundleTypeExtensions"] as? [String] ?? []
            return (types + extensions).contains { webDocumentTypes.contains($0.lowercased()) }
        }
    }
}

@MainActor
package final class ShakeMonitor {
    private let log = Logger(subsystem: "app.shelf.mac", category: "shake")
    private let diagnosticsEnabled = ProcessInfo.processInfo.environment["SHELF_SHAKE_DIAGNOSTICS"] == "1"
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var sampler: Timer?
    private var finder: NSRunningApplication?
    private var nextIdleCheckpoint: TimeInterval = 0
    private var nextDragReport: TimeInterval = 0
    private var observedChangeCount: Int?
    private var nextTypeProbe: TimeInterval = 0
    private var hasFileType = false
    private var gate = ShakeDragGate()
    private enum Source: Equatable { case finder, browser(pid_t) }
    private var source: Source?
    private var sensitivity = ShakeSensitivity.medium
    var shouldSample: () -> Bool = { true }
    private let onShake: () -> Bool

    private let pasteboard: NSPasteboard
    private let browserDiagnostics: BrowserDragDiagnostics?
    private let finderIsFrontmost: () -> Bool
    private let browserPID: () -> pid_t?

    package init(pasteboard: NSPasteboard = NSPasteboard(name: .drag),
                 finderIsFrontmost: @escaping () -> Bool = {
                     NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
                 }, browserPID: @escaping () -> pid_t? = {
                     BrowserDragSource.shared.activeBrowser()?.processIdentifier
                 }, onShake: @escaping () -> Bool) {
        self.pasteboard = pasteboard
        browserDiagnostics = BrowserDragDiagnostics.isEnabled ? BrowserDragDiagnostics(pasteboard: pasteboard) : nil
        self.finderIsFrontmost = finderIsFrontmost
        self.browserPID = browserPID
        self.onShake = onShake
    }

    func start(sensitivity: ShakeSensitivity) -> Bool {
        if self.sensitivity != sensitivity {
            self.sensitivity = sensitivity
            gate.updateSensitivity(sensitivity)
            stopSampler(reason: "sensitivity changed")
        }
        if globalMonitor != nil { return true }
        // These monitors observe mouse events on the main thread.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved]
        ) { [weak self] event in
            self?.handleGlobalEvent(event)
        }
        guard globalMonitor != nil else {
            if diagnosticsEnabled { log.notice("Shake mouse monitor unavailable") }
            return false
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.endInput(at: event.timestamp, reason: "local button event")
            return event
        }
        if diagnosticsEnabled { log.notice("Shake mouse monitor installed") }
        return true
    }

    package func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        browserDiagnostics?.stop()
        gate.mouseUp(timestamp: ProcessInfo.processInfo.systemUptime)
        source = nil
        stopSampler(reason: "monitor stopped")
    }

    func panelDidShow() {
        gate.finishSampling()
        stopSampler(reason: "panel shown")
    }

    package func handleGlobalEvent(_ event: NSEvent) {
        browserDiagnostics?.observe(event)
        guard event.type != .leftMouseUp else {
            endInput(at: event.timestamp, reason: "button up")
            return
        }
        guard shouldSample() else { return }
        let activeSource: Source?
        if finderIsFrontmost() { activeSource = .finder }
        else if let pid = browserPID() { activeSource = .browser(pid) }
        else { activeSource = isFinderEvent(event) ? .finder : nil }
        if activeSource != source {
            stopSampler(reason: "source changed")
            source = activeSource
            gate = ShakeDragGate(sensitivity: sensitivity, allowsLatchedGeneration: activeSource == .finder)
            nextIdleCheckpoint = 0
        }
        guard activeSource != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if event.type == .mouseMoved {
            guard sampler == nil, now >= nextIdleCheckpoint, NSEvent.pressedMouseButtons == 0 else { return }
            nextIdleCheckpoint = now + 0.10
        }
        switch event.type {
        case .mouseMoved:
            let previousCount = gate.checkpointChangeCount
            let board = pasteboard
            let outcome = gate.idleMove(timestamp: event.timestamp, observedAt: now) {
                let count = board.changeCount
                let files = activeSource == .finder && previousCount != nil && count != previousCount
                    && supportsDeclaredTypes(board.types ?? [])
                return (count, files, ProcessInfo.processInfo.systemUptime)
            }
            if outcome == .fileDragStarted {
                startSampler(reason: "file drag seen while idle")
            }
        case .leftMouseDown:
            let accepted = gate.mouseDown(timestamp: event.timestamp, observedAt: now) {
                pasteboard.changeCount
            }
            if diagnosticsEnabled {
                reportInput("down", accepted: accepted, age: now - event.timestamp)
            }
            guard accepted else { return }
            stopSampler(reason: "new button down")
            startSampler(reason: "button down")
        case .leftMouseDragged:
            let accepted = gate.nativeDrag(timestamp: event.timestamp, observedAt: now) {
                pasteboard.changeCount
            }
            if diagnosticsEnabled, now >= nextDragReport {
                nextDragReport = now + 0.5
                reportInput("dragged", accepted: accepted, age: now - event.timestamp)
            }
            if accepted { startSampler(reason: "native drag event") }
        default:
            break
        }
    }

    private func isFinderEvent(_ event: NSEvent) -> Bool {
        // A global drag event can be routed to another process throughout a
        // Finder drag. WindowServer's target PID identifies the recipient.
        if finderIsFrontmost() { return true }
        let target = event.cgEvent?.getIntegerValueField(.eventTargetUnixProcessID) ?? 0
        if let pid = pid_t(exactly: target), pid > 0 {
            if finder?.processIdentifier == pid, finder?.isTerminated == false { return true }
            if let application = NSRunningApplication(processIdentifier: pid),
               let identifier = application.bundleIdentifier {
                guard identifier == "com.apple.finder" else { return false }
                finder = application
                return true
            }
        }
        return false
    }

    private func supportsDeclaredTypes(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        if source == .finder { return types.contains(.fileURL) }
        // Helium and Safari advertise different link types. The drop reader
        // defines the supported formats; this phase only reads declarations.
        return !BrowserDropPayload.webURLTypes.isDisjoint(with: types)
            || types.contains(where: BrowserDropPayload.rasterTypes.contains)
    }

    private func reportInput(_ kind: String, accepted: Bool, age: TimeInterval) {
        let finderActive = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        log.notice("Shake input \(kind, privacy: .public); Finder active: \(finderActive, privacy: .public), armed: \(accepted, privacy: .public), age seconds: \(age, privacy: .public)")
    }

    private func endInput(at timestamp: TimeInterval, reason: String) {
        if gate.mouseUp(timestamp: timestamp) { stopSampler(reason: reason) }
    }

    private func startSampler(reason: String) {
        guard sampler == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 0.002
        sampler = timer
        RunLoop.main.add(timer, forMode: .common)
        if diagnosticsEnabled { log.notice("Shake candidate started: \(reason, privacy: .public)") }
    }

    private func stopSampler(reason: String) {
        guard let sampler else { return }
        sampler.invalidate()
        self.sampler = nil
        observedChangeCount = nil
        nextTypeProbe = 0
        hasFileType = false
        if diagnosticsEnabled { log.notice("Shake candidate stopped: \(reason, privacy: .public)") }
    }

    private func sample() {
        sample(at: ProcessInfo.processInfo.systemUptime, point: NSEvent.mouseLocation,
               leftButtonDown: NSEvent.pressedMouseButtons & 1 != 0)
    }

    package func sample(at now: TimeInterval, point: NSPoint, leftButtonDown: Bool) {
        guard sampler != nil else { return }
        guard shouldSample() else { panelDidShow(); return }
        let sameSource: Bool
        switch source {
        case .finder: sameSource = finderIsFrontmost()
        case .browser(let pid): sameSource = browserPID() == pid
        case nil: sameSource = false
        }
        guard sameSource else {
            gate.finishSampling()
            stopSampler(reason: "drag source inactive")
            source = nil
            return
        }
        let state = gate.prepareSample(at: now, leftButtonDown: leftButtonDown)
        guard state == .active else {
            stopSampler(reason: state.rawValue)
            return
        }

        let changeCount = pasteboard.changeCount
        if gate.isFreshGeneration(changeCount) {
            if observedChangeCount != changeCount {
                observedChangeCount = changeCount
                nextTypeProbe = 0
                hasFileType = false
            }
            if !hasFileType, now >= nextTypeProbe {
                // The owner can publish types after clearing without a second change count.
                let firstProbe = nextTypeProbe == 0
                nextTypeProbe = now + 0.08
                hasFileType = supportsDeclaredTypes(pasteboard.types ?? [])
                if diagnosticsEnabled, firstProbe || hasFileType {
                    log.notice("Fresh drag generation \(changeCount, privacy: .public); supported declaration: \(self.hasFileType, privacy: .public)")
                }
            }
            if hasFileType { gate.noteFileGeneration(changeCount) }
        }

        let motion = ShakeSample(timestamp: now, x: point.x, y: point.y)
        if gate.mouseDragged(motion, changeCount: changeCount, hasFileType: hasFileType, leftButtonDown: leftButtonDown) {
            stopSampler(reason: "shake matched")
            let visible = onShake()
            if diagnosticsEnabled { log.notice("Shake requested Shelf panel; visible: \(visible, privacy: .public)") }
        }
    }
}
