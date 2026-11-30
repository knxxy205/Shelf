import AppKit
import SwiftUI

public enum ShelfNative {
    @MainActor public static func run() -> Never {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        fatalError("NSApplication.run returned")
    }
}

struct ShelfBrandMark: View {
    var body: some View {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("ShelfOffset.svg"), let image = NSImage(contentsOf: url) {
            Image(nsImage: image).renderingMode(.template).resizable().scaledToFit().foregroundStyle(.primary)
        } else {
            Image(systemName: "square.stack.3d.up.fill").resizable().scaledToFit().foregroundStyle(Color.accentColor)
        }
    }
}
