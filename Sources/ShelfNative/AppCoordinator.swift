import AppKit
import Carbon.HIToolbox
import OSLog
import ShelfCore
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = ShelfStore()
    private let panelLog = Logger(subsystem: "app.shelf.mac", category: "panel")
    private var statusItem: NSStatusItem?
    private var shelfPanel: ShelfPanel?
    private var manuallyPlaced = false
    private var panelDragStart: NSPoint?
    private var settingsWindow: NSWindow?
    private lazy var launchAtLogin = LaunchAtLoginSettings()
    private var onboardingWindow: NSWindow?
    private var hotKey: HotKeyRegistration?
    private var nextHotKeyID: UInt32 = 0
    private lazy var shakeMonitor = ShakeMonitor { [weak self] in
        guard let self else { return false }
        self.showPanel(nearPointer: true)
        return self.shelfPanel?.isVisible == true
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        installMenuBarItem()
        store.onShakePreferenceChange = { [weak self] in self?.updateShakeMonitor() }
        store.onShortcutPreferenceChange = { [weak self] in self?.updateHotKey() }
        store.onShortcutReplacement = { [weak self] shortcut in self?.registerHotKey(shortcut) == true }
        store.onThemeChange = { [weak self] theme in self?.applyTheme(theme) }
        updateHotKey()
        shakeMonitor.shouldSample = { [weak self] in self?.shelfPanel?.isVisible != true }
        updateShakeMonitor()
        store.onMenuBarVisibilityChange = { [weak self] isVisible in
            self?.statusItem?.isVisible = isVisible
        }
        statusItem?.isVisible = store.menuBarVisible
        if store.onboardingCompleted {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showOnboarding()
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKey?.invalidate()
        hotKey = nil
        shakeMonitor.stop()
        shelfPanel?.orderOut(nil)
        store.hideDidOccur()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if onboardingWindow != nil || !store.onboardingCompleted { showOnboarding() } else { showPanel() }
        return false
    }

    private func installMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "tray.2.fill", accessibilityDescription: "Shelf")
        item.button?.toolTip = "Shelf"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open Shelf", action: #selector(openShelf), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "About Shelf", action: #selector(openAbout), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Shelf", action: #selector(quitShelf), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        item.menu = menu
        statusItem = item
    }

    private func updateHotKey() {
        if store.hotkeyEnabled {
            if hotKey == nil {
                _ = registerHotKey(store.shortcut)
            }
        } else {
            hotKey?.invalidate()
            hotKey = nil
        }
        store.updateShortcutAvailability(hotKey != nil)
    }

    private func registerHotKey(_ shortcut: ShelfShortcut) -> Bool {
        guard store.hotkeyEnabled else { return false }
        if hotKey != nil, store.shortcut.matches(shortcut) { return true }
        nextHotKeyID &+= 1
        guard let replacement = HotKeyRegistration(shortcut: shortcut, id: nextHotKeyID, action: { [weak self] in
            guard let self, !self.store.isRecordingShortcut else { return }
            self.togglePanel()
        }) else { return false }
        hotKey?.invalidate()
        hotKey = replacement
        store.updateShortcutAvailability(true)
        return true
    }

    private func applyTheme(_ theme: ShelfTheme) {
        shelfPanel?.appearance = theme.windowAppearance
        for window in [settingsWindow, onboardingWindow].compactMap({ $0 }) {
            window.appearance = theme.windowAppearance
            window.backgroundColor = theme.windowColor
        }
    }

    private func updateShakeMonitor() {
        if store.shakeEnabled {
            store.updateShakeAvailability(shakeMonitor.start(sensitivity: store.shakeSensitivity))
        } else {
            shakeMonitor.stop()
            store.updateShakeAvailability(false)
        }
    }

    @objc private func openShelf() { showPanel() }
    @objc private func openSettings() { showSettings() }
    @objc private func openAbout() { showSettings(section: .about) }
    @objc private func quitShelf() { NSApp.terminate(nil) }

    private func showPanel(nearPointer: Bool = false) {
        if shelfPanel?.isVisible == true { return }
        if shelfPanel == nil {
            let panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 261, height: 326), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.isMovable = true
            panel.level = .floating
            panel.hasShadow = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.appearance = store.theme.windowAppearance
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let dropReceiver = DropReceiverView(frame: NSRect(x: 0, y: 0, width: 261, height: 326))
            dropReceiver.onHover = { [weak store] in store?.setDropTargeted($0) }
            dropReceiver.onDrop = { [weak store] in store?.stageDrop($0) == true }
            let host = NSHostingView(rootView: ShelfPanelView(
                store: store,
                onOpenSettings: { [weak self] in self?.showSettings() },
                onHide: { [weak self] in self?.hidePanel() },
                onDragStart: { [weak self] in self?.panelDragStart = self?.shelfPanel?.frame.origin }
            ))
            host.sizingOptions = []
            host.frame = dropReceiver.bounds
            host.autoresizingMask = [.width, .height]
            dropReceiver.addSubview(host)
            panel.contentView = dropReceiver
            panel.delegate = self
            shelfPanel = panel
        }
        guard let shelfPanel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let savedFrameIsVisible = NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(shelfPanel.frame) }
        if let screen, nearPointer || !manuallyPlaced || !savedFrameIsVisible {
            manuallyPlaced = false
            let visible = screen.visibleFrame
            let point = PanelPlacement.origin(
                pointer: ShelfPoint(x: mouse.x, y: mouse.y),
                visibleFrame: ShelfRect(minX: visible.minX, minY: visible.minY, width: visible.width, height: visible.height)
            )
            shelfPanel.setFrameOrigin(NSPoint(x: point.x, y: point.y))
        }
        shelfPanel.orderFrontRegardless()
        shakeMonitor.panelDidShow()
        store.showDidOccur()
    }

    public func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === shelfPanel,
              let panelDragStart, window.frame.origin != panelDragStart else { return }
        manuallyPlaced = true
        self.panelDragStart = nil
        panelLog.info("Shelf panel moved by its header")
    }

    private func hidePanel() {
        panelDragStart = nil
        shelfPanel?.orderOut(nil)
        store.hideDidOccur()
    }

    private func togglePanel() {
        guard let shelfPanel, shelfPanel.isVisible else { showPanel(); return }
        hidePanel()
    }

    private func showSettings(section: SettingsSection? = nil) {
        launchAtLogin.refresh()
        if let section { store.settingsSection = section }
        if settingsWindow == nil {
            let frame = NSRect(x: 0, y: 0, width: 604, height: 590)
            let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            let window = NSWindow(contentRect: NSWindow.contentRect(forFrameRect: frame, styleMask: style), styleMask: style, backing: .buffered, defer: false)
            window.title = "Shelf Settings"
            window.titlebarAppearsTransparent = true
            window.isOpaque = true
            window.appearance = store.theme.windowAppearance
            window.backgroundColor = store.theme.windowColor
            window.isReleasedWhenClosed = false
            let hostingView = NSHostingView(rootView: SettingsRootView(store: store, launchAtLogin: launchAtLogin))
            hostingView.sizingOptions = []
            window.contentView = hostingView
            window.setFrame(frame, display: false)
            window.center()
            window.delegate = self
            settingsWindow = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func showOnboarding() {
        if let onboardingWindow {
            NSApp.activate(ignoringOtherApps: true)
            onboardingWindow.makeKeyAndOrderFront(nil)
            return
        }
        let style: NSWindow.StyleMask = [.titled, .closable]
        let frame = NSRect(x: 0, y: 0, width: 540, height: 452)
        let contentRect = NSWindow.contentRect(forFrameRect: frame, styleMask: style)
        let window = NSWindow(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
        window.title = "Welcome to Shelf"
        window.appearance = store.theme.windowAppearance
        window.backgroundColor = store.theme.windowColor
        let hostingView = NSHostingView(rootView: OnboardingView(
            store: store,
            launchAtLogin: launchAtLogin,
            contentSize: contentRect.size,
            onTitleChange: { [weak window] title in window?.title = title },
            onFinish: { [weak window] in window?.close() }
        ))
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.contentMinSize = contentRect.size
        window.contentMaxSize = contentRect.size
        window.setContentSize(contentRect.size)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        onboardingWindow = window
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if window.isVisible { store.markOnboardingCompleted() }
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === settingsWindow || window === onboardingWindow else { return }
        launchAtLogin.refresh()
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === onboardingWindow {
            store.markOnboardingCompleted()
            onboardingWindow = nil
        }
        if window === settingsWindow {
            store.isRecordingShortcut = false
            settingsWindow = nil
        }
        guard onboardingWindow?.isVisible != true, settingsWindow?.isVisible != true else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}

final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class HotKeyRegistration {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private let id: UInt32
    private static let signature = OSType(0x5348454C)

    private static let callback: EventHandlerProcPtr = { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }
        var identifier = EventHotKeyID()
        let status = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        guard status == noErr else { return status }
        let contextAddress = UInt(bitPattern: userData)
        let signature = identifier.signature
        let id = identifier.id
        return MainActor.assumeIsolated {
            guard signature == HotKeyRegistration.signature,
                  let context = UnsafeMutableRawPointer(bitPattern: contextAddress) else { return OSStatus(eventNotHandledErr) }
            let registration = Unmanaged<HotKeyRegistration>.fromOpaque(context).takeUnretainedValue()
            guard registration.id == id else { return OSStatus(eventNotHandledErr) }
            registration.action()
            return noErr
        }
    }

    init?(shortcut: ShelfShortcut, id: UInt32, action: @escaping () -> Void) {
        self.action = action
        self.id = id
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(GetEventDispatcherTarget(), Self.callback, 1, &eventType, context, &handler)
        guard installStatus == noErr else { return nil }
        let identifier = EventHotKeyID(signature: Self.signature, id: id)
        let registerStatus = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, identifier, GetEventDispatcherTarget(), UInt32(kEventHotKeyExclusive), &reference)
        guard registerStatus == noErr else {
            if let handler { RemoveEventHandler(handler) }
            self.handler = nil
            return nil
        }
    }

    func invalidate() {
        if let reference { UnregisterEventHotKey(reference); self.reference = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

