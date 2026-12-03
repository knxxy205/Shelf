import AppKit
import ShelfCore
import ShelfNative
import UniformTypeIdentifiers

@MainActor
enum BrowserChecks {
    private struct Failure: Error { let message: String }
    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message: message) }
    }
    private static func eventually(line: Int = #line, _ condition: @escaping @MainActor () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < end {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message: "Browser lifecycle did not reach expected state at test line \(line)")
    }
    private static func makePNG(width: Int, height: Int) throws -> Data {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure(message: "raster fixture context") }
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw Failure(message: "raster fixture PNG") }
        return data
    }
    static func run() async throws {
        let png = try makePNG(width: 768, height: 512)
        _ = NSApplication.shared
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("shelf-browser-checks-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let suite = "app.shelf.browser-checks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "Shelf.onboardingCompleted")
        defaults.set(false, forKey: "Shelf.hotkeyEnabled")
        defaults.set(false, forKey: "Shelf.shakeEnabled")
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShelfStore(defaults: defaults)
        store.artifactBaseForValidation = directory.appendingPathComponent("store", isDirectory: true)
        store.cleanOrphansForValidation = false
        FixtureProtocol.configure(png)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        store.downloadConfigurationForValidation = configuration
        defer { store.shutdown() }
        var changes = 0
        store.onUpdateReadinessChange = { changes += 1 }
        try check(store.canInstallUpdate, "empty store starts safe")
        store.setDropTargeted(true)
        try check(!store.canInstallUpdate, "hover prevents restart")
        store.setDropTargeted(false)
        store.acceptsNewWork = false
        try check(!store.stageDrop([directory]) && !store.stageBrowserDrop([.link(URL(string: "https://example.com")!)]), "restart freeze rejects local and browser work")
        store.acceptsNewWork = true

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("https://example.com/gallery?q=1#photo", forType: .URL)
        item.setData(png, forType: .png)
        board.writeObjects([item])
        let payloads = BrowserDropPayload.read(board)
        try check(payloads.count == 1, "image plus companion URL is one item")
        if case .pasteboardImage = payloads[0] {} else { throw Failure(message: "encoded image must outrank companion link") }
        let remote = URL(string: "https://EXAMPLE.com/path?q=1#photo")!
        try check(ShelfLedger.validWebURL(remote)?.absoluteString == "https://example.com/path?q=1#photo", "conservative link normalization keeps query and fragment")
        try check(ShelfLedger.validWebURL(URL(string: "https://user:password@example.com/")!) == nil, "credential-bearing URL rejected")
        try check(BrowserDropPayload.isDirectImage(URL(string: "https://images.unsplash.com/photo-123?w=1200")!), "documented Unsplash direct image recognized")
        try check(!BrowserDropPayload.isDirectImage(URL(string: "https://unsplash.com/photos/123")!), "page URL stays a link")
        let htmlBoard = NSPasteboard.withUniqueName()
        defer { htmlBoard.releaseGlobally() }
        let photo = NSPasteboardItem()
        photo.setString("https://example.com/gallery", forType: .URL)
        photo.setString("<a href='https://example.com/gallery'><img src='https://fixture.invalid/image.png?w=100&amp;h=100'></a>", forType: .html)
        htmlBoard.writeObjects([photo])
        let linkedPhoto = BrowserDropPayload.read(htmlBoard)
        guard linkedPhoto.count == 1, case let .directImage(photoURL) = linkedPhoto[0] else { throw Failure(message: "linked browser photo must choose img source instead of page URL") }
        try check(photoURL.absoluteString == "https://fixture.invalid/image.png?w=100&h=100", "HTML entities decoded without changing image URL")
        try check(store.stageBrowserDrop(linkedPhoto), "HTML photo admitted to bounded downloader")
        try await eventually { store.entries.count == 1 && !store.hasPendingImports }
        try check(store.entries[0].kind == .ownedImage, "HTML photo becomes a real downloaded raster")
        store.clearAll()
        try await eventually { store.canInstallUpdate }
        htmlBoard.clearContents()
        let unsafe = NSPasteboardItem()
        unsafe.setString("https://example.com/gallery", forType: .URL)
        unsafe.setString("<!DOCTYPE x [<!ENTITY xx SYSTEM 'file:///etc/passwd'>]><img src='&xx;'>", forType: .html)
        htmlBoard.writeObjects([unsafe])
        if case .link = BrowserDropPayload.read(htmlBoard).first {} else { throw Failure(message: "entity-bearing HTML must fall back to ordinary link") }

        try check(store.stageBrowserDrop(payloads + [.link(remote)]), "browser representations admitted")
        try await eventually { store.entries.count == 2 }
        try check(store.entries.map(\.kind) == [.ownedImage, .webLink], "faster link does not overtake image reservation")
        let image = store.entries[0]
        let ownedURL = image.url
        try check(fm.fileExists(atPath: ownedURL.path), "real raster file owned by Shelf")
        try check(store.stageBrowserDrop([.imageData(png, source: nil)]), "duplicate image may be validated")
        try await eventually { store.statusMessage == "Already on Shelf." }
        try check(store.entries.count == 2, "streaming image digest deduplicates separate temporary files")
        let link = store.entries[1]
        let outbound = store.beginOutbound(entryIDs: store.entries.map(\.id))!
        try check(!store.canInstallUpdate, "outbound transition participates in readiness")
        store.finishOutbound(sessionID: outbound.sessionID, operation: .move)
        try check(store.entries.count == 2, "mixed session cannot retire cards even on unexpected move callback")
        store.remove(image.id)
        try check(fm.fileExists(atPath: ownedURL.path), "Undo owns the image lease")
        store.undo()
        try check(store.entries.first?.id == image.id, "Undo restores image ordering")
        store.select(image.id)
        store.showDidOccur()
        try await eventually { store.thumbnails[image.id] != nil }
        let preview = store.thumbnails[image.id]!
        try check(preview.size.width <= 288 && preview.size.height <= 288, "owned preview downsampled to 288 pixels")
        let drag = store.beginOutbound(entryIDs: [link.id])!
        // Verify real one-item URL + .webloc representation through AppKit.
        // Export helper is exercised separately below, since the store keeps it private.
        store.finishOutbound(sessionID: drag.sessionID, operation: .copy)
        try check(!store.entries.contains(where: { $0.id == link.id }) && store.entries.contains(where: { $0.id == image.id }), "accepted link copy removes only its card")
        let ownedOutbound = store.beginOutbound(entryIDs: [image.id])!
        store.clearAll()
        store.hideDidOccur()
        try check(fm.fileExists(atPath: ownedURL.path), "outbound session owns raster after Clear")
        store.finishOutbound(sessionID: ownedOutbound.sessionID, operation: .copy)
        try await eventually { !fm.fileExists(atPath: ownedURL.path) && store.canInstallUpdate }
        try check(changes > 10, "readiness notifications include non-entry transitions")

        let disk = try OwnedArtifactStore(base: directory.appendingPathComponent("storage"), cleanOrphans: false)
        var artifact: OwnedArtifact? = try disk.importData(png)
        let fixture = artifact!.url
        var duplicateArtifact: OwnedArtifact? = try disk.importData(png)
        try check(artifact!.digest == duplicateArtifact!.digest, "stable digest from disk stream")
        var writer: LinkPasteboardWriter? = LinkPasteboardWriter(url: remote, artifact: try disk.webLocation(remote))
        let export = writer!.artifact.url
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: export), format: nil) as! [String: String]
        try check(info["URL"] == remote.absoluteString, "webloc contains actual original URL")
        try check(writer!.writableTypes(for: board).contains(.URL) && !writer!.writableTypes(for: board).contains(.fileURL), "link exports URL and file promise without exposing temporary cache URL")
        let delivered = directory.appendingPathComponent("delivered.webloc")
        let deliveryError: (any Error)? = await withCheckedContinuation { continuation in
            writer!.delegate!.filePromiseProvider(writer!, writePromiseTo: delivered) { continuation.resume(returning: $0) }
        }
        try check(deliveryError == nil && Data(contentsOf: delivered) == Data(contentsOf: export), "promise fulfillment copies actual webloc to requested destination")
        writer = nil
        try await eventually { !fm.fileExists(atPath: export.path) }
        artifact = nil
        duplicateArtifact = nil
        try await eventually { !fm.fileExists(atPath: fixture.path) && !disk.hasLeases }
        let quarantine = try disk.quarantine()
        let source = quarantine.appendingPathComponent("coordinated.png")
        try png.write(to: source)
        var copied: OwnedArtifact? = try disk.importImage(at: source, containedIn: quarantine)
        let copiedURL = copied!.url
        try fm.removeItem(at: source)
        try check(try Data(contentsOf: copiedURL) == png, "promise copied before coordinated source disappears")
        copied = nil
        try await eventually { !fm.fileExists(atPath: copiedURL.path) && !disk.hasLeases }
        let outside = directory.appendingPathComponent("outside.png")
        try png.write(to: outside)
        let symlink = quarantine.appendingPathComponent("escape.png")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: outside)
        do { _ = try disk.importImage(at: symlink, containedIn: quarantine); throw Failure(message: "symlink accepted") }
        catch is OwnedArtifactStore.Failure {}
        try check(try Data(contentsOf: outside) == png, "unsafe promised source never modified")
        let tooWide = try makePNG(width: 16_385, height: 1)
        do { _ = try disk.importData(tooWide); throw Failure(message: "oversized dimensions accepted") }
        catch is OwnedArtifactStore.Failure {}
        do { _ = try disk.importData(Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)); throw Failure(message: "SVG accepted as raster") }
        catch is OwnedArtifactStore.Failure {}
        let download = UUID()
        let beforeDownload = disk.availableBytes()
        disk.trackDownload(download, bytes: OwnedArtifactStore.imageLimit)
        try check(disk.hasLeases && disk.availableBytes() == beforeDownload - OwnedArtifactStore.imageLimit,
                  "external URLSession temporary bytes participate in owned disk budget and readiness")
        try check(disk.availableBytes(excludingDownload: download) == beforeDownload, "progress admission excludes only its own already-counted temporary bytes")
        disk.endDownload(download)
        let sparse = disk.root.appendingPathComponent("budget-fixture")
        fm.createFile(atPath: sparse.path, contents: nil)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: UInt64(OwnedArtifactStore.diskLimit))
        try handle.close()
        do { _ = try disk.webLocation(remote); throw Failure(message: "owned disk budget exceeded") }
        catch is OwnedArtifactStore.Failure {}
        try fm.removeItem(at: sparse)
        let other = try OwnedArtifactStore(base: directory.appendingPathComponent("storage"), cleanOrphans: false)
        try check(fm.fileExists(atPath: disk.root.path) && fm.fileExists(atPath: other.root.path) && disk.root != other.root, "isolated storage instances keep distinct session directories")
        let cancelled = store.stageBrowserDrop([.imageData(png, source: nil)])
        store.clearAll()
        try check(cancelled, "cancellable import admitted")
        try await eventually { store.canInstallUpdate }
        try check(store.entries.isEmpty, "late encoded import cannot resurrect cleared deck")
        print("PASS: browser selection, ordered reservations, dedupe, link export, owned disk/Undo/thumbnail leases, freeze, and stale import cancellation")

        board.clearContents()
        let promiser = ImagePromiser(data: png, name: "native-declaration.png")
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: promiser)
        try check(board.writeObjects([provider]), "real NSFilePromiseProvider declaration written")
        let promised = BrowserDropPayload.read(board)
        try check(promised.count == 1, "native promise declaration produces one payload")
        if case .promise = promised[0] {} else { throw Failure(message: "native promise declaration must outrank file/image alternatives") }
        withExtendedLifetime(provider) {}
        withExtendedLifetime(promiser) {}
        try await checkCapacity(store: store, directory: directory)
        try await checkDownloads(store: store)
        try await checkPromises(store: store, png: png)
        try await checkPause(store: store, defaults: defaults)
    }

    private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
        private static let stateLock = NSLock()
        nonisolated(unsafe) private static var png = Data()
        nonisolated(unsafe) private static var stopped = 0
        private let lock = NSLock()
        private var cancelled = false
        static func configure(_ data: Data) { stateLock.lock(); png = data; stopped = 0; stateLock.unlock() }
        static var cancellationCount: Int { stateLock.lock(); defer { stateLock.unlock() }; return stopped }
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let delay = request.url?.path == "/slow.png" ? 2.0 : 0.01
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
                lock.lock(); let wasCancelled = cancelled; lock.unlock()
                guard !wasCancelled, let url = request.url else { return }
                Self.stateLock.lock(); let bytes = Self.png; Self.stateLock.unlock()
                let mime = url.path == "/wrong.png" ? "text/html" : "image/png"
                let length = url.path == "/oversized.png" ? Int(OwnedArtifactStore.imageLimit + 1) : bytes.count
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime, "Content-Length": String(length)])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: bytes)
                client?.urlProtocolDidFinishLoading(self)
            }
        }
        override func stopLoading() {
            lock.lock(); cancelled = true; lock.unlock()
            Self.stateLock.lock(); Self.stopped += 1; Self.stateLock.unlock()
        }
    }

    private static func checkDownloads(store: ShelfStore) async throws {
        _ = store.stageBrowserDrop([.directImage(URL(string: "https://fixture.invalid/image.png")!)])
        try await eventually { store.entries.count == 1 }
        let file = store.entries[0].url
        try check(FileManager.default.fileExists(atPath: file.path), "URLSession download committed real disk raster")
        store.clearAll()
        try await eventually { store.canInstallUpdate }
        for path in ["wrong.png", "oversized.png"] {
            _ = store.stageBrowserDrop([.directImage(URL(string: "https://fixture.invalid/\(path)")!)])
            try await eventually { store.canInstallUpdate }
            try check(store.entries.isEmpty && store.statusMessage != nil, "download rejects MIME or declared byte limit")
        }
        let before = FixtureProtocol.cancellationCount
        _ = store.stageBrowserDrop((0..<5).map { _ in .directImage(URL(string: "https://fixture.invalid/slow.png")!) })
        try check(store.statusMessage?.contains("rejected") == true, "fifth browser import rejected before download")
        try check(store.entries.isEmpty && store.hasPendingImports, "pending-only deck exposes observable cancellation state")
        // Let the first task create its disk-backed URLSession producer, then clear.
        try await Task.sleep(for: .milliseconds(80))
        store.clearAll()
        try await eventually { store.canInstallUpdate }
        try check(store.entries.isEmpty && FixtureProtocol.cancellationCount > before, "Clear cancels URLSession and rejects late producer completion")
        print("PASS: disk-backed URLSession download, MIME/declared-size rejection, four-job admission, and producer cancellation via isolated URLProtocol fixture")
    }

    private static func checkCapacity(store: ShelfStore, directory: URL) async throws {
        let urls = (0..<50).map { directory.appendingPathComponent("local-\($0)") }
        for url in urls { try Data([1]).write(to: url) }
        _ = await withCheckedContinuation { continuation in
            store.stageDrop(urls) { continuation.resume(returning: $0) }
        }
        try check(store.entries.count == 50, "capacity fixture staged")
        store.remove(store.entries[0].id)
        try check(!store.stageBrowserDrop([.link(URL(string: "https://example.com/overflow")!)]), "Undo reserves capacity")
        store.undo()
        try check(store.entries.count == 50, "Undo cannot grow above capacity")
        store.clearAll()
        _ = await withCheckedContinuation { continuation in
            store.stageDrop(Array(urls.prefix(49))) { continuation.resume(returning: $0) }
        }
        let alias = directory.appendingPathComponent("hardlink-alias")
        try FileManager.default.linkItem(at: urls[0], to: alias)
        let admission = await withCheckedContinuation { continuation in
            store.stageDrop([alias, directory.appendingPathComponent("missing"), urls[49]]) { continuation.resume(returning: $0) }
        }
        try check(admission.added == 1 && admission.duplicates == 1 && admission.rejected == 1 && store.entries.count == 50,
                  "hardlink duplicate and missing candidate do not steal final capacity slot")
        store.clearAll()
        _ = await withCheckedContinuation { continuation in
            store.stageDrop(Array(urls.prefix(49))) { continuation.resume(returning: $0) }
        }
        try check(store.stageBrowserDrop([.local(alias), .local(directory.appendingPathComponent("missing")), .local(urls[49])]),
                  "native bridge accepts an all-local batch")
        try await eventually { !store.hasPendingImports }
        try check(store.entries.count == 50 && store.entries.contains(where: { $0.url == urls[49] }),
                  "native browser bridge preserves final-slot batch admission for Finder")
        store.clearAll()
        // Two overlapping batches each reserve space before either metadata callback.
        let first = store.stageDrop(Array(urls.prefix(30)))
        let second = store.stageDrop(Array(urls.suffix(30)))
        try check(first && second, "bounded overlapping batches accepted")
        try await eventually { store.entries.count >= 40 }
        try check(store.entries.count <= 50, "pending batches cannot overbook slots")
        store.clearAll()
        try await eventually { store.canInstallUpdate }
        print("PASS: capacity includes Undo and pending local reservations")
    }

    private final class ImagePromiser: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
        let data: Data
        let name: String
        init(data: Data, name: String) { self.data = data; self.name = name }
        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
            do { try data.write(to: url); completionHandler(nil) } catch { completionHandler(error) }
        }
    }
    private final class FixtureReceiver: NSFilePromiseReceiver, @unchecked Sendable {
        let bytes: Data
        let name: String
        let extraName: String?
        let announcesNames: Bool
        private let destinationLock = NSLock()
        private var recordedDestination: URL?
        var destination: URL? { destinationLock.lock(); defer { destinationLock.unlock() }; return recordedDestination }
        init(bytes: Data, name: String, extraName: String? = nil, announcesNames: Bool = true) {
            self.bytes = bytes; self.name = name; self.extraName = extraName; self.announcesNames = announcesNames; super.init()
        }
        required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) { return nil }
        private final class Reader: @unchecked Sendable {
            let callback: (URL, (any Error)?) -> Void
            init(_ callback: @escaping (URL, (any Error)?) -> Void) { self.callback = callback }
        }
        override var fileTypes: [String] { [UTType.png.identifier] }
        override var fileNames: [String] { announcesNames ? [name] + (extraName.map { [$0] } ?? []) : [] }
        override func receivePromisedFiles(atDestination destinationDir: URL, options: [AnyHashable: Any] = [:], operationQueue: OperationQueue, reader: @escaping (URL, (any Error)?) -> Void) {
            destinationLock.lock(); recordedDestination = destinationDir; destinationLock.unlock()
            let names = [name] + (extraName.map { [$0] } ?? [])
            let reader = Reader(reader)
            operationQueue.addOperation { [bytes] in
                for name in names {
                    let file = destinationDir.appendingPathComponent(name)
                    do { try bytes.write(to: file); reader.callback(file, nil) }
                    catch { reader.callback(file, error) }
                }
            }
        }
    }

    private static func checkPromises(store: ShelfStore, png: Data) async throws {
        for index in 0..<6 {
            let receiver = FixtureReceiver(bytes: png, name: "promised-\(index).png")
            try check(store.stageBrowserDrop([.promise(receiver)]), "modern promise \(index) admitted beyond first four")
            do { try await eventually { store.entries.count == 1 } }
            catch { throw Failure(message: "Native promise fixture failed: names=\(receiver.fileNames), types=\(receiver.fileTypes), status=\(store.statusMessage ?? "nil")") }
            let file = store.entries[0].url
            try check(try Data(contentsOf: file) == png, "native promise callback copied actual bytes")
            store.clearAll()
            try await eventually { store.canInstallUpdate }
            try check(!FileManager.default.fileExists(atPath: file.path), "promise lease removed after clear")
        }
        let first = FixtureReceiver(bytes: png, name: "first.png")
        let second = FixtureReceiver(bytes: png, name: "second.png", extraName: "legacy-extra.png")
        try check(store.stageBrowserDrop([.promise(first), .promise(second)]), "two receivers admitted in same drop")
        try await eventually { store.statusMessage == "Additional output from one promise item wasn't staged." }
        try check(first.destination == second.destination && first.destination != nil, "all receivers in a drop use the same quarantine")
        try check(store.entries.count == 1, "digest duplicate and legacy extra output cannot overbook one-item reservations")
        store.clearAll()
        try await eventually { store.canInstallUpdate }
        let late = FixtureReceiver(bytes: png, name: "late.png")
        _ = store.stageBrowserDrop([.promise(late)])
        store.clearAll()
        try await eventually { store.canInstallUpdate }
        try check(store.entries.isEmpty, "abandoned promise callback cannot resurrect deck")
        let suite = "app.shelf.promise-unknown.\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let unknownStore = ShelfStore(defaults: preferences)
        unknownStore.artifactBaseForValidation = store.artifactBaseForValidation!.appendingPathComponent("unknown-fixture")
        unknownStore.cleanOrphansForValidation = false
        let unknown = FixtureReceiver(bytes: png, name: "unannounced.png", announcesNames: false)
        _ = unknownStore.stageBrowserDrop([.promise(unknown), .imageData(png, source: nil)])
        try await eventually { unknownStore.statusMessage == "Already on Shelf." }
        try check(unknownStore.entries.count == 1 && !unknownStore.hasPendingImports && !unknownStore.canInstallUpdate,
                  "first unknown-name promise outcome releases serial job but retains restart blocker")
        unknownStore.clearAll()
        try check(unknownStore.stageBrowserDrop([.imageData(png, source: nil)]), "ordinary image can be admitted after abandoning unknown producer")
        try await eventually { unknownStore.entries.count == 1 && !unknownStore.hasPendingImports }
        unknownStore.clearAll()
        try check(unknownStore.entries.isEmpty && !unknownStore.canInstallUpdate, "unknown legacy completion stays unresolved after Clear without blocking ordinary imports")
        unknownStore.shutdown()
        print("PASS: six known-name promise fixtures reclaim admission; shared quarantine, multi-result rejection, abandoned callbacks, and unknown legacy restart blocker (live cross-process remains manual QA)")
    }

    private static func checkPause(store: ShelfStore, defaults: UserDefaults) async throws {
        let url = URL(string: "https://example.com/preserved")!
        _ = store.stageBrowserDrop([.link(url)])
        let original = store.entries
        let saved = defaults.dictionaryRepresentation()
        let delegate = AppDelegate(store: store)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        guard let item = delegate.menuForValidation?.items.first(where: { $0.title == "Enable Shelf" }), let action = item.action else { throw Failure(message: "Enable Shelf native menu action missing") }
        guard let toggle = item.view?.subviews.compactMap({ $0 as? NSSwitch }).first else { throw Failure(message: "native switch missing from status menu") }
        try check(toggle.state == .on, "menu switch starts on")
        NSApp.sendAction(toggle.action!, to: toggle.target, from: toggle)
        try check(toggle.state == .off, "switch displays paused state")
        try check(delegate.menuBarIsVisible && !delegate.shortcutIsRegistered && !store.canHideMenuBar, "Pause keeps manual menu access and reports actual shortcut unavailability")
        try check(store.entries == original, "Pause preserves cards")
        NSApp.sendAction(action, to: item.target, from: item)
        for key in ["Shelf.shakeEnabled", "Shelf.hotkeyEnabled", "Shelf.menuBarVisible"] {
            try check(NSDictionary(dictionary: defaults.dictionaryRepresentation()).object(forKey: key) as? NSObject == NSDictionary(dictionary: saved).object(forKey: key) as? NSObject, "Pause/resume preserves \(key)")
        }
        print("PASS: native Pause menu preserves deck and saved trigger preferences")
    }
}
