import AppKit
import ShelfNative

@MainActor
enum BrowserShakeChecks {
    private enum Failure: Error { case failed(String) }
    private static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure.failed(message) }
    }

    static func run() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for type in [NSPasteboard.PasteboardType.URL, .init("WebURLsWithTitlesPboardType"), .init("public.jpeg"), .tiff] {
            var summons = 0
            var browser: pid_t? = 123
            let monitor = ShakeMonitor(pasteboard: board, finderIsFrontmost: { false }, browserPID: { browser }) {
                summons += 1
                return true
            }
            defer { monitor.stop() }
            let start = ProcessInfo.processInfo.systemUptime - 0.9
            func event(_ type: CGEventType, at delay: Double) throws -> NSEvent {
                guard let cg = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left) else { throw Failure.failed("event allocation") }
                cg.timestamp = UInt64((start + delay) * 1e9)
                guard let event = NSEvent(cgEvent: cg) else { throw Failure.failed("native event") }
                return event
            }
            func publish(_ types: [NSPasteboard.PasteboardType]) {
                board.declareTypes(types, owner: nil)
            }
            func motion(at delay: Double, pressed: Bool = true) {
                for (index, x) in [0.0, 40, 0, 40].enumerated() {
                    monitor.sample(at: start + delay + Double(index) * 0.12,
                                   point: NSPoint(x: x, y: 10), leftButtonDown: pressed)
                }
            }
            publish([type])
            try monitor.handleGlobalEvent(event(.leftMouseDown, at: 0))
            motion(at: 0.01)
            try check(summons == 0, "stale browser declaration rejected")
            publish([.string, .html])
            motion(at: 0.4)
            try check(summons == 0, "fresh plain text and HTML alone rejected")
            publish([type])
            motion(at: 0.8)
            motion(at: 1.2)
            try check(summons == 1, "fresh URL/raster summons exactly once")
            try monitor.handleGlobalEvent(event(.leftMouseUp, at: 0.89))

            // Switching browser process cannot reuse a previous generation.
            browser = 456
            try monitor.handleGlobalEvent(event(.leftMouseDown, at: 0.89))
            motion(at: 1.6)
            try check(summons == 1, "process switch discards the previous baseline")
            publish([type])
            motion(at: 2.0, pressed: false)
            try check(summons == 1, "browser declaration without held button or recent drag cannot summon")
            browser = nil
            motion(at: 2.5)
            try check(summons == 1, "focus loss stops browser sampling")
        }
        print("PASS: browser URL/raster shake, stale/text rejection, per-process baseline, liveness and one summon")
    }
}
