import Foundation
#if canImport(ShelfNative)
import ShelfNative
#endif

enum PinterestChecks {
    private struct Failure: Error { let message: String }
    static func run() throws {
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw Failure(message: message) }
        }
        let pin = URL(string: "https://id.pinterest.com/pin/123456789/")!
        let photo = URL(string: "https://i.pinimg.com/236x/ab/cd/ef/abcdef0123456789.jpg")!
        let original = "https://i.pinimg.com/originals/ab/cd/ef/abcdef0123456789.jpg"
        try check(PinterestImageResolver.isPin(pin), "regional pin recognized")
        try check(PinterestImageResolver.isPin(URL(string: "https://www.pinterest.com/pin/photo-title--123456789/")!), "pin title slug recognized")
        try check(PinterestImageResolver.bestSource(src: "//i.pinimg.com/736x/ab/cd/ef/abcdef.jpg", srcset: nil, page: nil)?.scheme == "https", "scheme-relative fragment without page uses HTTPS")
        try check(PinterestImageResolver.isPin(URL(string: "https://pin.it/abc123")!), "short pin recognized")
        for raw in ["https://pinterest.com.example.org/pin/123/", "https://pinterest.com/collection/", "https://pinterest.com/pin/../profile/", "http://pinterest.com/pin/123/", "https://pin.it/", "https://pinterest.com:8443/pin/123/"] {
            try check(!PinterestImageResolver.isPin(URL(string: raw)!), "unrelated/unsafe pin rejected: \(raw)")
        }
        try check(PinterestImageResolver.candidates(for: photo).map(\.absoluteString) == [original, photo.absoluteString], "original before supplied fallback with identical asset hash")
        try check(PinterestImageResolver.candidates(for: URL(string: original)!).count == 1, "original not downloaded twice")
        let unrelated = URL(string: "https://example.org/236x/ab/cd/ef/abcdef.jpg")!
        try check(PinterestImageResolver.candidates(for: unrelated) == [unrelated], "unrelated hosts never rewritten")
        let best = PinterestImageResolver.bestSource(src: photo.absoluteString, srcset: "https://i.pinimg.com/474x/ab/cd/ef/abcdef.jpg 474w, https://i.pinimg.com/1200x/ab/cd/ef/abcdef.jpg 1200w", page: pin)
        try check(best?.path.hasPrefix("/1200x/") == true, "largest responsive width preferred over small src")
        let density = PinterestImageResolver.bestSource(src: nil, srcset: "/small.jpg 1x, /large.jpg 3x, /medium.jpg 2x", page: pin)
        try check(density?.path == "/large.jpg", "highest density and relative URL supported")
        try check(PinterestImageResolver.bestSource(src: "javascript:alert(1)", srcset: nil, page: pin) == nil, "script URL rejected")
        try check(PinterestImageResolver.bestSource(src: photo.absoluteString, srcset: "https://example.org/x.jpg NaNw", page: pin) == photo, "invalid responsive descriptor ignored")
        let html = "<!doctype html><html><head><meta property='og:image' content='\(photo.absoluteString)?a=1&amp;b=2'></head><body><script>ignored()</script></body></html>"
        let image = PinterestImageResolver.imageInPage(Data(html.utf8), page: pin)
        try check(image?.absoluteString == photo.absoluteString + "?a=1&b=2", "only inert public metadata read with entity decoding")
        try check(PinterestImageResolver.imageInPage(Data(html.utf8), page: unrelated) == nil, "unrelated page metadata rejected")
        try check(PinterestImageResolver.imageInPage(Data("<!DOCTYPE x [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><head><meta property='og:image' content='&x;'></head>".utf8), page: pin) == nil, "entity declarations rejected")
        try check(PinterestImageResolver.imageInPage(Data(repeating: 32, count: PinterestImageResolver.metadataLimit + 1), page: pin) == nil, "oversize page rejected before parsing")
        try check(PinterestImageResolver.imageInPage(Data("<html><head><meta property='og:image' content='https://example.org/photo.jpg'></head></html>".utf8), page: pin) == nil, "metadata cannot select unrelated CDN")
        print("PASS: Pinterest pin/short-link recognition, original/fallback ordering, responsive resolution, bounded inert metadata and host/declaration rejection")
    }
}
