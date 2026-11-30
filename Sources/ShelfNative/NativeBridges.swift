import AppKit
import QuickLookThumbnailing
import ShelfCore
import SwiftUI
import UniformTypeIdentifiers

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
        let type = isDirectory ? UTType.folder : UTType(filenameExtension: url.pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

@MainActor
final class ThumbnailService {
    private struct Job {
        let id: UUID
        let access: ShelfFileAccess
    }

    private var active: (id: UUID, token: UUID, request: QLThumbnailGenerator.Request)?
    private var pending: [Job] = []
    private var completion: ((UUID, NSImage?) -> Void)?

    func update(entries: [ShelfEntry], access: [UUID: ShelfFileAccess], completion: @escaping (UUID, NSImage?) -> Void) {
        self.completion = completion
        if let active, !entries.contains(where: { $0.id == active.id }) { cancelActive() }
        pending = entries.compactMap { entry in
            guard active?.id != entry.id, let fileAccess = access[entry.id], !entry.isDirectory else { return nil }
            return Job(id: entry.id, access: fileAccess)
        }
        startNext()
    }

    private func startNext() {
        guard active == nil, !pending.isEmpty else { return }
        let job = pending.removeFirst()
        let token = UUID()
        let request = QLThumbnailGenerator.Request(
            fileAt: job.access.url,
            size: CGSize(width: 96, height: 86),
            scale: min(3, NSScreen.screens.map(\.backingScaleFactor).max() ?? 2),
            representationTypes: .thumbnail
        )
        active = (job.id, token, request)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { @Sendable [weak self, access = job.access] representation, _ in
            // Quick Look invokes this closure on its own queue. Only the CGImage crosses to MainActor.
            let image = representation?.cgImage
            withExtendedLifetime(access) {}
            Task { @MainActor [weak self] in
                guard let self, let active = self.active, active.token == token else { return }
                self.active = nil
                self.completion?(active.id, image.map { NSImage(cgImage: $0, size: .zero) })
                self.startNext()
            }
        }
    }

    private func cancelActive() {
        guard let active else { return }
        self.active = nil
        QLThumbnailGenerator.shared.cancel(active.request)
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
        registerForDraggedTypes([.fileURL])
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

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let valid = canCopy(sender)
        onHover?(valid)
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { onHover?(false) }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        canCopy(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { draggingExited(sender) }
        guard canCopy(sender) else { return false }
        let urls = fileURLs(from: sender.draggingPasteboard)
        return !urls.isEmpty && onDrop?(urls) == true
    }

    private func canCopy(_ sender: any NSDraggingInfo) -> Bool {
        // AppKit routes file-URL drags here through registerForDraggedTypes.
        // Requesting the payload while hovering can block on the source app.
        !(sender.draggingSource is OutboundDragSourceView) && sender.draggingSourceOperationMask.contains(.copy)
    }

    private func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}

package enum ShelfDragSelection {
    case all, front

    @MainActor
    package func entries(in store: ShelfStore) -> [ShelfEntry] {
        switch self {
        case .all: store.entries
        case .front: store.frontEntry.map { [$0] } ?? []
        }
    }

    @MainActor
    package static func dragItems(for entries: [ShelfEntry], at point: NSPoint = .zero) -> [NSDraggingItem] {
        entries.enumerated().map { index, entry in
            let item = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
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

    override func mouseDown(with event: NSEvent) {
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
        let items = ShelfDragSelection.dragItems(for: entries, at: convert(event.locationInWindow, from: nil))
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .move : .generic
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let activeSessionID else { return }
        self.activeSessionID = nil
        store?.finishOutbound(sessionID: activeSessionID, operation: operation)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
