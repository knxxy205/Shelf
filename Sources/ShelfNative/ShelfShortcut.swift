import AppKit
import Carbon.HIToolbox

package struct ShelfShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    package static let standard = ShelfShortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey), keyLabel: "S")!
    private static let requiredModifiers = UInt32(controlKey | optionKey | cmdKey)
    private static let allowedModifiers = requiredModifiers | UInt32(shiftKey)

    private init?(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        guard keyCode < 128, modifiers & ~Self.allowedModifiers == 0,
              modifiers & Self.requiredModifiers != 0, keyLabel.count == 1,
              keyLabel.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(.punctuationCharacters).union(.symbols).contains($0) }) else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        guard let key = (event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers), !key.isEmpty else { return nil }
        let uppercaseKey = key.uppercased()
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyLabel: uppercaseKey.count == 1 ? uppercaseKey : key)
    }

    package static func restore(from data: Data?) -> ShelfShortcut {
        guard let data, let stored = try? JSONDecoder().decode(Self.self, from: data) else { return .standard }
        return Self(keyCode: stored.keyCode, modifiers: stored.modifiers, keyLabel: stored.keyLabel) ?? .standard
    }

    func matches(_ other: Self) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    var displayName: String {
        let keys: [(UInt32, String)] = [(UInt32(controlKey), "⌃"), (UInt32(optionKey), "⌥"),
                                        (UInt32(shiftKey), "⇧"), (UInt32(cmdKey), "⌘")]
        return keys.compactMap { modifiers & $0.0 != 0 ? $0.1 : nil }.joined() + " " + keyLabel
    }
}
