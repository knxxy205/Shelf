import Foundation

/// Reads a bounded public HTML prefix. No rendering, script execution or
/// subresource fetching. Stop early if the head already identifies the photo.
package final class PinterestPageDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let artifacts: OwnedArtifactStore
    private let configuration: URLSessionConfiguration?
    private let timeout: TimeInterval
    private let downloadID = UUID()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<URL, any Error>?
    private var cancelled = false
    // Delegate callbacks are serialized on one queue; cancellation never reads buffer.
    private var buffer = Data()
    private var passedHead = false
    private var page: URL?
    private var redirects = 0

    package init(artifacts: OwnedArtifactStore, configuration: URLSessionConfiguration?, timeout: TimeInterval = 60) {
        self.artifacts = artifacts
        self.configuration = configuration
        self.timeout = timeout
    }

    package func run(_ url: URL) async throws -> URL {
        guard PinterestImageResolver.isPin(url) else { throw BrowserImportIssue.noPublicPhoto }
        guard timeout > 0 else { throw BrowserImportIssue.network }
        artifacts.trackDownload(downloadID, bytes: 0)
        defer { artifacts.endDownload(downloadID) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock(); defer { lock.unlock() }
                guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                let config = configuration ?? URLSessionConfiguration.ephemeral
                config.httpCookieStorage = nil
                config.httpShouldSetCookies = false
                config.urlCredentialStorage = nil
                config.urlCache = nil
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.timeoutIntervalForRequest = min(15, timeout)
                config.timeoutIntervalForResource = timeout
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                queue.qualityOfService = .utility
                let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
                self.session = session
                let task = session.dataTask(with: url)
                self.task = task
                task.resume()
            }
        } onCancel: {
            self.lock.lock(); self.cancelled = true; let task = self.task; self.lock.unlock()
            task?.cancel()
        }
    }

    private func finish(_ result: Result<URL, any Error>) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        let session = session
        self.session = nil
        task = nil
        lock.unlock()
        buffer.removeAll(keepingCapacity: false)
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    package func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            completionHandler(.cancel)
            finish(.failure(BrowserImportIssue.http(http.statusCode)))
            return
        }
        guard response is HTTPURLResponse, let page = response.url, PinterestImageResolver.isPin(page),
              ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? "") else {
            completionHandler(.cancel)
            finish(.failure(BrowserImportIssue.noPublicPhoto))
            return
        }
        self.page = page
        completionHandler(.allow)
    }

    package func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); let live = continuation != nil && !cancelled; lock.unlock()
        guard live else { return }
        // A callback chunk may already exceed our limit; retain at most this prefix.
        let previousCount = buffer.count
        buffer.append(data.prefix(PinterestImageResolver.metadataLimit - previousCount))
        artifacts.trackDownload(downloadID, bytes: Int64(buffer.count))
        if !passedHead, let end = PinterestImageResolver.endOfHead(in: buffer, previousCount: previousCount) {
            passedHead = true
            if let page, let image = PinterestImageResolver.imageInHead(buffer[..<end], page: page) {
                finish(.success(image))
                return
            }
        }
        if buffer.count == PinterestImageResolver.metadataLimit { resolveStreamedMetadata() }
    }

    private func resolveStreamedMetadata() {
        guard passedHead, let page, let image = PinterestImageResolver.imageInStreamedMetadata(buffer, page: page) else {
            finish(.failure(BrowserImportIssue.noPublicPhoto)); return
        }
        finish(.success(image))
    }

    package func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock(); let live = continuation != nil; let cancelled = cancelled; lock.unlock()
        guard live else { return }
        if cancelled { finish(.failure(CancellationError())) }
        else if let error { finish(.failure(error)) }
        else { resolveStreamedMetadata() }
    }

    package func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 5, let url = request.url, PinterestImageResolver.allowsPageRedirect(url) else {
            completionHandler(nil)
            finish(.failure(BrowserImportIssue.unsafeRedirect)); return
        }
        completionHandler(request)
    }

    package func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
