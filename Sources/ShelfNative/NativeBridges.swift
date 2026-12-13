import AppKit
import QuickLookThumbnailing
import ShelfCore
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

final class ShelfFileAccess: Sendable {
    let url: URL
    private let holdsScope: Bool

    init(_ url: URL) {
        self.url = url
        holdsScope = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if holdsScope { url.stopAccessingSecurityScopedResource() }
    }
}

extension ShelfEntry {
    @MainActor var fileTypeIcon: NSImage {
        if kind == .webLink { return NSWorkspace.shared.icon(for: .internetLocation) }
        let type = isDirectory ? UTType.folder : UTType(filenameExtension: url.pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

@MainActor
final class ThumbnailService {
    private struct Job {
        let id: UUID
        let access: ShelfFileAccess?
        let artifact: OwnedArtifact?
        let maxPixels: Int
        var url: URL { artifact?.url ?? access!.url }
    }

    private var active: (id: UUID, maxPixels: Int, token: UUID, request: QLThumbnailGenerator.Request?)?
    private lazy var imageQueue = DispatchQueue(label: "app.shelf.mac.image-preview", qos: .utility, autoreleaseFrequency: .workItem)
    private var outstanding: Set<UUID> = []
    var hasWork: Bool { !outstanding.isEmpty || active != nil }
    var onActivityChange: (() -> Void)?
    private var pending: [Job] = []
    private var completion: ((UUID, Int, NSImage?, Int) -> Void)?

    func update(entries: [ShelfEntry], maxPixelsByID: [UUID: Int], access: [UUID: ShelfFileAccess], artifacts: [UUID: OwnedArtifact], completion: @escaping (UUID, Int, NSImage?, Int) -> Void) {
        self.completion = completion
        if let active, maxPixelsByID[active.id] != active.maxPixels || !entries.contains(where: { $0.id == active.id }) { cancelActive() }
        pending = entries.compactMap { entry in
            guard active?.id != entry.id, !entry.isDirectory, entry.kind != .webLink,
                  let maxPixels = maxPixelsByID[entry.id],
                  access[entry.id] != nil || artifacts[entry.id] != nil else { return nil }
            return Job(id: entry.id, access: access[entry.id], artifact: artifacts[entry.id], maxPixels: maxPixels)
        }
        startNext()
    }

    private func startNext() {
        guard active == nil, outstanding.isEmpty, !pending.isEmpty else { return }
        let job = pending.removeFirst()
        let token = UUID()
        let isPDF = job.url.pathExtension.lowercased() == "pdf"
        if job.artifact != nil || isPDF {
            outstanding.insert(token)
            active = (job.id, job.maxPixels, token, nil)
            onActivityChange?()
            imageQueue.async { [weak self, job] in
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                let source = isPDF ? nil : CGImageSourceCreateWithURL(job.url as CFURL, options)
                let image = isPDF ? ShelfMedia.firstPage(job.url, maxPixels: job.maxPixels) : source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: job.maxPixels,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary) }
                Task { @MainActor [weak self, job] in
                    withExtendedLifetime(job) {}
                    self?.finished(id: job.id, maxPixels: job.maxPixels, token: token, image: image)
                }
            }
            return
        }
        // A local file needs the same pixel budget as its browser counterpart.
        let scale = min(3, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2)
        let side = min(96, CGFloat(job.maxPixels) / scale)
        let request = QLThumbnailGenerator.Request(
            fileAt: job.url,
            size: CGSize(width: side, height: min(side, 86)),
            scale: scale,
            representationTypes: .thumbnail
        )
        active = (job.id, job.maxPixels, token, request)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable [weak self, job] representation, _ in
            // Quick Look invokes this closure on its own queue. Only the CGImage crosses to MainActor.
            let image = representation?.cgImage
            withExtendedLifetime(job.access) {}
            Task { @MainActor [weak self] in
                self?.finished(id: job.id, maxPixels: job.maxPixels, token: token, image: image)
            }
        }
    }

    private func finished(id: UUID, maxPixels: Int, token: UUID, image: CGImage?) {
        outstanding.remove(token)
        if active?.token == token {
            active = nil
            let cost = image.map { $0.bytesPerRow.multipliedReportingOverflow(by: $0.height) }
            if let image, let cost, !cost.overflow {
                completion?(id, maxPixels, NSImage(cgImage: image, size: .zero), cost.partialValue)
            } else {
                completion?(id, maxPixels, nil, 0)
            }
        }
        startNext()
        onActivityChange?()
    }

    private func cancelActive() {
        guard let active else { return }
        self.active = nil
        if let request = active.request { QLThumbnailGenerator.shared.cancel(request) }
    }

    func cancelAll() {
        pending.removeAll(keepingCapacity: false)
        completion = nil
        cancelActive()
    }
}

struct PanelMoveSurface: NSViewRepresentable {
    let onDragStart: () -> Void

    func makeNSView(context: Context) -> PanelMoveView { PanelMoveView() }

    func updateNSView(_ view: PanelMoveView, context: Context) { view.onDragStart = onDragStart }
}

final class PanelMoveView: NSView {
    var onDragStart: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        onDragStart?()
        window.performDrag(with: event)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

struct ShelfTrashTarget: NSViewRepresentable {
    let store: ShelfStore
    @Binding var isTargeted: Bool

    func makeNSView(context: Context) -> ShelfTrashView {
        ShelfTrashView(frame: .zero)
    }

    func updateNSView(_ view: ShelfTrashView, context: Context) {
        view.store = store
        view.onHover = { [binding = $isTargeted] value in
            if binding.wrappedValue != value { binding.wrappedValue = value }
        }
    }
}

final class ShelfTrashView: NSView {
    weak var store: ShelfStore?
    var onHover: ((Bool) -> Void)?
    private var clickOrigin: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .URL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        clickOrigin = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        defer { clickOrigin = nil }
        let point = event.locationInWindow
        guard let clickOrigin, hypot(point.x - clickOrigin.x, point.y - clickOrigin.y) < 5,
              bounds.contains(convert(point, from: nil)),
              let store, let entry = store.frontEntry else { return }
        store.remove(entry.id)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = matchingSession(sender) != nil
        onHover?(accepted)
        return accepted ? .generic : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { onHover?(false) }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        matchingSession(sender) != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { onHover?(false) }
        guard let sessionID = matchingSession(sender) else { return false }
        return store?.acceptDiscardDrop(sessionID: sessionID) == true
    }

    private func matchingSession(_ sender: any NSDraggingInfo) -> UUID? {
        guard let store, let source = sender.draggingSource as? OutboundDragSourceView,
              source.store === store, let sessionID = source.activeSessionID,
              sender.draggingSourceOperationMask.contains(.generic),
              store.canDiscardOutbound(sessionID: sessionID) else { return nil }
        return sessionID
    }
}

final class DropReceiverView: NSView {
    var onHover: ((Bool) -> Void)?
    var onDrop: (([URL]) -> Bool)?
    var onBrowserDrop: (([BrowserDropPayload]) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(BrowserDropPayload.readableTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        BrowserDragDiagnostics.recordDestination(sender, label: "entered")
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = incomingOperation(sender)
        onHover?(!operation.isEmpty)
        return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { onHover?(false) }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !incomingOperation(sender).isEmpty
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { draggingExited(sender) }
        guard !incomingOperation(sender).isEmpty else { return false }
        if let onBrowserDrop {
            let payloads = BrowserDropPayload.read(sender.draggingPasteboard)
            let accepted = !payloads.isEmpty && onBrowserDrop(payloads)
            BrowserDragDiagnostics.recordDestination(sender, label: accepted ? "accepted" : "rejected")
            return accepted
        }
        let urls = fileURLs(from: sender.draggingPasteboard)
        return !urls.isEmpty && onDrop?(urls) == true
    }

    private func incomingOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !(sender.draggingSource is OutboundDragSourceView) else { return [] }
        let offered = sender.draggingSourceOperationMask
        if offered.contains(.copy) { return .copy }
        // Some linked photos offer only Link. Inspect declarations, never payload bytes, during hover.
        if offered.contains(.link), let types = sender.draggingPasteboard.types,
           !types.contains(.fileURL),
           !BrowserDropPayload.webURLTypes.isDisjoint(with: types) || types.contains(.html) { return .link }
        return []
    }

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}

package enum ShelfDragSelection {
    case all, front, row(UUID)

    @MainActor
    package func entries(in store: ShelfStore) -> [ShelfEntry] {
        switch self {
        case .all: store.entries
        case .front: store.frontEntry.map { [$0] } ?? []
        case .row(let id): store.entries.filter { $0.id == id }
        }
    }

    @MainActor
    package static func dragItems(for entries: [ShelfEntry], at point: NSPoint = .zero, linkExports: [UUID: OwnedArtifact] = [:], imageArtifacts: [UUID: OwnedArtifact] = [:]) -> [NSDraggingItem] {
        entries.enumerated().map { index, entry in
            let writer: any NSPasteboardWriting
            if entry.kind == .webLink, let artifact = linkExports[entry.id] {
                writer = LinkPasteboardWriter(url: entry.url, artifact: artifact)
            } else if let artifact = imageArtifacts[entry.id] {
                writer = OwnedImagePasteboardWriter(artifact: artifact)
            } else { writer = entry.url as NSURL }
            let item = NSDraggingItem(pasteboardWriter: writer)
            if index == 0 {
                let image = entries.count == 1 ? entry.fileTypeIcon : groupPreview(count: entries.count)
                let width: CGFloat = entries.count == 1 ? 40 : 76
                let height: CGFloat = entries.count == 1 ? 40 : 30
                let frame = NSRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
                item.setDraggingFrame(frame, contents: image)
            } else {
                item.setDraggingFrame(NSRect(x: point.x, y: point.y, width: 1, height: 1), contents: nil)
            }
            return item
        }
    }

    @MainActor
    private static func groupPreview(count: Int) -> NSImage {
        let size = NSSize(width: 76, height: 30)
        return NSImage(size: size, flipped: false) { rect in
            NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.97).setFill()
            let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
            pill.fill()
            NSColor.white.withAlphaComponent(0.32).setStroke()
            pill.stroke()
            let label = NSAttributedString(string: "\(count) items", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ])
            let textSize = label.size()
            label.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            return true
        }
    }
}

/// Both export paths can fulfill a Finder file promise.
/// The provider strongly owns its delegate (AppKit's delegate property is weak).
package class ArtifactPromiseWriter: NSFilePromiseProvider {
    package let artifact: OwnedArtifact
    private let fulfillment: ArtifactPromiseDelegate
    package init(artifact: OwnedArtifact) {
        self.artifact = artifact
        fulfillment = ArtifactPromiseDelegate(artifact: artifact)
        super.init()
        fileType = UTType(filenameExtension: artifact.url.pathExtension)?.identifier ?? UTType.data.identifier
        delegate = fulfillment
    }
}

private final class ArtifactPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    let artifact: OwnedArtifact
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    init(artifact: OwnedArtifact) { self.artifact = artifact }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType type: String) -> String {
        artifact.url.pathExtension == "webloc" ? "Shelf Link.webloc" : "Shelf Image.\(artifact.url.pathExtension)"
    }
    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        // Only the destination supplied by AppKit is written. copyItem refuses overwrites.
        do { try FileManager.default.copyItem(at: artifact.url, to: url); completionHandler(nil) }
        catch { completionHandler(error) }
    }
}

package final class OwnedImagePasteboardWriter: ArtifactPromiseWriter {
    package override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.fileURL] + super.writableTypes(for: pasteboard).filter { $0 != .fileURL }
    }

    package override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL { return artifact.exportFileURL().absoluteString }
        return super.pasteboardPropertyList(forType: type)
    }
}

package final class LinkPasteboardWriter: ArtifactPromiseWriter {
    let url: URL
    package init(url: URL, artifact: OwnedArtifact) { self.url = url; super.init(artifact: artifact) }
    package override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.URL] + super.writableTypes(for: pasteboard)
    }
    package override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .URL ? url.absoluteString : super.pasteboardPropertyList(forType: type)
    }
}

struct OutboundDragSurface: NSViewRepresentable {
    let selection: ShelfDragSelection
    let store: ShelfStore
    let onClick: () -> Void

    func makeNSView(context: Context) -> OutboundDragSourceView { OutboundDragSourceView() }

    func updateNSView(_ view: OutboundDragSourceView, context: Context) {
        view.selection = selection
        view.store = store
        view.onClick = onClick
    }
}

final class OutboundDragSourceView: NSView, NSDraggingSource {
    var selection: ShelfDragSelection = .all
    weak var store: ShelfStore?
    var onClick: (() -> Void)?
    private var mouseDownPoint: NSPoint?
    private(set) var activeSessionID: UUID?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let store else { return nil }
        let entry: ShelfEntry?
        switch selection {
        case .row(let id): entry = store.entries.first { $0.id == id }
        case .front, .all: entry = store.frontEntry
        }
        return entry.map { store.itemMenu(for: $0) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            mouseDownPoint = nil
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            return
        }
        mouseDownPoint = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard mouseDownPoint != nil, activeSessionID == nil,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard activeSessionID == nil, let mouseDownPoint,
              hypot(event.locationInWindow.x - mouseDownPoint.x, event.locationInWindow.y - mouseDownPoint.y) >= 4,
              let store else { return }
        let entries = selection.entries(in: store)
        guard let snapshot = store.beginOutbound(entryIDs: entries.map(\.id)) else { return }
        self.mouseDownPoint = nil
        activeSessionID = snapshot.sessionID
        let exports = store.exportArtifacts(for: snapshot.sessionID)
        let items = ShelfDragSelection.dragItems(for: entries, at: convert(event.locationInWindow, from: nil), linkExports: exports, imageArtifacts: exports)
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        guard context == .outsideApplication else { return .generic }
        guard let activeSessionID, let store else { return [] }
        return store.externalDragOperations(for: activeSessionID)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let activeSessionID else { return }
        self.activeSessionID = nil
        store?.finishOutbound(sessionID: activeSessionID, operation: operation)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
