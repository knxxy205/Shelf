import AppKit
import ShelfCore

// Shared by the AppKit drag surface and both SwiftUI row menus.
enum ShelfItemCommand: String {
    case pin = "Pin to Shelf", unpin = "Unpin from Shelf", front = "Bring to Front"
    case copy = "Copy Image", save = "Save Image As…", open = "Open Link"
    case reveal = "Reveal in Finder", remove = "Remove from Shelf"

    var symbol: String {
        switch self {
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .front: "square.on.square"
        case .copy: "doc.on.doc"
        case .save: "square.and.arrow.down"
        case .open: "link"
        case .reveal: "folder"
        case .remove: "trash"
        }
    }
}

extension ShelfStore {
    // Each command carries the ID captured at right-click, even if selection changes while tracking.
    package func itemMenu(for entry: ShelfEntry) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func add(_ command: ShelfItemCommand, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: command.rawValue, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
            menu.addItem(item)
            return item
        }
        add(entry.isKept ? .unpin : .pin, #selector(pinFromMenu))
        if entry.isPhoto { add(.copy, #selector(copyFromMenu)).isEnabled = copyingImageID == nil }
        if entry.kind == .ownedImage { add(.save, #selector(saveFromMenu)) }
        menu.addItem(.separator())
        add(entry.kind == .webLink ? .open : .reveal, #selector(revealFromMenu))
        add(.remove, #selector(removeFromMenu))
        return menu
    }

    private func clickedEntry(_ item: NSMenuItem) -> ShelfEntry? {
        guard let id = item.representedObject as? UUID else { return nil }
        return entries.first { $0.id == id }
    }

    @objc private func pinFromMenu(_ item: NSMenuItem) {
        if let entry = clickedEntry(item) { toggleKeep(entry.id) }
    }

    @objc private func copyFromMenu(_ item: NSMenuItem) {
        guard let entry = clickedEntry(item) else { return }
        Task {
            do { try await copyImage(entry.id) }
            catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t copy image"
                alert.informativeText = "Check that the image is readable and within 20 MiB and 40 megapixels."
                if let window = NSApp.keyWindow { await alert.beginSheetModal(for: window) }
                else { alert.runModal() }
            }
        }
    }

    @objc private func saveFromMenu(_ item: NSMenuItem) {
        if let entry = clickedEntry(item) { saveImageAs(entry.id) }
    }

    @objc private func revealFromMenu(_ item: NSMenuItem) {
        if let entry = clickedEntry(item) { revealInFinder(entry) }
    }

    @objc private func removeFromMenu(_ item: NSMenuItem) {
        if let entry = clickedEntry(item) { remove(entry.id) }
    }
}
