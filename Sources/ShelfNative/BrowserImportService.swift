import AppKit
import Foundation
import ShelfCore
import UniformTypeIdentifiers

package enum BrowserDropPayload {
    case local(URL)
    case link(URL)
    case imageData(Data, source: URL?)
    case pasteboardImage(NSPasteboardItem, NSPasteboard.PasteboardType, source: URL?)
    case rejected
    case directImage(URL)
    case pinterest(URL)
    case promise(NSFilePromiseReceiver)

    package static func isDirectImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "avif"].contains(url.pathExtension.lowercased())
        || (url.host?.lowercased() == "images.unsplash.com" && url.path.hasPrefix("/photo-"))
    }

    static let rasterTypes = ["public.png", "public.jpeg", "org.webmproject.webp", "public.heic", "public.avif", "com.compuserve.gif", "public.tiff"].map(NSPasteboard.PasteboardType.init(rawValue:))
    static let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    static let readableTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .html] + rasterTypes + promiseTypes

    /// A linked photo can carry its gallery URL in public.url and its actual pixels' URL
    /// in public.html. Parse only the fragment delivered with this drop. XMLDocument does
    /// not render it; no page lookup, script, subresource load or browsing session is needed.
    private static func imageInFragment(_ item: NSPasteboardItem, page: URL?) -> URL? {
        guard item.types.contains(.html), let data = item.data(forType: .html), data.count <= 128 * 1024,
              let text = String(data: data, encoding: .utf8), text.range(of: "<img", options: .caseInsensitive) != nil,
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              text.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
              let document = try? XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let images = try? document.nodes(forXPath: "//img"), images.count == 1,
              let image = images.first as? XMLElement else { return nil }
        return PinterestImageResolver.bestSource(
            src: image.attribute(forName: "src")?.stringValue,
            srcset: image.attribute(forName: "srcset")?.stringValue,
            page: page
        ).flatMap(ShelfLedger.validWebURL)
    }

    @MainActor
    package static func read(_ board: NSPasteboard) -> [BrowserDropPayload] {
        let items = (board.pasteboardItems ?? []).prefix(51)
        // Ask AppKit to bind receivers to the sending pasteboard. Constructing a receiver
        // from one property's bytes alone discards the drag context of some providers.
        var receivers: ArraySlice<NSFilePromiseReceiver>?
        return items.compactMap { item in
            let web = item.string(forType: .URL).flatMap(URL.init(string:)).flatMap(ShelfLedger.validWebURL)
            let hasPromise = !Set(item.types).isDisjoint(with: promiseTypes)
            var receiver: NSFilePromiseReceiver?
            if hasPromise {
                if receivers == nil { receivers = (board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? [])[...] }
                receiver = receivers?.popFirst()
            }
            if !hasPromise, let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL { return .local(url) }
            // Pinterest photos prefer a retrievable original over browser thumbnail bytes.
            // Ordinary links and other sites keep their existing representation selection.
            let imageURL = imageInFragment(item, page: web)
            if let imageURL, PinterestImageResolver.isImage(imageURL) { return .directImage(imageURL) }
            if let web, PinterestImageResolver.isImage(web) { return .directImage(web) }
            if let web, PinterestImageResolver.isPin(web) { return .pinterest(web) }
            if let type = rasterTypes.first(where: { item.types.contains($0) }) { return .pasteboardImage(item, type, source: web) }
            if let imageURL { return .directImage(imageURL) }
            if let web, isDirectImage(web) { return .directImage(web) }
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

/// A disk-backed ephemeral transfer with bounded redirects and cancellable producer.
private final class BrowserImageDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<OwnedArtifact, any Error>?
    private var cancelled = false
    private var redirects = 0
    private let downloadID = UUID()
    private var downloadedResult: Result<OwnedArtifact, any Error>?
    private let artifacts: OwnedArtifactStore
    private let injectedConfiguration: URLSessionConfiguration?
    private let timeout: TimeInterval
    init(artifacts: OwnedArtifactStore, configuration: URLSessionConfiguration? = nil, timeout: TimeInterval = 60) {
        self.artifacts = artifacts; injectedConfiguration = configuration
        self.timeout = timeout
    }

    func run(_ url: URL) async throws -> OwnedArtifact {
        guard ShelfLedger.validWebURL(url) != nil else { throw OwnedArtifactStore.Failure.invalidImage }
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
              !(response.url?.scheme == "https" && url.scheme == "http") else {
            completionHandler(nil); task.cancel(); return
        }
        completionHandler(request)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        artifacts.trackDownload(downloadID, bytes: totalBytesWritten)
        if totalBytesWritten > OwnedArtifactStore.imageLimit || totalBytesExpectedToWrite > OwnedArtifactStore.imageLimit || totalBytesWritten > artifacts.availableBytes(excludingDownload: downloadID) { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  response.expectedContentLength <= OwnedArtifactStore.imageLimit else { throw OwnedArtifactStore.Failure.invalidImage }
            lock.lock(); let abandoned = cancelled; lock.unlock()
            guard !abandoned else { throw CancellationError() }
            // URLSession's temporary file is valid only during this callback.
            // Include its bytes while the validated copy exists alongside it.
            let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= OwnedArtifactStore.imageLimit else { throw OwnedArtifactStore.Failure.invalidImage }
            artifacts.trackDownload(downloadID, bytes: Int64(size))
            guard response.mimeType?.lowercased().hasPrefix("image/") == true else { throw OwnedArtifactStore.Failure.invalidImage }
            downloadedResult = .success(try artifacts.importImage(at: location))
        } catch { downloadedResult = .failure(error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { finish(.failure(error)) }
        else { finish(downloadedResult ?? .failure(OwnedArtifactStore.Failure.invalidImage)) }
        downloadedResult = nil
    }
}

@MainActor
final class BrowserImportService {
    private let artifacts: OwnedArtifactStore
    private let queue = DispatchQueue(label: "app.shelf.mac.browser-import", qos: .utility)
    private let configuration: URLSessionConfiguration?
    init(artifacts: OwnedArtifactStore, configuration: URLSessionConfiguration? = nil) { self.artifacts = artifacts; self.configuration = configuration }

    func image(_ payload: BrowserDropPayload) async throws -> OwnedArtifact {
        switch payload {
        case let .imageData(data, _):
            return try await withCheckedThrowingContinuation { continuation in
                queue.async { [artifacts] in
                    continuation.resume(with: Result { try artifacts.importData(data) })
                }
            }
        case let .directImage(url):
            return try await remoteImage(url, startedAt: ProcessInfo.processInfo.systemUptime)
        case let .pinterest(url):
            let start = ProcessInfo.processInfo.systemUptime
            try Task.checkCancellation()
            let image = try await PinterestPageDownload(artifacts: artifacts, configuration: configuration).run(url)
            try Task.checkCancellation()
            return try await remoteImage(image, startedAt: start)
        default: throw OwnedArtifactStore.Failure.invalidImage
        }
    }

    private func remoteImage(_ url: URL, startedAt start: TimeInterval) async throws -> OwnedArtifact {
        var lastError: any Error = OwnedArtifactStore.Failure.invalidImage
        // At most two sequential transfers: original first, then the supplied variant.
        // Page resolution and both transfers share a single 60-second budget.
        for candidate in PinterestImageResolver.candidates(for: url) {
            try Task.checkCancellation()
            let remaining = 60 - (ProcessInfo.processInfo.systemUptime - start)
            guard remaining > 0 else { throw URLError(.timedOut) }
            do {
                let image = try await BrowserImageDownload(artifacts: artifacts, configuration: configuration, timeout: remaining).run(candidate)
                try Task.checkCancellation()
                return image
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }
}
