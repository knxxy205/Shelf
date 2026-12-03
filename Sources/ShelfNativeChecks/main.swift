import AppKit
import ShelfNative

try await ShelfNativeChecks.main()

struct ShelfNativeChecks {
    @MainActor
    static func main() async throws {
        try PinterestChecks.run()
        try await PinterestDownloadChecks.run()
        try checkFinderDragRouting()
        try BrowserShakeChecks.run()
        try await UpdateChecks.run()
        try checkLaunchAtLogin()
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "shelf-native-checks-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }

        let validURL = directory.appending(path: "preview.png")
        let noPreviewURL = directory.appending(path: "invalid.png")
        let png = try fixturePNG()
        try png.write(to: validURL)
        try Data().write(to: noPreviewURL)

        let suite = "app.shelf.checks.\(UUID())"
        let defaults = try require(UserDefaults(suiteName: suite), "isolated preferences")
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("liquidGlass", forKey: "Shelf.theme")
        defaults.set(Data("{}".utf8), forKey: "Shelf.shortcut")
        let store = ShelfStore(defaults: defaults, systemTheme: .light)
        try check(store.appearancePreference == .dark && store.theme == .dark && defaults.string(forKey: "Shelf.theme") == "dark", "old Glass preference migrates to explicit Dark")
        try check(store.shortcut == .standard, "invalid shortcut falls back to Option–S")
        store.onShortcutReplacement = { _ in false }
        try check(!store.replaceShortcut(with: .standard) && defaults.data(forKey: "Shelf.shortcut") == Data("{}".utf8), "a failed shortcut registration leaves saved settings intact")
        store.onShortcutReplacement = { _ in true }
        try check(store.replaceShortcut(with: .standard) && ShelfShortcut.restore(from: defaults.data(forKey: "Shelf.shortcut")) == .standard, "successful shortcut registration persists the binding")
        print("PASS: theme migration and transactional shortcut preferences")
        store.showDidOccur()
        let drop = await withCheckedContinuation { continuation in
            store.stageDrop([noPreviewURL, validURL, directory, directory.appending(path: "missing.png")]) {
                continuation.resume(returning: $0)
            }
        }
        try check(drop.added == 3 && drop.rejected == 1, "files and folder staged, missing file rejected")
        let acceptedFeedback = try require(store.dropFeedbackID, "a successful visible drop is acknowledged")
        let duplicate = await withCheckedContinuation { continuation in
            store.stageDrop([validURL]) { continuation.resume(returning: $0) }
        }
        try check(duplicate.duplicates == 1 && store.dropFeedbackID == acceptedFeedback, "a duplicate does not replay the drop pulse")
        let valid = try require(store.entries.first(where: { $0.url == validURL }), "PNG entry exists")
        let invalid = try require(store.entries.first(where: { $0.url == noPreviewURL }), "non-previewable entry exists")
        try await waitForThumbnailAttempt(invalid.id, in: store)
        store.select(valid.id)
        try checkAppearance(store: store, defaults: defaults)
        try await waitForThumbnail(valid.id, in: store)
        print("PASS: Quick Look callback completed after a failed preview and returned a real PNG thumbnail")

        store.hideDidOccur()
        try check(store.thumbnails.isEmpty, "hidden panel releases preview images")
        store.showDidOccur()
        store.hideDidOccur()
        store.showDidOccur()
        try await waitForThumbnail(valid.id, in: store)
        print("PASS: hide, cancel and immediate show can regenerate thumbnails")

        store.select(valid.id)
        let groupItems = ShelfDragSelection.dragItems(for: ShelfDragSelection.all.entries(in: store))
        let singleItems = ShelfDragSelection.dragItems(for: ShelfDragSelection.front.entries(in: store))
        try check(groupItems.compactMap { $0.item as? URL } == store.entries.map(\.url), "deck drag carries all original URLs")
        try check(groupItems.compactMap { $0.imageComponents?.first?.contents }.count == 1, "deck drag assigns one visible preview")
        try check(singleItems.compactMap { $0.item as? URL } == [validURL], "footer drag carries just the selected file")
        store.showFilePreviews = false
        try check(store.thumbnails.isEmpty, "turning thumbnails off drops cached previews")
        store.showFilePreviews = true
        try await waitForThumbnail(valid.id, in: store)
        print("PASS: separate center and footer payloads, single group preview, and thumbnail preference")
        let cancelled = try require(store.beginOutbound(entryIDs: [valid.id]), "cancelled outbound snapshot")
        store.finishOutbound(sessionID: cancelled.sessionID, operation: [])
        try check(store.entries.contains(where: { $0.id == valid.id }), "cancel preserves the PNG")
        let copy = try require(store.beginOutbound(entryIDs: [valid.id]), "unsupported copy snapshot")
        store.finishOutbound(sessionID: copy.sessionID, operation: .copy)
        try check(store.entries.contains(where: { $0.id == valid.id }), "a copy acknowledgement does not retire a cut")
        let accepted = try require(store.beginOutbound(entryIDs: [valid.id]), "accepted move snapshot")
        store.finishOutbound(sessionID: accepted.sessionID, operation: .move)
        try check(!store.entries.contains(where: { $0.id == valid.id }), "accepted move retires only the PNG reference")
        let discardIDs = store.entries.map(\.id)
        let unrelated = try require(store.beginOutbound(entryIDs: discardIDs), "unrelated local session")
        store.finishOutbound(sessionID: unrelated.sessionID, operation: .generic)
        try check(store.entries.map(\.id) == discardIDs, "local operation without a trash drop preserves references")
        let discard = try require(store.beginOutbound(entryIDs: discardIDs), "trash session snapshot")
        try check(store.acceptDiscardDrop(sessionID: discard.sessionID), "in-app trash accepted the session")
        try check(store.entries.map(\.id) == discardIDs, "trash waits for drag completion")
        store.finishOutbound(sessionID: discard.sessionID, operation: .generic)
        try check(store.entries.isEmpty && store.isUndoAvailable, "trash removes the whole dragged group")
        store.undo()
        try check(store.entries.map(\.id) == discardIDs, "trash Undo restores the original order")
        let lateTrash = try require(store.beginOutbound(entryIDs: [discardIDs[1]]), "pending trash session")
        try check(store.acceptDiscardDrop(sessionID: lateTrash.sessionID), "mark pending trash")
        store.remove(discardIDs[0])
        try check(store.isUndoAvailable, "single-item removal has Undo")
        let ignoredDrop = await withCheckedContinuation { continuation in
            store.stageDrop([validURL]) { continuation.resume(returning: $0) }
            store.clearAll()
            store.finishOutbound(sessionID: lateTrash.sessionID, operation: .generic)
            store.undo()
        }
        try check(ignoredDrop.added == 0 && ignoredDrop.rejected == 1 && store.dropFeedbackID == acceptedFeedback, "Clear All invalidates an older unresolved drop without replaying feedback")
        try check(store.entries.isEmpty && store.selectedEntryID == nil && !store.isUndoAvailable, "Clear All empties the shelf without Undo and stays empty after late completions")
        try check(Data(contentsOf: validURL) == png && files.fileExists(atPath: noPreviewURL.path), "original files are unchanged")
        store.hideDidOccur()
        print("PASS: immediate Clear All, outbound completion, and in-app trash with Undo preserve files")
        try await BrowserChecks.run()
    }

    @MainActor
    private static func checkAppearance(store: ShelfStore, defaults: UserDefaults) throws {
        let key = "Shelf.theme"
        let entries = store.entries
        let selected = store.selectedEntryID
        store.appearancePreference = .system
        try check(store.theme == .light && defaults.string(forKey: key) == "system", "System resolves to the current light theme")
        store.updateSystemTheme(.dark)
        try check(store.theme == .dark && defaults.string(forKey: key) == "system", "System follows Dark without changing the saved preference")
        store.updateSystemTheme(.light)
        try check(store.theme == .light && store.entries == entries && store.selectedEntryID == selected, "live appearance preserves the deck and selection")
        try check(ShelfStore(defaults: defaults, systemTheme: .dark).theme == .dark, "relaunch resolves saved System using the new system appearance")

        store.appearancePreference = .light
        store.updateSystemTheme(.dark)
        try check(store.theme == .light && defaults.string(forKey: key) == "light", "explicit Light stays pinned")
        store.appearancePreference = .dark
        store.updateSystemTheme(.light)
        try check(store.theme == .dark && defaults.string(forKey: key) == "dark", "explicit Dark stays pinned")

        let suite = "app.shelf.appearance-checks.\(UUID())"
        let migration = try require(UserDefaults(suiteName: suite), "isolated migration preferences")
        defer { migration.removePersistentDomain(forName: suite) }
        for value in [nil, "macOS", "unknown"] as [String?] {
            migration.set(value, forKey: key)
            let restored = ShelfStore(defaults: migration, systemTheme: .dark)
            try check(restored.appearancePreference == .system && restored.theme == .dark, "missing, legacy macOS, and invalid settings resolve to System")
        }
        migration.set("light", forKey: key)
        try check(ShelfStore(defaults: migration, systemTheme: .dark).theme == .light, "saved Light survives migration")
        migration.set("dark", forKey: key)
        try check(ShelfStore(defaults: migration, systemTheme: .light).theme == .dark, "saved Dark survives migration")
        print("PASS: System appearance migration, live palette, pinned overrides, persistence, and deck stability")
    }

    @MainActor
    private static func checkLaunchAtLogin() throws {
        let service = FakeLoginService()
        let setting = LaunchAtLoginSettings(service: service)
        setting.refresh()
        try check(!setting.isEnabled && service.registerCount == 0 && service.unregisterCount == 0,
                  "only an explicit user action can register a login item")

        setting.setEnabled(true)
        setting.setEnabled(true)
        try check(setting.isEnabled && service.registerCount == 1, "enable uses system status and avoids duplicate registration")
        service.status = .requiresApproval
        setting.refresh()
        try check(!setting.isEnabled && setting.status == .requiresApproval, "approval revoked externally is not an enabled login item")
        setting.setEnabled(false)
        try check(setting.status == .notRegistered && service.unregisterCount == 1, "pending approval can be removed")

        service.registrationResult = .requiresApproval
        setting.setEnabled(true)
        try check(!setting.isEnabled && setting.status == .requiresApproval && setting.errorMessage == nil,
                  "registration awaiting approval is not yet eligible to launch")
        service.status = .enabled
        setting.refresh()
        try check(setting.isEnabled, "an external approval updates the enabled state")
        service.shouldFail = true
        setting.setEnabled(false)
        try check(setting.isEnabled && setting.errorMessage != nil, "failed removal does not falsely show off")
        service.shouldFail = false
        setting.setEnabled(false)
        try check(!setting.isEnabled && setting.status == .notRegistered && setting.errorMessage == nil,
                  "successful removal clears the earlier error and shows off")
        service.shouldFail = true
        setting.setEnabled(true)
        try check(!setting.isEnabled && setting.errorMessage != nil, "failed registration does not falsely show enabled")
        service.shouldFail = false
        service.registrationResult = .notRegistered
        setting.setEnabled(true)
        try check(!setting.isEnabled && setting.errorMessage != nil, "registration without a confirmed status is not success")

        service.status = .notFound
        service.registrationResult = .enabled
        setting.refresh()
        try check(!setting.isEnabled && setting.status == .notFound, "a fresh, not-yet-discovered bundle starts off")
        setting.setEnabled(true)
        try check(setting.isEnabled, "not found does not prevent an explicit attempt to register a fresh bundle")

        let attempts = service.registerCount
        service.status = .unknown
        setting.refresh()
        setting.setEnabled(true)
        try check(!setting.isEnabled && setting.status == .unknown && service.registerCount == attempts,
                  "an unknown system state does not trigger registration")
        print("PASS: Launch at Login opt-in, system status, approval, and error handling")
    }

    @MainActor
    private final class FakeLoginService: LaunchAtLoginService {
        var status = LaunchAtLoginStatus.notRegistered
        var registrationResult = LaunchAtLoginStatus.enabled
        var shouldFail = false
        private(set) var registerCount = 0
        private(set) var unregisterCount = 0

        func register() throws {
            registerCount += 1
            if shouldFail { throw CheckFailure.failed("register") }
            status = registrationResult
        }

        func unregister() throws {
            unregisterCount += 1
            if shouldFail { throw CheckFailure.failed("unregister") }
            status = .notRegistered
        }

        func openLoginItems() {}
    }

    private enum CheckFailure: Error {
        case failed(String)
    }

    @MainActor
    private static func checkFinderDragRouting() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = NSURL(fileURLWithPath: "/tmp/shelf-routing-fixture")
        let recipient = try require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
                                    "running non-Finder GUI process for the event recipient")
        for pressed in [true, false] {
            for attempt in 0..<10 {
                var summons = 0
                var finderActive = false
                let monitor = ShakeMonitor(pasteboard: board, finderIsFrontmost: { finderActive }, browserPID: { nil }) {
                    summons += 1
                    return true
                }
                let start = ProcessInfo.processInfo.systemUptime - 0.8
                func event(_ type: CGEventType, after delay: Double) throws -> NSEvent {
                    let cg = try require(CGEvent(mouseEventSource: nil, mouseType: type,
                                                 mouseCursorPosition: .zero, mouseButton: .left), "mouse event")
                    cg.timestamp = UInt64((start + delay) * 1e9)
                    cg.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(recipient.processIdentifier))
                    return try require(NSEvent(cgEvent: cg), "native mouse event")
                }
                func motion(after delay: Double) {
                    for (index, x) in [0.0, 24, 0, 24].enumerated() {
                        monitor.sample(at: start + delay + Double(index) * 0.25,
                                       point: NSPoint(x: x, y: 10), leftButtonDown: pressed)
                    }
                }
                monitor.handleGlobalEvent(try event(.leftMouseDown, after: 0))
                board.clearContents()
                try check(board.writeObjects([file]), "write fixture URL")
                motion(after: 0.01)
                try check(summons == 0, "a non-Finder gesture is ignored")
                finderActive = true
                monitor.handleGlobalEvent(try event(.mouseMoved, after: 0.05))
                monitor.handleGlobalEvent(try event(attempt.isMultiple(of: 2) ? .leftMouseDown : .leftMouseDragged, after: 0.1))
                motion(after: 0.11)
                try check(summons == 0, "stale file generation does not qualify the new gesture")
                board.clearContents()
                try check(board.writeObjects([file]), "publish new drag generation")
                motion(after: 1.0)
                motion(after: 2.0)
                try check(summons == 1, "a Finder drag routed elsewhere opens once for button state \(pressed)")
                monitor.handleGlobalEvent(try event(.leftMouseUp, after: 0.79))
            }
        }
        print("PASS: 20 native Finder routing replays with a non-Finder event recipient, slow reversals and both button states")
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw CheckFailure.failed(message) }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw CheckFailure.failed(message) }
        return value
    }

    private static func fixturePNG() throws -> Data {
        let context = try require(CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "PNG context")
        context.setFillColor(red: 0.15, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 48, height: 32))
        let image = try require(context.makeImage(), "PNG image")
        return try require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), "PNG bytes")
    }

    @MainActor
    private static func waitForThumbnailAttempt(_ id: UUID, in store: ShelfStore) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while ContinuousClock.now < deadline {
            if store.attemptedThumbnails.contains(id) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CheckFailure.failed("Quick Look did not complete the invalid thumbnail request")
    }

    @MainActor
    private static func waitForThumbnail(_ id: UUID, in store: ShelfStore) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while clock.now < deadline {
            if let thumbnail = store.thumbnails[id], thumbnail.isValid { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CheckFailure.failed("Quick Look thumbnail did not arrive before the deadline")
    }
}
