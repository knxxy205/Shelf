import AppKit
import ShelfNative

try await ShelfNativeChecks.main()

struct ShelfNativeChecks {
    @MainActor
    static func main() async throws {
        // NSMenu dispatches target/action through NSApp, including in this CLI test host.
        _ = NSApplication.shared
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
        let copy = try require(store.beginOutbound(entryIDs: [valid.id]), "local upload snapshot")
        try check(store.externalDragOperations(for: copy.sessionID) == [.copy, .move], "copy-only upload targets and move destinations can negotiate local file drags")
        store.finishOutbound(sessionID: copy.sessionID, operation: .copy)
        try check(!store.entries.contains(where: { $0.id == valid.id }) && (try Data(contentsOf: validURL)) == png, "accepted local upload retires the card and preserves original bytes")
        _ = await withCheckedContinuation { continuation in
            store.stageDrop([validURL]) { continuation.resume(returning: $0) }
        }
        let restagedFeedback = store.dropFeedbackID
        let restaged = try require(store.entries.first(where: { $0.url == validURL }), "restaged PNG")
        let accepted = try require(store.beginOutbound(entryIDs: [restaged.id]), "accepted move snapshot")
        store.finishOutbound(sessionID: accepted.sessionID, operation: .move)
        try check(!store.entries.contains(where: { $0.id == restaged.id }), "accepted move retires only the PNG reference")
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
        try check(ignoredDrop.added == 0 && ignoredDrop.rejected == 1 && store.dropFeedbackID == restagedFeedback, "Clear All invalidates an older unresolved drop without replaying feedback")
        try check(store.entries.isEmpty && store.selectedEntryID == nil && !store.isUndoAvailable, "Clear All empties the shelf without Undo and stays empty after late completions")
        try check(Data(contentsOf: validURL) == png && files.fileExists(atPath: noPreviewURL.path), "original files are unchanged")
        store.hideDidOccur()
        print("PASS: immediate Clear All, outbound completion, and in-app trash with Undo preserve files")
        try await checkImageExport(store: store, original: validURL, directory: directory, png: png)
        try await checkPDFRows(store: store, original: validURL, directory: directory)
        try await BrowserChecks.run()
    }

    @MainActor
    private static func checkImageExport(store: ShelfStore, original: URL, directory: URL, png: Data) async throws {
        store.artifactBaseForValidation = directory.appendingPathComponent("export-artifacts")
        _ = await withCheckedContinuation { continuation in
            store.stageDrop([original]) { continuation.resume(returning: $0) }
        }
        let local = try require(store.entries.first, "local photo fixture")
        try await store.saveOwnedImage(local.id) { _, _ in
            throw CheckFailure.failed("Local originals must never offer Save Image As")
        }
        try check(store.stageBrowserDrop([.imageData(png, source: nil)]), "import export fixture")
        let deadline = ContinuousClock.now + .seconds(5)
        while !store.entries.contains(where: { $0.kind == .ownedImage }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let owned = try require(store.entries.first(where: { $0.kind == .ownedImage }), "owned photo fixture")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for photo in [local, owned] {
            let menu = store.itemMenu(for: photo)
            try check(menu.items.allSatisfy { $0.isSeparatorItem || $0.image != nil }, "photo menu commands have valid SF Symbols")
            try check(menu.item(withTitle: "Copy Image")?.isEnabled == true &&
                      (menu.item(withTitle: "Save Image As…") != nil) == (photo.kind == .ownedImage) &&
                      menu.item(withTitle: "Reveal in Finder") != nil, "contextual image commands match ownership")
            let didCopy = try await store.copyImage(photo.id, to: board)
            let bytes = try require(board.data(forType: .png), "clipboard PNG")
            let image = try require(NSBitmapImageRep(data: bytes), "readable PNG")
            try check(didCopy && image.pixelsWide == 48 && image.pixelsHigh == 32 && board.data(forType: .fileURL) == nil,
                      "both sources copy actual pixels at original size")
        }
        try check(store.entries.count == 2, "copy leaves both cards staged")
        print("PASS: local and imported Copy Image produce full-size PNG on an isolated pasteboard")
        let destination = directory.appendingPathComponent("saved.png")
        let previous = Data("existing destination".utf8)
        try previous.write(to: destination)
        try await store.saveOwnedImage(owned.id) { _, _ in nil }
        try check(Data(contentsOf: destination) == previous && store.entries.contains(owned), "cancel preserves file and card")
        do {
            try await store.saveOwnedImage(owned.id) { _, _ in directory.appendingPathComponent("missing/saved.png") }
            throw CheckFailure.failed("Expected export to report the missing directory")
        } catch is CocoaError {
            try check(store.entries.contains(owned), "a failed save keeps the imported card")
        }
        try await store.saveOwnedImage(owned.id) { name, ext in
            try check(name.hasSuffix(".png") && ext == "png", "suggest the imported format")
            store.clearAll()
            return destination
        }
        try check(Data(contentsOf: destination) == png && store.entries.isEmpty, "approved export retains bytes through Clear")
        try check(Data(contentsOf: original) == png, "export preserves the referenced original")
    }

    @MainActor
    private static func checkPDFRows(store: ShelfStore, original: URL, directory: URL) async throws {
        let url = directory.appendingPathComponent("pages.pdf")
        var rect = CGRect(x: 0, y: 0, width: 120, height: 180)
        let pdf = try require(CGContext(url as CFURL, mediaBox: &rect, nil), "create test PDF")
        for red in [CGFloat(1), 0] {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(red: red, green: 0, blue: 1 - red, alpha: 1)
            pdf.fill(rect)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let originalBytes = try Data(contentsOf: url)
        store.showDidOccur()
        _ = await withCheckedContinuation { continuation in
            store.stageDrop([original, url]) { continuation.resume(returning: $0) }
        }
        let doc = try require(store.entries.first(where: { $0.url == url }), "PDF entry")
        let row = ShelfDragSelection.row(doc.id)
        try check(row.entries(in: store) == [doc] && store.frontEntry?.url == original, "row drag targets a non-front PDF without selection")
        store.setVisibleImageRows([doc.id])
        try await waitForThumbnail(doc.id, in: store)
        let preview = try require(store.thumbnails[doc.id]?.cgImage(forProposedRect: nil, context: nil, hints: nil), "rendered page")
        let color = NSBitmapImageRep(cgImage: preview).colorAt(x: 8, y: 8)?.usingColorSpace(.deviceRGB)
        try check(preview.height == 96 && preview.width == 64 && (color?.redComponent ?? 0) > 0.9, "portrait red first page shown at list resolution")
        store.select(doc.id)
        try await waitForThumbnail(doc.id, in: store)
        try check(store.thumbnails[doc.id]?.size.height == 288, "PDF promotes to front resolution")
        let originalEntry = try require(store.entries.first(where: { $0.url == original }), "original photo entry")
        let menu = store.itemMenu(for: doc)
        store.select(originalEntry.id)
        try check(menu.items.first?.title == "Pin to Shelf" && menu.item(withTitle: "Copy Image") == nil, "PDF contextual commands")
        menu.performActionForItem(at: 0)
        let pinned = try require(store.entries.first(where: { $0.id == doc.id }), "menu target remains")
        try check(pinned.isKept && store.frontEntry?.isKept == false, "pin acts on clicked item despite selection change")
        let unpin = store.itemMenu(for: pinned)
        try check(unpin.items.first?.title == "Unpin from Shelf", "context menu tracks pin state")
        unpin.performActionForItem(at: 0)
        try check(store.entries.first(where: { $0.id == doc.id })?.isKept == false, "unpin via native menu")
        menu.performActionForItem(at: 0)
        store.select(doc.id)
        let drag = try require(store.beginOutbound(entryIDs: row.entries(in: store).map(\.id)), "kept row drag")
        try check(store.externalDragOperations(for: drag.sessionID) == .copy, "kept row is copy-only")
        store.finishOutbound(sessionID: drag.sessionID, operation: .copy)
        try check(store.frontEntry?.isKept == true && store.entries.count == 2, "kept PDF survives successful drag")
        let remove = try require(unpin.items.firstIndex(where: { $0.title == "Remove from Shelf" }), "remove command")
        store.select(originalEntry.id)
        unpin.performActionForItem(at: remove)
        try check(store.entries == [originalEntry], "remove only the clicked row")
        menu.performActionForItem(at: 0)
        try check(store.entries == [originalEntry], "stale menu cannot pin a replacement")
        store.undo()
        try check(store.entries.first(where: { $0.id == doc.id })?.isKept == true, "menu removal Undo restores pin")
        store.showFilePreviews = false
        try check(store.thumbnails.isEmpty, "preview switch drops PDF cache")
        store.clearAll()
        store.hideDidOccur()
        try check(row.entries(in: store).isEmpty && (try Data(contentsOf: url)) == originalBytes, "stale row cannot send another item and PDF unchanged")
        print("PASS: first-page PDF rendering, row targeting, resolution, keep and file integrity")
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
