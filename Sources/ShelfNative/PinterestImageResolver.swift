import Foundation

/// Public Pinterest photo resolution only. No browser session, script execution or API keys.
package enum PinterestImageResolver {
    package static let metadataLimit = 2 * 1024 * 1024
    private static let headClose = Array("</head>".utf8)
    private static let pinPreloadMarker = Data("pin-image-preload".utf8)
    private static let pinterestDomains = ["pinterest.com", "pinterest.co.uk", "pinterest.ca", "pinterest.fr", "pinterest.de", "pinterest.es", "pinterest.it", "pinterest.com.au", "pinterest.jp", "pinterest.co.kr", "pinterest.com.mx", "pinterest.com.br"]

    private static func isPinterestHost(_ host: String) -> Bool {
        pinterestDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    package static func isPin(_ url: URL) -> Bool {
        guard isHTTPS(url), let host = url.host?.lowercased() else { return false }
        if host == "pin.it" { return url.path.range(of: "^/[A-Za-z0-9_-]{1,128}/?$", options: .regularExpression) != nil }
        return isPinterestHost(host) && url.path.range(of: "^/pin/(?:[^/]{1,256}--)?[0-9]{1,32}/?$", options: .regularExpression) != nil
    }

    package static func allowsPageRedirect(_ url: URL) -> Bool {
        // A short-link may pass through another Pinterest path before reaching /pin/.
        guard isHTTPS(url), let host = url.host?.lowercased() else { return false }
        return host == "pin.it" || isPinterestHost(host)
    }

    package static func isImage(_ url: URL) -> Bool {
        isHTTPS(url) && url.host?.lowercased() == "i.pinimg.com"
            && url.path.range(of: "^/(originals|[0-9]{2,5}x[0-9]{0,5})/[a-fA-F0-9]{2}/[a-fA-F0-9]{2}/[a-fA-F0-9]{2}/[a-fA-F0-9]+\\.(jpg|jpeg|png|webp|gif)$", options: .regularExpression) != nil
    }

    package static func candidates(for image: URL) -> [URL] {
        guard isImage(image), var components = URLComponents(url: image, resolvingAgainstBaseURL: false) else { return [image] }
        var segments = components.path.split(separator: "/").map(String.init)
        guard segments.first != "originals" else { return [image] }
        segments[0] = "originals"
        components.path = "/" + segments.joined(separator: "/")
        // Keep the exact image hash/extension/query. Never claim this variant exists
        // until a successful response passes the ordinary raster/storage validation.
        guard let original = components.url else { return [image] }
        return [original, image]
    }

    package static func bestSource(src: String?, srcset: String?, page: URL?) -> URL? {
        func remote(_ raw: String) -> URL? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = trimmed.hasPrefix("//") ? (page?.scheme ?? "https") + ":" + trimmed : trimmed
            guard !value.isEmpty, let url = URL(string: value, relativeTo: page)?.absoluteURL,
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
                  url.user == nil, url.password == nil else { return nil }
            return url
        }
        var choices: [(URL, Double, Bool)] = []
        for entry in (srcset ?? "").split(separator: ",").prefix(32) {
            let parts = entry.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, let url = remote(String(parts[0])),
                  let suffix = parts[1].last, suffix == "w" || suffix == "x",
                  let value = Double(parts[1].dropLast()), value.isFinite, value > 0 else { continue }
            choices.append((url, value, suffix == "w"))
        }
        // Width and density descriptors cannot be compared numerically to each other.
        let widths = choices.filter { $0.2 }
        if let best = (widths.isEmpty ? choices : widths).max(by: { $0.1 < $1.1 }) { return best.0 }
        return src.flatMap(remote)
    }

    /// Scan only newly appended bytes, plus enough overlap for the closing tag.
    static func endOfHead(in data: Data, previousCount: Int = 0) -> Int? {
        let last = data.endIndex - headClose.count
        let first = max(data.startIndex, data.startIndex + previousCount - headClose.count + 1)
        guard first <= last else { return nil }
        for index in first...last where data[index] == headClose[0] {
            if headClose.indices.allSatisfy({ offset in
                let byte = data[index + offset]
                let lower = (65...90).contains(byte) ? byte + 32 : byte
                return lower == headClose[offset]
            }) { return index + headClose.count }
        }
        return nil
    }

    package static func imageInPage(_ data: Data, page: URL) -> URL? {
        guard isPin(page), data.count <= metadataLimit else { return nil }
        guard let end = endOfHead(in: data) else { return nil }
        return imageInHead(data[..<end], page: page) ?? imageInStreamedMetadata(data, page: page)
    }

    static func imageInHead(_ data: Data, page: URL) -> URL? {
        guard isPin(page), let document = inertDocument(data),
              let nodes = try? document.nodes(forXPath: "//head/meta") else { return nil }
        var images: [String: URL] = [:]
        for case let meta as XMLElement in nodes.prefix(256) {
            let key = (meta.attribute(forName: "property")?.stringValue ?? meta.attribute(forName: "name")?.stringValue ?? "").lowercased()
            guard ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src"].contains(key), images[key] == nil,
                  let image = imageURL(meta.attribute(forName: "content")?.stringValue, page: page) else { continue }
            images[key] = image
        }
        return images["og:image:secure_url"] ?? images["og:image"] ?? images["twitter:image"] ?? images["twitter:image:src"]
    }

    static func imageInStreamedMetadata(_ data: Data, page: URL) -> URL? {
        guard let expectedID = pinID(page), data.range(of: pinPreloadMarker) != nil,
              let document = inertDocument(data) else { return nil }
        // Pinterest can stream its primary metadata after </head>. HTML repair may
        // move those nodes into the head. Require the pin's own identity and an
        // exact match between its declared photo and dedicated preload. Ordinary
        // image tags/preloads (including recommendations) are not candidates.
        func attribute(_ name: String, at query: String) -> String? {
            guard let nodes = try? document.nodes(forXPath: query), nodes.count == 1,
                  let element = nodes.first as? XMLElement else { return nil }
            return element.attribute(forName: name)?.stringValue
        }
        guard let identity = attribute("content", at: "//meta[@property='og:url' and @data-app='true']"),
              let identified = URL(string: identity), pinID(identified) == expectedID,
              let image = imageURL(attribute("content", at: "//meta[@property='og:image' and @data-app='true']"), page: page),
              let preload = imageURL(attribute("href", at: "//link[@id='pin-image-preload' and @as='image' and @rel='preload']"), page: page),
              image == preload else { return nil }
        return image
    }

    private static func pinID(_ url: URL) -> String? {
        guard isPin(url), url.host?.lowercased() != "pin.it" else { return nil }
        return url.lastPathComponent.split(separator: "-").last.map(String.init)
    }

    private static func imageURL(_ raw: String?, page: URL) -> URL? {
        guard let raw, let url = URL(string: raw, relativeTo: page)?.absoluteURL, isImage(url) else { return nil }
        return url
    }

    private static func inertDocument(_ data: Data) -> XMLDocument? {
        guard data.count <= metadataLimit, let html = String(data: data, encoding: .utf8),
              html.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { return nil }
        let clean = html.replacingOccurrences(of: "<!doctype\\s+html\\s*>", with: "", options: [.regularExpression, .caseInsensitive])
        guard clean.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else { return nil }
        return try? XMLDocument(data: Data(clean.utf8), options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    }
}
