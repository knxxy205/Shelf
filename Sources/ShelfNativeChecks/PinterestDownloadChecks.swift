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
        for id in ["124", "125", "126"] {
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
        print("PASS: Pinterest streaming head discovery with large declared body, size/MIME/entity rejection, cancellation and lease release via isolated URLProtocol")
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
            default: text = "<!doctype html><html><head><meta property='og:image' content='https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg'></head>"
            }
            let mime = url.lastPathComponent == "126" ? "image/png" : "text/html"
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime, "Content-Length": "2000000"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            // A real page may be megabytes long; the downloader must finish from the
            // head and cancel rather than waiting for this fixture's missing body/EOF.
        }
        override func stopLoading() { /* Fixture has no queued writes or body producer. */ }
    }
}
