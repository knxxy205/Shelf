import Foundation
import CryptoKit
import ImageIO
import ShelfCore
import UniformTypeIdentifiers
import Darwin

/// A reference-counted lease. Only files created by this store can be removed here.
package final class OwnedArtifact: @unchecked Sendable {
    package let url: URL
    package let digest: String
    package let byteCount: Int64
    package let imageSize: ShelfImageSize?
    private let owner: OwnedArtifactStore
    fileprivate init(url: URL, digest: String, byteCount: Int64, imageSize: ShelfImageSize? = nil, owner: OwnedArtifactStore) {
        self.imageSize = imageSize
        self.url = url; self.digest = digest; self.byteCount = byteCount; self.owner = owner
    }
    // A browser may open the file after AppKit has acknowledged the drop.
    private let exportLock = NSLock()
    private var offeredFileURL = false
    package func exportFileURL() -> URL {
        exportLock.lock()
        offeredFileURL = true
        exportLock.unlock()
        return url
    }
    deinit { owner.release(url, afterExternalRead: offeredFileURL) }
}

package final class OwnedArtifactStore: @unchecked Sendable {
    package static let imageLimit: Int64 = 20 * 1024 * 1024
    package static let diskLimit: Int64 = 256 * 1024 * 1024
    package let root: URL
    private let lock = NSRecursiveLock()
    private let ownerFD: Int32
    private var unresolvedPromises: Set<UUID> = []
    private let leaseLock = NSLock()
    private let cleanupQueue = DispatchQueue(label: "app.shelf.mac.owned-cleanup", qos: .utility)
    private var leases: Set<URL> = []
    private var downloadBytes: [UUID: Int64] = [:]
    private var onLeaseChange: (@Sendable () -> Void)?
    package var hasLeases: Bool { leaseLock.lock(); defer { leaseLock.unlock() }; return !leases.isEmpty || !downloadBytes.isEmpty }
    package func trackDownload(_ id: UUID, bytes: Int64) {
        leaseLock.lock()
        let began = downloadBytes[id] == nil
        downloadBytes[id] = max(0, bytes)
        let observer = onLeaseChange
        leaseLock.unlock()
        if began { observer?() }
    }
    package func endDownload(_ id: UUID) {
        leaseLock.lock(); downloadBytes.removeValue(forKey: id); let observer = onLeaseChange; leaseLock.unlock()
        observer?()
    }
    package func setLeaseObserver(_ observer: @escaping @Sendable () -> Void) {
        leaseLock.lock(); onLeaseChange = observer; leaseLock.unlock()
    }
    private func retain(_ url: URL) {
        leaseLock.lock(); leases.insert(url); let observer = onLeaseChange; leaseLock.unlock()
        observer?()
    }
    package enum Failure: Error { case unsafeFile, invalidImage, oversized, storageFull, busy }

    package init(base: URL? = nil, cleanOrphans: Bool = true) throws {
        let fm = FileManager.default
        let identifier = Bundle.main.bundleIdentifier ?? "app.shelf.command-line"
        let namespace = identifier.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" ? String($0) : "_" }.joined()
        let base = base ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShelfOwned", isDirectory: true).appendingPathComponent(namespace, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        // Session directories carry a lock, so another running Shelf instance is never cleaned.
        for old in cleanOrphans ? ((try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []) : [] {
            guard old.lastPathComponent.hasPrefix("session-"),
                  (try? old.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { continue }
            let fd = open(old.appendingPathComponent("owner.lock").path, O_RDWR | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { try? fm.removeItem(at: old) }
            close(fd)
        }
        root = base.appendingPathComponent("session-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        ownerFD = open(root.appendingPathComponent("owner.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard ownerFD >= 0, flock(ownerFD, LOCK_EX | LOCK_NB) == 0 else { throw Failure.unsafeFile }
    }

    deinit {
        // A promise producer may still write after abandonment. Leave its session for next launch.
        if unresolvedPromises.isEmpty { try? FileManager.default.removeItem(at: root) }
        close(ownerFD)
    }

    package func quarantine() throws -> URL {
        let directory = root.appendingPathComponent("promise-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    package func markPromiseStarted(_ id: UUID) { lock.lock(); unresolvedPromises.insert(id); lock.unlock() }
    package func markPromiseFinished(_ id: UUID) { lock.lock(); unresolvedPromises.remove(id); lock.unlock() }
    package func removeQuarantine(_ directory: URL) {
        lock.lock(); defer { lock.unlock() }
        guard directory.deletingLastPathComponent() == root, directory.lastPathComponent.hasPrefix("promise-") else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    package func availableBytes(excludingDownload: UUID? = nil) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        var total: Int64 = 0
        while let url = enumerator?.nextObject() as? URL {
            guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  v.isSymbolicLink != true, v.isRegularFile == true else { continue }
            total += Int64(v.fileSize ?? 0)
        }
        leaseLock.lock()
        let pending = downloadBytes.reduce(Int64(0)) { $0 + ($1.key == excludingDownload ? 0 : $1.value) }
        leaseLock.unlock()
        return max(0, Self.diskLimit - total - pending)
    }

    package func importData(_ data: Data) throws -> OwnedArtifact {
        guard data.count <= Self.imageLimit else { throw Failure.oversized }
        lock.lock(); defer { lock.unlock() }
        guard Int64(data.count) <= availableBytes() else { throw Failure.storageFull }
        let temporary = root.appendingPathComponent("incoming-\(UUID())")
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        return try importImage(at: temporary)
    }

    /// Invoked synchronously inside the promise receiver's coordinated read callback.
    package func importImage(at source: URL, containedIn quarantine: URL? = nil) throws -> OwnedArtifact {
        lock.lock(); defer { lock.unlock() }
        if let quarantine {
            let prefix = quarantine.standardizedFileURL.path + "/"
            guard source.standardizedFileURL.path.hasPrefix(prefix), source.resolvingSymlinksInPath().path == source.standardizedFileURL.path else { throw Failure.unsafeFile }
        }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.unsafeFile }
        let size = Int64(values.fileSize ?? 0)
        guard size > 0, size <= Self.imageLimit else { throw Failure.oversized }
        guard size <= availableBytes() else { throw Failure.storageFull }
        let destination = root.appendingPathComponent("image-\(UUID())")
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: destination) } }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw Failure.unsafeFile }
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? input.close(); try? output.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try input.read(upToCount: 64 * 1024), !data.isEmpty {
            count += Int64(data.count)
            guard count <= Self.imageLimit, count <= size else { throw Failure.oversized }
            hash.update(data: data)
            try output.write(contentsOf: data)
        }
        try output.synchronize()
        guard let image = CGImageSourceCreateWithURL(destination as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(image) > 0, let identifier = CGImageSourceGetType(image),
              let type = UTType(identifier as String), type.conforms(to: .image), !type.conforms(to: .svg),
              let imageSize = Self.dimensions(of: image) else { throw Failure.invalidImage }
        let ext = type.preferredFilenameExtension ?? "img"
        let final = destination.appendingPathExtension(ext)
        try FileManager.default.moveItem(at: destination, to: final)
        keep = true
        retain(final)
        return OwnedArtifact(url: final, digest: hash.finalize().map { String(format: "%02x", $0) }.joined(), byteCount: count, imageSize: imageSize, owner: self)
    }

    private static func dimensions(of image: CGImageSource) -> ShelfImageSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return ShelfImageSize(width: rotated ? height : width, height: rotated ? width : height)
    }

    // Inspect the browser representation without decompressing it or writing a second file on ties.
    func largerRaster(_ bytes: Data, than remote: OwnedArtifact) -> OwnedArtifact? {
        guard bytes.count <= Self.imageLimit, let size = remote.imageSize,
              let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let other = Self.dimensions(of: source), other.pixels > size.pixels else { return nil }
        return try? importData(bytes)
    }

    package func webLocation(_ url: URL) throws -> OwnedArtifact {
        // Outbound drag starts on MainActor. Never wait behind a large disk import.
        guard lock.try() else { throw Failure.busy }
        defer { lock.unlock() }
        let bytes = try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
        guard Int64(bytes.count) <= availableBytes() else { throw Failure.storageFull }
        let file = root.appendingPathComponent("Link-\(UUID()).webloc")
        try bytes.write(to: file, options: .withoutOverwriting)
        retain(file)
        return OwnedArtifact(url: file, digest: url.absoluteString, byteCount: Int64(bytes.count), owner: self)
    }

    fileprivate func release(_ url: URL, afterExternalRead: Bool) {
        guard url.deletingLastPathComponent() == root else { return }
        // Deinit often runs on MainActor during Clear/Undo. Keep the lease visible
        // until actual disk cleanup ends, without blocking pointer handling.
        if afterExternalRead {
            // Count these bytes against disk capacity, but allow idle updater restarts.
            cleanupQueue.asyncAfter(deadline: .now() + 600) { [self] in
                lock.lock(); defer { lock.unlock() }
                try? FileManager.default.removeItem(at: url)
            }
        }
        cleanupQueue.async { [self] in
            if !afterExternalRead {
                lock.lock()
                try? FileManager.default.removeItem(at: url)
                lock.unlock()
            }
            leaseLock.lock(); leases.remove(url); let observer = onLeaseChange; leaseLock.unlock()
            observer?()
        }
    }
}
