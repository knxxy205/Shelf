import AppKit
import OSLog

/// The named board is a diagnostic hint, while the destination owns the actual drop.
@MainActor
final class BrowserDragDiagnostics {
    private static let log = Logger(subsystem: "app.shelf.mac", category: "browser-drag-qa")
    static var isEnabled: Bool {
        Bundle.main.bundleIdentifier?.hasPrefix("app.shelf.qa.") == true
            && ProcessInfo.processInfo.environment["SHELF_BROWSER_DRAG_DIAGNOSTICS"] == "1"
    }

    private let pasteboard: NSPasteboard
    private var browserPID: pid_t?
    private var timer: Timer?
    private var deadline: TimeInterval = 0
    private var nextCheckpoint: TimeInterval = 0
    private var lastDeclaration: String?

    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    func observe(_ event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        if event.type == .mouseMoved {
            guard timer == nil, now >= nextCheckpoint else { return }
            nextCheckpoint = now + 0.10
        }
        guard let app = BrowserDragSource.shared.activeBrowser() else {
            stop()
            return
        }
        if browserPID != app.processIdentifier {
            stop()
            browserPID = app.processIdentifier
            Self.log.notice("Foreground QA browser: \(app.bundleIdentifier ?? "", privacy: .public), PID \(app.processIdentifier, privacy: .public)")
        }
        switch event.type {
        case .mouseMoved:
            record(label: "idle")
        case .leftMouseDown, .leftMouseDragged:
            guard timer == nil else { return }
            record(label: event.type == .leftMouseDown ? "down" : "dragged", force: true)
            deadline = now + 8
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .leftMouseUp:
            if timer != nil { record(label: "up", force: true) }
            stop()
        default:
            break
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        browserPID = nil
        lastDeclaration = nil
    }

    private func sample() {
        guard ProcessInfo.processInfo.systemUptime < deadline,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == browserPID else { stop(); return }
        record(label: "tracking")
    }

    private func record(label: String, force: Bool = false) {
        let snapshot = "generation \(pasteboard.changeCount), types \(Self.typeNames(pasteboard)), button \(NSEvent.pressedMouseButtons & 1 != 0)"
        guard force || snapshot != lastDeclaration else { return }
        lastDeclaration = snapshot
        Self.log.notice("Named drag board \(label, privacy: .public): \(snapshot, privacy: .public)")
    }

    static func recordDestination(_ sender: any NSDraggingInfo, label: String) {
        guard isEnabled else { return }
        let board = sender.draggingPasteboard
        log.notice("Destination \(label, privacy: .public): sequence \(sender.draggingSequenceNumber, privacy: .public), operations \(sender.draggingSourceOperationMask.rawValue, privacy: .public), uses named drag board \(board.name == .drag, privacy: .public), types \(typeNames(board), privacy: .public)")
    }

    private static func typeNames(_ board: NSPasteboard) -> String {
        (board.types ?? []).prefix(24).map { type in
            let name = type.rawValue
            // Keep arbitrary provider strings out of logs. Known UTI/MIME
            // declarations can be distinguished without reading their data.
            guard name.utf8.count <= 100,
                  name.range(of: #"^[A-Za-z0-9._+-]+(?:/[A-Za-z0-9._+-]+)?$"#, options: .regularExpression) != nil else { return "<other>" }
            return name
        }.joined(separator: ", ")
    }
}
