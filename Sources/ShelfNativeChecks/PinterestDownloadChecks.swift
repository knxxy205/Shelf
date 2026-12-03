import Foundation
#if canImport(ShelfNative)
import ShelfNative
#endif

// Also runnable with just the resolver/downloader/storage sources, without Sparkle.
enum PinterestDownloadChecks {
    private struct Failure: Error { let message: String }
    static func run() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("shelf-pinterest-network-\(UUID())")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let artifacts = try OwnedArtifactStore(base: directory, cleanOrphans: false)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let pin = URL(string: "https://id.pinterest.com/pin/123/")!
        let image = try await PinterestPageDownload(artifacts: artifacts, configuration: config).run(pin)
        guard image.absoluteString == "https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg", !artifacts.hasLeases else {
            throw Failure(message: "metadata transfer did not yield declared photo and release its lease")
        }
        let streamed = try await PinterestPageDownload(artifacts: artifacts, configuration: config).run(URL(string: "https://id.pinterest.com/pin/128/")!)
        guard streamed == image, !artifacts.hasLeases else {
            throw Failure(message: "late public Pinterest metadata was lost or leaked its transfer lease")
        }
        for id in ["124", "125", "126", "129", "130"] {
            do {
                _ = try await PinterestPageDownload(artifacts: artifacts, configuration: config).run(URL(string: "https://id.pinterest.com/pin/\(id)/")!)
                throw Failure(message: "invalid/oversize Pinterest head was accepted: fixture \(id)")
            } catch let failure as Failure { throw failure }
            catch {}
            guard !artifacts.hasLeases else { throw Failure(message: "failed metadata transfer leaked readiness lease") }
        }
        let pending = Task { try await PinterestPageDownload(artifacts: artifacts, configuration: config).run(URL(string: "https://id.pinterest.com/pin/127/")!) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !Fixture.pendingStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard Fixture.pendingStarted else { pending.cancel(); throw Failure(message: "pending metadata request never started") }
        pending.cancel()
        do { _ = try await pending.value; throw Failure(message: "cancelled metadata transfer completed") }
        catch is Failure { throw Failure(message: "cancelled metadata transfer completed") }
        catch {}
        guard !artifacts.hasLeases else { throw Failure(message: "cancelled metadata transfer leaked readiness lease") }
        print("PASS: Pinterest early head and late pin metadata, wrong-pin/size/MIME/entity rejection, cancellation and lease release")
    }

    private final class Fixture: URLProtocol, @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var started = false
        static var pendingStarted: Bool { lock.lock(); defer { lock.unlock() }; return started }
        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "id.pinterest.com" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url else { return }
            if url.lastPathComponent == "127" {
                Self.lock.lock(); Self.started = true; Self.lock.unlock()
                return // Active transfer cancellation route, no response.
            }
            let text: String
            switch url.lastPathComponent {
            case "124": text = "<html><head>" + String(repeating: " ", count: PinterestImageResolver.metadataLimit + 1)
            case "125": text = "<!DOCTYPE x [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><html><head><meta property='og:image' content='&x;'></head>"
            case "129": text = "<html><head></head><body><img src='https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg'></body></html>"
            case "130": text = "<html><head></head><body>" + Self.streamedMetadata(pin: "999") + "</body></html>"
            default: text = "<!doctype html><html><head><meta property='og:image' content='https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg'></head>"
            }
            let id = url.lastPathComponent
            let mime = id == "126" ? "image/png" : "text/html"
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if id == "128" {
                // Reproduce the public response structure and split the head-closing tag
                // across callbacks. Both the head and photo arrive beyond the old cap.
                let head = "<!doctype html><html><head><script>/*" + String(repeating: "x", count: 690_000) + "*/</script></HE"
                client?.urlProtocol(self, didLoad: Data(head.utf8))
                let tail = "AD><body><div>" + String(repeating: " ", count: 640_000) + "</div>" + Self.streamedMetadata(pin: id) + "</body></html>"
                client?.urlProtocol(self, didLoad: Data(tail.utf8))
            } else {
                client?.urlProtocol(self, didLoad: Data(text.utf8))
            }
            // The first valid head fixture never sends EOF, so it requires early exit.
            if id != "123" { client?.urlProtocolDidFinishLoading(self) }
        }

        private static func streamedMetadata(pin: String) -> String {
            """
            <img src="https://i.pinimg.com/736x/12/34/56/123456.jpg">
            <link id="pin-image-preload" rel="preload" as="image" href="https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg">
            <meta data-app="true" property="og:image" content="https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg">
            <meta data-app="true" property="og:url" content="https://www.pinterest.com/pin/\(pin)/">
            """
        }

        override func stopLoading() { /* Fixture has no queued writes or body producer. */ }
    }
}
