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
        if let url = Bundle.main.resourceURL?.appendingPathComponent("ShelfIcon.icns"), let image = NSImage(contentsOf: url) {
            Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
        } else {
            Image(systemName: "square.stack.3d.up.fill").resizable().scaledToFit().foregroundStyle(Color.accentColor)
        }
    }
}
