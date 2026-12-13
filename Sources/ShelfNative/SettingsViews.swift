import AppKit
import Carbon.HIToolbox
import ShelfCore
import SwiftUI

struct SettingsRootView: View {
    @ObservedObject var store: ShelfStore
    @ObservedObject var launchAtLogin: LaunchAtLoginSettings
    @ObservedObject var updates: UpdateController

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 4) {
                ForEach(SettingsSection.allCases) { section in
                    let selected = section == store.settingsSection
                    Button { store.settingsSection = section } label: {
                        HStack(spacing: 8) {
                            Image(systemName: section.symbol).frame(width: 16)
                                .accessibilityHidden(true)
                            Text(section.title).lineLimit(1)
                        }
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(selected ? Color.accentColor.opacity(0.20) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 16)
            .frame(width: 152)
            Rectangle().fill(store.theme.divider).frame(width: 1)
            ScrollView {
                Group {
                    switch store.settingsSection {
                    case .general: general
                    case .appearance: appearance
                    case .shortcuts: ShortcutSettingsView(store: store)
                    case .about: about
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(store.theme.canvas.ignoresSafeArea())
        .environment(\.colorScheme, store.theme.colorScheme)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 19) {
            SettingsHeading("General", detail: "Control when Shelf opens, what it shows, and when it closes.")
            SettingsGroup("Shelf behavior", theme: store.theme) {
                LaunchAtLoginRow(setting: launchAtLogin)
                Divider()
                Toggle(isOn: $store.menuBarVisible) {
                    SettingLabel("Show in menu bar", detail: store.canHideMenuBar
                        ? "Keep Open Shelf, Settings, and Quit within reach."
                        : "An active shortcut is required to hide the menu bar icon.")
                }
                .disabled(!store.canHideMenuBar)
                Divider()
                Toggle(isOn: $store.hideWhenEmpty) {
                    SettingLabel("Hide when empty", detail: "Close after the last file is moved or removed. Clear All always closes Shelf.")
                }
                Divider()
                Toggle(isOn: $store.showFilePreviews) {
                    SettingLabel("File thumbnails", detail: "Show previews on the front and two photo cards behind it, plus visible browser photos in Shelf Items.")
                }
            }
            SettingsGroup("Drag gesture", theme: store.theme) {
                Toggle(isOn: $store.shakeEnabled) {
                    SettingLabel("Shake to open Shelf", detail: store.shakeEnabled && !store.shakeMonitoring
                        ? "Monitoring is stopped. Check Enable Shelf in the menu bar; Open Shelf remains available."
                        : "Shake while dragging a file in Finder, or a link or photo from a browser that provides a compatible drag format.")
                }
                Divider()
                Picker("Sensitivity", selection: $store.shakeSensitivity) {
                    ForEach(ShakeSensitivity.allCases) { sensitivity in
                        Text(sensitivity.title).tag(sensitivity)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!store.shakeEnabled)
                Text("High responds to smaller, slower movements.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            updateSettings
        }
    }

    private var updateSettings: some View {
        SettingsGroup("Updates", theme: store.theme) {
            Toggle(isOn: Binding(get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) })) {
                SettingLabel("Automatically check for updates", detail: "Check periodically. You choose when to download, install, and restart.")
            }
            .disabled(!updates.isConfigured)
            Divider()
            HStack(alignment: .center, spacing: 12) {
                Text(updates.status)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Update status: \(updates.status)")
                Spacer(minLength: 0)
                Button(updates.updateAvailable ? "View Update…" : "Check for Updates…") {
                    updates.checkForUpdates()
                }
                .disabled(!updates.canCheck)
            }
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 19) {
            SettingsHeading("Appearance", detail: "System follows the appearance set in macOS.")
            SettingsGroup("Theme", theme: store.theme) {
                Picker("Theme", selection: $store.appearancePreference) {
                    Text("System").tag(ShelfAppearancePreference.system)
                    Text("Light").tag(ShelfAppearancePreference.light)
                    Text("Dark").tag(ShelfAppearancePreference.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            AppearancePreview(theme: store.theme)
                .frame(height: 210)
                .accessibilityHidden(true)
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 15) {
                ShelfBrandMark()
                    .frame(width: 68, height: 68)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Shelf").font(.system(size: 27, weight: .bold))
                    Text(versionLabel).font(.callout).foregroundStyle(.secondary)
                }
            }
            if appVersion == "0.1.7" {
                SettingsGroup("What’s New in 0.1.7", theme: store.theme) {
                    helpRow("Shelf Items", "Drag a row directly to another app. Right-click a card or row to pin it for repeated drops, unpin it, or copy a photo. PDFs show their first page.", symbol: "list.bullet")
                    Divider()
                    helpRow("Browser photos", "Shelf checks available image sources and shows the imported pixel dimensions. If a site only shares a preview, drag the original file from Finder.", symbol: "photo")
                    Divider()
                    helpRow("Export photos", "Drag files or photos to a compatible app. Save Image As… keeps the imported file at its full resolution.", symbol: "square.and.arrow.up")
                    Divider()
                    helpRow("Menus and memory", "The ••• menu uses the same icons as right-click. Shelf reuses card previews in the list and loads menu controls on demand.", symbol: "menubar.rectangle")
                }
            } else if appVersion == "0.1.6" {
                SettingsGroup("What’s New in 0.1.6", theme: store.theme) {
                    helpRow("Shelf Items and cards", "The front card fits the whole image. Photo cards behind it use the same layout with a cropped preview that fills the photo area. Visible browser photos also get thumbnails in Shelf Items.", symbol: "photo.on.rectangle")
                    Divider()
                    helpRow("Drag gesture", "Shake to open Shelf on compatible browser drags. Shelf recognizes standard web links, images, and Safari’s link format.", symbol: "cursorarrow.motionlines")
                    Divider()
                    helpRow("Photo imports", "Shelf tries the best available public Pinterest photo first, then uses the image supplied with the same drag if available. Import messages explain what to try when a photo can’t be added.", symbol: "tray.and.arrow.down")
                    Divider()
                    helpRow("Appearance and menu bar", "System follows macOS appearance. The menu bar switch now shows Shelf’s status on one line.", symbol: "circle.lefthalf.filled")
                }
            }
            updateSettings
            Text("Stage files, web links, and browser images temporarily while you move between apps.")
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SettingsGroup("Using Shelf", theme: store.theme) {
                helpRow("Stage items", "Open Shelf from the menu bar or shortcut, then drop files, web links, or browser images. Pinterest photo links try the best available public image; other page links stay links unless the browser supplies an image.", symbol: "tray.and.arrow.down")
                Divider()
                helpRow("Move or copy", "Local files support Copy for uploads and Move for file transfers. Links, imported images, and mixed stacks use Copy. When the destination accepts the drop, those cards leave Shelf. Cancelling keeps them here.", symbol: "arrow.up.right.square")
                Divider()
                helpRow("Clear the shelf", "Clear All drops every reference and closes the panel. Trash offers Undo for removed items. Your files stay in place when you clear or remove them.", symbol: "trash")
            }
            Text("Items stay for the current session. Preferences are saved on this Mac. Turn off Enable Shelf in the menu bar to pause shake and the global shortcut without clearing your items.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private var versionLabel: String {
        let version = appVersion
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let version, let build { return "Version \(version) (\(build))" }
        return version.map { "Version \($0)" } ?? "Development build"
    }

    private func helpRow(_ title: String, _ detail: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 19)
                .accessibilityHidden(true)
            SettingLabel(title, detail: detail)
        }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, shortcuts, about
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }
}

private struct SettingsHeading: View {
    let title: String
    let detail: String

    init(_ title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SettingsGroup<Content: View>: View {
    let title: String
    let theme: ShelfTheme
    @ViewBuilder let content: () -> Content

    init(_ title: String, theme: ShelfTheme, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.theme = theme
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 11, content: content)
                .toggleStyle(.switch)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(theme.divider) }
        }
    }
}

struct LaunchAtLoginRow: View {
    @ObservedObject var setting: LaunchAtLoginSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { setting.isEnabled }, set: { setting.setEnabled($0) })) {
                SettingLabel("Launch at Login", detail: setting.detail)
            }
            .disabled(!setting.canToggle)

            if setting.status == .requiresApproval {
                HStack {
                    Button("Open Login Items") { setting.openLoginItems() }
                    Button("Remove Login Item") { setting.setEnabled(false) }
                }
            } else if setting.errorMessage != nil {
                Button("Open Login Items") { setting.openLoginItems() }
            }

            if let error = setting.errorMessage {
                Text(error).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingLabel: View {
    let title: String
    let detail: String

    init(_ title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AppearancePreview: View {
    let theme: ShelfTheme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Shelf").font(.system(size: 9, weight: .semibold))
                    Text("3 files").font(.system(size: 7)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "square.stack").font(.system(size: 9))
            }
            .padding(.horizontal, 9).frame(height: 27)
            divider
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(theme.inset).strokeBorderOverlay(theme.divider, radius: 5)
                    .frame(width: 47, height: 62).rotationEffect(.degrees(-10)).offset(x: -14, y: -3)
                RoundedRectangle(cornerRadius: 5).fill(theme.inset).strokeBorderOverlay(theme.divider, radius: 5)
                    .frame(width: 47, height: 62).rotationEffect(.degrees(10)).offset(x: 14, y: -1)
                VStack(alignment: .leading, spacing: 3) {
                    Image(systemName: "photo")
                        .font(.system(size: 16)).foregroundStyle(Color.accentColor)
                        .frame(width: 37, height: 34)
                        .background(theme.inset, in: RoundedRectangle(cornerRadius: 3))
                    Text("Photo.png").font(.system(size: 6, weight: .semibold))
                }
                .frame(width: 47, height: 62)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 5))
                .strokeBorderOverlay(theme.divider, radius: 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            divider
            HStack {
                Text("Clear All").foregroundStyle(.secondary)
                Spacer()
                Text("Drag One Out").fontWeight(.semibold).foregroundStyle(Color.accentColor)
            }
            .font(.system(size: 7)).padding(.horizontal, 9).frame(height: 23)
        }
        .frame(width: 125, height: 132)
        .background(theme.canvas, in: RoundedRectangle(cornerRadius: 8))
        .strokeBorderOverlay(theme.divider, radius: 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.inset, in: RoundedRectangle(cornerRadius: 8))
        .environment(\.colorScheme, theme.colorScheme)
    }

    private var divider: some View {
        Rectangle().fill(theme.divider).frame(height: 1).padding(.horizontal, 8)
    }
}

private extension View {
    func strokeBorderOverlay(_ color: Color, radius: CGFloat) -> some View {
        overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(color).allowsHitTesting(false) }
    }
}

private struct ShortcutSettingsView: View {
    @ObservedObject var store: ShelfStore
    @State private var recording = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            SettingsHeading("Shortcuts", detail: "Open or hide Shelf from any app using a global shortcut.")
            SettingsGroup("Open Shelf", theme: store.theme) {
                Toggle(isOn: $store.hotkeyEnabled) {
                    SettingLabel("Enable global shortcut", detail: "The menu bar remains available if this is turned off.")
                }
                Divider()
                HStack(spacing: 8) {
                    Text("Shortcut").font(.system(size: 13, weight: .medium))
                    Spacer()
                    if recording {
                        Text("Press shortcut…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .background { ShortcutCapture(onKey: capture) }
                        Button("Cancel") { stopRecording() }
                    } else {
                        Text(store.shortcut.displayName).font(.system(.body, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(store.theme.inset, in: RoundedRectangle(cornerRadius: 5))
                        Button("Change") {
                            error = nil
                            store.isRecordingShortcut = true
                            recording = true
                        }
                        .disabled(!store.hotkeyEnabled)
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(error ?? statusText)
                        .font(.system(size: 11)).foregroundStyle(error == nil ? Color.secondary : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Reset") { setShortcut(.standard) }
                        .disabled(!store.hotkeyEnabled || recording || (store.shortcut == .standard && store.canHideMenuBar))
                }
            }
        }
        .onDisappear { stopRecording() }
        .onChange(of: store.hotkeyEnabled) { _, enabled in
            if !enabled { stopRecording() }
        }
    }

    private var statusText: String {
        if recording { return "Include Command, Control, or Option. Press Escape to cancel." }
        if store.hotkeyEnabled && !store.canHideMenuBar { return "This shortcut is unavailable. Choose another or open Shelf from the menu bar." }
        return "Default: \(ShelfShortcut.standard.displayName)"
    }

    private func capture(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) { stopRecording(); return }
        guard !event.isARepeat else { return }
        guard let candidate = ShelfShortcut(event: event) else {
            error = "Press a printable key with Command, Control, or Option."
            return
        }
        setShortcut(candidate)
    }

    private func setShortcut(_ candidate: ShelfShortcut) {
        if store.replaceShortcut(with: candidate) { stopRecording() }
        else { error = "\(candidate.displayName) is unavailable. The previous shortcut is still saved." }
    }

    private func stopRecording() {
        store.isRecordingShortcut = false
        recording = false
        error = nil
    }
}

private struct ShortcutCapture: NSViewRepresentable {
    let onKey: (NSEvent) -> Void

    func makeNSView(context: Context) -> ShortcutCaptureView { ShortcutCaptureView() }
    func updateNSView(_ view: ShortcutCaptureView, context: Context) { view.onKey = onKey }
}

private final class ShortcutCaptureView: NSView {
    var onKey: ((NSEvent) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func keyDown(with event: NSEvent) { onKey?(event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        onKey?(event)
        return true
    }
}
