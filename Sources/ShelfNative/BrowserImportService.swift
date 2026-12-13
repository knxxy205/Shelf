import AppKit
import Foundation
import ShelfCore
import UniformTypeIdentifiers

package enum BrowserRasterFallback {
    case pasteboard(NSPasteboardItem, NSPasteboard.PasteboardType)
    case data(Data)

    @MainActor
    func captured(upTo limit: Int) -> BrowserRasterFallback? {
        guard limit > 0 else { return nil }
        let data: Data?
        switch self {
        case .pasteboard(let item, let type): data = item.data(forType: type)
        case .data(let bytes): data = bytes
        }
        guard let data, !data.isEmpty, data.count <= limit else { return nil }
        return .data(data)
    }

    var bytes: Data? {
        if case let .data(data) = self { return data }
        return nil
    }
}

package enum BrowserDropPayload {
    case local(URL)
    case link(URL)
    case imageData(Data, source: URL?)
    case pasteboardImage(NSPasteboardItem, NSPasteboard.PasteboardType, source: URL?)
    case rejected
    case directImage(URL, alternate: URL? = nil, fallback: BrowserRasterFallback? = nil)
    // A public pin page or a recognized Pinterest photo URL.
    case pinterest(URL, fallback: BrowserRasterFallback? = nil)
    case promise(NSFilePromiseReceiver)

    var retainedFallbackBytes: Int {
        switch self {
        case let .pinterest(_, fallback), let .directImage(_, _, fallback): fallback?.bytes?.count ?? 0
        default: 0
        }
    }

    @MainActor
    mutating func captureFallback(upTo limit: Int) {
        switch self {
        case let .pinterest(url, fallback):
            self = .pinterest(url, fallback: fallback?.captured(upTo: limit))
        case let .directImage(url, alternate, fallback):
            self = .directImage(url, alternate: alternate, fallback: fallback?.captured(upTo: limit))
        default: break
        }
    }

    package static func isDirectImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "avif"].contains(url.pathExtension.lowercased())
        || (url.host?.lowercased() == "images.unsplash.com" && url.path.hasPrefix("/photo-"))
    }

    static let rasterTypes = ["public.png", "public.jpeg", "org.webmproject.webp", "public.heic", "public.avif", "com.compuserve.gif", "public.tiff"].map(NSPasteboard.PasteboardType.init(rawValue:))
    private static let webKitURLs = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
    // NSPasteboard exposes the legacy declaration by name. NSPasteboardItem uses
    // its Uniform Type Identifier, tagged as a legacy pasteboard data type.
    private static let webKitItemType = UTType(tag: webKitURLs.rawValue,
                                               tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"),
                                               conformingTo: .data)
        .map { NSPasteboard.PasteboardType($0.identifier) }
    private static let webKitURLTypes = [webKitURLs] + [webKitItemType].compactMap { $0 }
    static let webURLTypes: Set<NSPasteboard.PasteboardType> = Set([.URL] + webKitURLTypes)
    static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    static let readableTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .html] + webKitURLTypes + rasterTypes + promiseTypes

    private static func webURL(in item: NSPasteboardItem) -> URL? {
        if let raw = item.string(forType: .URL), let url = URL(string: raw).flatMap(ShelfLedger.validWebURL) {
            return url
        }
        // WebKit can publish a URL/title property list without public.url.
        // Read only the actual dropped item and use the same URL validator.
        guard let webKitItemType, item.types.contains(webKitItemType),
              let data = item.data(forType: webKitItemType), data.count <= 16 * 1024,
              let lists = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [[String]],
              lists.count == 2, lists[0].count == 1, lists[1].count == 1,
              let url = URL(string: lists[0][0]) else { return nil }
        return ShelfLedger.validWebURL(url)
    }

    /// A linked photo can carry its gallery URL in public.url and its actual pixels' URL
    /// in public.html. Parse only the fragment delivered with this drop. XMLDocument does
    /// not render it; no page lookup, script, subresource load or browsing session is needed.
    private struct FragmentPhoto {
        let best: URL?
        let source: URL?
        let linkedFile: URL?
    }

    private static func imageInFragment(_ item: NSPasteboardItem, page: URL?) -> FragmentPhoto? {
        guard item.types.contains(.html), let data = item.data(forType: .html), data.count <= 128 * 1024,
              let text = String(data: data, encoding: .utf8), text.range(of: "<img", options: .caseInsensitive) != nil,
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              text.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
              let document = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let images = try? document.nodes(forXPath: "//img"), images.count == 1,
              let image = images.first as? XMLElement else { return nil }
        func resolve(_ value: String?, srcset: String? = nil) -> URL? {
            PinterestImageResolver.bestSource(src: value, srcset: srcset, page: page).flatMap(ShelfLedger.validWebURL)
        }
        let src = image.attribute(forName: "src")?.stringValue
        let best = resolve(src, srcset: image.attribute(forName: "srcset")?.stringValue)
        // Only a direct image link wrapping this exact photo can represent its full-size file.
        let anchor = (try? image.nodes(forXPath: "ancestor::a[1]"))?.first as? XMLElement
        let file = resolve(anchor?.attribute(forName: "href")?.stringValue)
        return FragmentPhoto(best: best, source: resolve(src), linkedFile: file.flatMap { isDirectImage($0) ? $0 : nil })
    }

    @MainActor
    package static func read(_ board: NSPasteboard) -> [BrowserDropPayload] {
        let items = (board.pasteboardItems ?? []).prefix(51)
        // Ask AppKit to bind receivers to the sending pasteboard. Constructing a receiver
        // from one property's bytes alone discards the drag context of some providers.
        var receivers: ArraySlice<NSFilePromiseReceiver>?
        return items.compactMap { item in
            let web = webURL(in: item)
            let hasPromise = !Set(item.types).isDisjoint(with: promiseTypes)
            var receiver: NSFilePromiseReceiver?
            if hasPromise {
                if receivers == nil { receivers = (board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? [])[...] }
                receiver = receivers?.popFirst()
            }
            if !hasPromise, let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL { return .local(url) }
            let photo = imageInFragment(item, page: web)
            let imageURL = photo?.best
            let rasterType = rasterTypes.first(where: { item.types.contains($0) })
            let fallback = rasterType.map { BrowserRasterFallback.pasteboard(item, $0) }
            if let imageURL, PinterestImageResolver.isImage(imageURL) { return .pinterest(imageURL, fallback: fallback) }
            if let web, PinterestImageResolver.isImage(web) || PinterestImageResolver.isPin(web) {
                return .pinterest(web, fallback: fallback)
            }
            // A gallery link is not a photo. A direct file wrapping this img can be
            // different from the largest responsive candidate. Compare those two at most.
            let direct = web.flatMap { isDirectImage($0) ? $0 : nil }
            let linked = photo?.linkedFile ?? direct
            if let primary = imageURL ?? linked {
                let other = linked == primary || linked == photo?.source ? nil : linked
                return .directImage(primary, alternate: other, fallback: fallback)
            }
            if let rasterType { return .pasteboardImage(item, rasterType, source: web) }
            if let receiver { return .promise(receiver) }
            if let web { return .link(web) }
            return .rejected
        }
    }
}

/// Coordinates public receiver.fileNames with named callback outcomes. Unlike
/// fileTypes.count, this is the receiver's actual announced set of output names.
/// Empty/changing/duplicate names or unidentifiable multi-file errors stay unresolved.
final class PromiseReceipt: @unchecked Sendable {
    let receiver: NSFilePromiseReceiver
    private let lock = NSLock()
    private var expected: Set<String>?
    private var delivered: Set<String> = []
    private var claimed = false
    private var abandoned = false
    private var ambiguous = false
    private var finished = false
    init(_ receiver: NSFilePromiseReceiver) { self.receiver = receiver }
    func abandon() { lock.lock(); abandoned = true; lock.unlock() }
    func outcome(url: URL, failed: Bool) -> (importFirst: Bool, completed: Bool) {
        lock.lock(); defer { lock.unlock() }
        let names = receiver.fileNames
        let safe = !names.isEmpty && Set(names).count == names.count && names.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }
        if safe {
            let current = Set(names)
            if let expected, expected != current { ambiguous = true }
            else { expected = current }
        } else { ambiguous = true }
        if failed {
            if let expected, expected.count == 1 { delivered.formUnion(expected) }
            else { ambiguous = true }
        } else if let expected, expected.contains(url.lastPathComponent) { delivered.insert(url.lastPathComponent) }
        else { ambiguous = true }
        let importFirst = !claimed && !abandoned && !failed
        claimed = true
        let complete = !finished && !ambiguous && expected != nil && delivered == expected
        if complete { finished = true }
        return (importFirst, complete)
    }
}

package enum BrowserImportIssue: Error, Equatable {
    case noPublicPhoto, accessDenied, unavailable, network, tooLarge, storage, invalidImage, unsafeRedirect

    static func http(_ status: Int) -> Self {
        switch status {
        case 401, 403: .accessDenied
        case 413: .tooLarge
        case 408, 429, 500...599: .network
        default: .unavailable
        }
    }

    static func classify(_ error: any Error) -> Self {
        if let issue = error as? Self { return issue }
        if let failure = error as? OwnedArtifactStore.Failure {
            switch failure {
            case .oversized: return .tooLarge
            case .storageFull, .busy: return .storage
            case .unsafeFile, .invalidImage: return .invalidImage
            }
        }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? .unavailable : .network
        }
        if (error as NSError).domain == NSCocoaErrorDomain,
           (error as NSError).code == NSFileWriteOutOfSpaceError { return .storage }
        return .invalidImage
    }

    var message: String {
        switch self {
        case .noPublicPhoto: "No public pin photo found. Open and drag the image itself."
        case .accessDenied: "The server denied access. Try dragging the image itself."
        case .unavailable: "Image unavailable. Open and drag the image itself."
        case .network: "Download interrupted. Check your connection and drag it again."
        case .tooLarge: "Image exceeds Shelf’s limits. Try a smaller copy."
        case .storage: "Not enough space for this image. Clear Shelf or free disk space."
        case .invalidImage: "This image couldn’t be read. Try dragging a saved copy."
        case .unsafeRedirect: "Image redirect blocked. Open and drag the image itself."
        }
    }
}

package enum BrowserImportActivity: Equatable {
    case findingPhoto, downloading, validating, usingDroppedImage, receivingPromise

    var message: String {
        switch self {
        case .findingPhoto: "Finding the best available Pinterest photo…"
        case .downloading: "Downloading the image…"
        case .validating: "Preparing the image…"
        case .usingDroppedImage: "Using the image from your drag…"
        case .receivingPromise: "Receiving the image from your browser…"
        }
    }
}

package enum BrowserImportNotice: Equatable {
    case addedDroppedImage, failed(BrowserImportIssue)

    var message: String {
        switch self {
        case .addedDroppedImage: "Added the image from your drag."
        case .failed(let issue): issue.message
        }
    }
}

struct BrowserImageImport {
    let artifact: OwnedArtifact
    let usedDroppedImage: Bool
    var selectedSource: URL? = nil
}

/// A disk-backed ephemeral transfer with bounded redirects and cancellable producer.
private final class BrowserImageDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<OwnedArtifact, any Error>?
    private var cancelled = false
    // All delegate callbacks use the same serial queue.
    private var redirects = 0
    private var stoppedForPolicy: BrowserImportIssue?
    private let downloadID = UUID()
    private var downloadedResult: Result<OwnedArtifact, any Error>?
    private let artifacts: OwnedArtifactStore
    private let injectedConfiguration: URLSessionConfiguration?
    private let timeout: TimeInterval
    private let pinterestOnly: Bool
    init(artifacts: OwnedArtifactStore, configuration: URLSessionConfiguration?, timeout: TimeInterval, pinterestOnly: Bool) {
        self.artifacts = artifacts; injectedConfiguration = configuration
        self.timeout = timeout
        self.pinterestOnly = pinterestOnly
    }

    func run(_ url: URL) async throws -> OwnedArtifact {
        guard ShelfLedger.validWebURL(url) != nil, !pinterestOnly || PinterestImageResolver.isImage(url) else {
            throw BrowserImportIssue.invalidImage
        }
        guard artifacts.availableBytes() > 0 else { throw OwnedArtifactStore.Failure.storageFull }
        artifacts.trackDownload(downloadID, bytes: 0)
        defer { artifacts.endDownload(downloadID) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock(); defer { lock.unlock() }
                guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                let configuration = injectedConfiguration ?? URLSessionConfiguration.ephemeral
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.urlCredentialStorage = nil
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.timeoutIntervalForRequest = min(15, timeout)
                configuration.timeoutIntervalForResource = timeout
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                self.session = session
                let task = session.downloadTask(with: url)
                self.task = task
                task.resume()
            }
        } onCancel: { self.cancel() }
    }

    private func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock()
        task?.cancel()
    }
    private func finish(_ result: Result<OwnedArtifact, any Error>) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        task = nil
        let session = session
        self.session = nil
        lock.unlock()
        continuation?.resume(with: result)
        session?.finishTasksAndInvalidate()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 5, let url = request.url, ShelfLedger.validWebURL(url) != nil,
              !(response.url?.scheme == "https" && url.scheme == "http"),
              !pinterestOnly || PinterestImageResolver.isImage(url) else {
            stoppedForPolicy = .unsafeRedirect
            completionHandler(nil); task.cancel(); return
        }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        artifacts.trackDownload(downloadID, bytes: totalBytesWritten)
        guard stoppedForPolicy == nil else { return }
        if totalBytesWritten > OwnedArtifactStore.imageLimit || totalBytesExpectedToWrite > OwnedArtifactStore.imageLimit {
            stoppedForPolicy = .tooLarge
        } else if totalBytesWritten > artifacts.availableBytes(excludingDownload: downloadID) {
            stoppedForPolicy = .storage
        }
        if stoppedForPolicy != nil { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if let stoppedForPolicy { throw stoppedForPolicy }
            guard let response = downloadTask.response as? HTTPURLResponse else { throw BrowserImportIssue.invalidImage }
            guard (200..<300).contains(response.statusCode) else { throw BrowserImportIssue.http(response.statusCode) }
            guard !pinterestOnly || response.url.map(PinterestImageResolver.isImage) == true else { throw BrowserImportIssue.unsafeRedirect }
            guard response.expectedContentLength <= OwnedArtifactStore.imageLimit else { throw BrowserImportIssue.tooLarge }
            lock.lock(); let abandoned = cancelled; lock.unlock()
            guard !abandoned else { throw CancellationError() }
            // URLSession's temporary file is valid only during this callback.
            // Include its bytes while the validated copy exists alongside it.
            let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= OwnedArtifactStore.imageLimit else { throw BrowserImportIssue.tooLarge }
            artifacts.trackDownload(downloadID, bytes: Int64(size))
            guard response.mimeType?.lowercased().hasPrefix("image/") == true else { throw OwnedArtifactStore.Failure.invalidImage }
            downloadedResult = .success(try artifacts.importImage(at: location))
        } catch { downloadedResult = .failure(error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let stoppedForPolicy { finish(.failure(stoppedForPolicy)) }
        else if let error { finish(.failure(error)) }
        else { finish(downloadedResult ?? .failure(BrowserImportIssue.invalidImage)) }
        downloadedResult = nil
    }
}

@MainActor
final class BrowserImportService {
    private let artifacts: OwnedArtifactStore
    private let queue = DispatchQueue(label: "app.shelf.mac.browser-import", qos: .utility, autoreleaseFrequency: .workItem)
    private let configuration: URLSessionConfiguration?
    init(artifacts: OwnedArtifactStore, configuration: URLSessionConfiguration? = nil) { self.artifacts = artifacts; self.configuration = configuration }

    func image(_ payload: BrowserDropPayload, onActivity: (BrowserImportActivity) -> Void) async throws -> BrowserImageImport {
        try Task.checkCancellation()
        let start = ProcessInfo.processInfo.systemUptime
        switch payload {
        case let .imageData(data, _):
            onActivity(.validating)
            return BrowserImageImport(artifact: try await localImage(data), usedDroppedImage: false)
        case let .directImage(url, _, fallback), let .pinterest(url, fallback):
            let alternate: URL?
            let pinterestOnly: Bool
            if case let .directImage(_, other, _) = payload {
                alternate = other
                pinterestOnly = false
            } else {
                alternate = nil
                pinterestOnly = true
            }
            let bytes = fallback?.bytes
            // Give a captured image time to validate if the remote work times out.
            let deadline = start + (bytes == nil ? 60 : 55)
            do {
                let imageURL: URL
                if PinterestImageResolver.isPin(url) {
                    onActivity(.findingPhoto)
                    imageURL = try await PinterestPageDownload(artifacts: artifacts, configuration: configuration, timeout: deadline - ProcessInfo.processInfo.systemUptime).run(url)
                    try Task.checkCancellation()
                } else { imageURL = url }
                onActivity(.downloading)
                let best = try await remoteImage(imageURL, alternate: alternate, deadline: deadline, pinterestOnly: pinterestOnly)
                if let bytes {
                    let larger: OwnedArtifact? = await withCheckedContinuation { continuation in
                        queue.async { [artifacts] in
                            continuation.resume(returning: artifacts.largerRaster(bytes, than: best.artifact))
                        }
                    }
                    try Task.checkCancellation()
                    if let larger { return BrowserImageImport(artifact: larger, usedDroppedImage: true) }
                }
                return best
            } catch {
                try Task.checkCancellation()
                guard let bytes else { throw error }
                let remoteIssue = BrowserImportIssue.classify(error)
                onActivity(.usingDroppedImage)
                do {
                    return BrowserImageImport(artifact: try await localImage(bytes), usedDroppedImage: true)
                } catch {
                    try Task.checkCancellation()
                    let fallbackIssue = BrowserImportIssue.classify(error)
                    // Invalid fallback bytes are not useful guidance if the remote
                    // path failed for a more actionable reason (network, limit, etc.).
                    throw fallbackIssue == .invalidImage && remoteIssue != .invalidImage ? remoteIssue : fallbackIssue
                }
            }
        default: throw BrowserImportIssue.invalidImage
        }
    }

    private func localImage(_ data: Data) async throws -> OwnedArtifact {
        try Task.checkCancellation()
        let artifact: OwnedArtifact = try await withCheckedThrowingContinuation { continuation in
            queue.async { [artifacts] in
                continuation.resume(with: Result { try artifacts.importData(data) })
            }
        }
        try Task.checkCancellation()
        return artifact
    }

    private func remoteImage(_ url: URL, alternate: URL?, deadline: TimeInterval, pinterestOnly: Bool) async throws -> BrowserImageImport {
        var lastIssue: BrowserImportIssue = .invalidImage
        var best: BrowserImageImport?
        // A known Pinterest original ends the search. Other declared variants may
        // disagree with their labels, so compare actual pixel counts under one deadline.
        let candidates = pinterestOnly ? PinterestImageResolver.candidates(for: url) : [url, alternate].compactMap { $0 }
        for candidate in candidates {
            try Task.checkCancellation()
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { lastIssue = .network; break }
            do {
                let image = try await BrowserImageDownload(artifacts: artifacts, configuration: configuration,
                                                           timeout: remaining, pinterestOnly: pinterestOnly).run(candidate)
                try Task.checkCancellation()
                if (image.imageSize?.pixels ?? 0) > (best?.artifact.imageSize?.pixels ?? 0) {
                    best = BrowserImageImport(artifact: image, usedDroppedImage: false, selectedSource: pinterestOnly ? nil : candidate)
                }
                if pinterestOnly { break }
            } catch {
                try Task.checkCancellation()
                lastIssue = BrowserImportIssue.classify(error)
            }
        }
        guard let best else { throw lastIssue }
        return best
    }
}
