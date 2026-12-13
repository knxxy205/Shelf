import AppKit
import Carbon.HIToolbox
import OSLog
import ShelfCore
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let store: ShelfStore

    public override init() {
        store = ShelfStore()
        super.init()
    }

    package init(store: ShelfStore) {
        self.store = store
        super.init()
    }

    package var menuForValidation: NSMenu? { statusItem?.menu }
    package var menuBarIsVisible: Bool { statusItem?.isVisible == true }
    package var shortcutIsRegistered: Bool { hotKey != nil }
    private let panelLog = Logger(subsystem: "app.shelf.mac", category: "panel")
    private var statusItem: NSStatusItem?
    private var isPaused = false
    private lazy var updates = UpdateController(store: store)
    private weak var updateMenuItem: NSMenuItem?
    private weak var enableMenuItem: NSMenuItem?
    private var shelfPanel: ShelfPanel?
    private var manuallyPlaced = false
    private var panelDragStart: NSPoint?
    private var settingsWindow: NSWindow?
    private var systemAppearanceObservation: NSKeyValueObservation?
    private lazy var launchAtLogin = LaunchAtLoginSettings()
    private var onboardingWindow: NSWindow?
    private var hotKey: HotKeyRegistration?
    private var nextHotKeyID: UInt32 = 0
    private lazy var shakeMonitor = ShakeMonitor { [weak self] in
        guard let self, !self.isPaused else { return false }
        self.showPanel(nearPointer: true)
        return self.shelfPanel?.isVisible == true
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        updates.isUIReady = { [weak self] in
            guard let self else { return false }
            return self.store.onboardingCompleted && self.onboardingWindow == nil && !self.store.isRecordingShortcut
        }
        updates.onPresent = { [weak self] in
            self?.shelfPanel?.orderOut(nil)
            self?.store.hideDidOccur()
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        updates.onDismiss = { [weak self] in
            guard let self, self.settingsWindow?.isVisible != true, self.onboardingWindow == nil else { return }
            NSApp.setActivationPolicy(.accessory)
        }
        updates.onChange = { [weak self] in self?.updateUpdateMenu() }
        store.onUpdateReadinessChange = { [weak self] in self?.updates.readinessDidChange() }
        installMenuBarItem()
        store.onShakePreferenceChange = { [weak self] in self?.updateShakeMonitor() }
        store.onShortcutPreferenceChange = { [weak self] in self?.updateHotKey() }
        store.onShortcutReplacement = { [weak self] shortcut in self?.registerHotKey(shortcut) == true }
        store.onThemeChange = { [weak self] in self?.applyTheme() }
        store.updateSystemTheme(ShelfTheme(effectiveAppearance: NSApp.effectiveAppearance))
        systemAppearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.store.updateSystemTheme(ShelfTheme(effectiveAppearance: NSApp.effectiveAppearance))
            }
        }
        updateHotKey()
        shakeMonitor.shouldSample = { [weak self] in
            guard let self, !self.isPaused else { return false }
            return self.shelfPanel?.isVisible != true
        }
        updateShakeMonitor()
        store.onMenuBarVisibilityChange = { [weak self] _ in self?.updateMenuBarVisibility() }
        updateMenuBarVisibility()
        if store.onboardingCompleted {
            NSApp.setActivationPolicy(.accessory)
            updates.startIfReady()
        } else {
            showOnboarding()
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates.terminationReply()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        hotKey?.invalidate()
        hotKey = nil
        shakeMonitor.stop()
        systemAppearanceObservation?.invalidate()
        shelfPanel?.orderOut(nil)
        store.shutdown()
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
        menu.showsStateColumn = false // The header switch presents the only state.
        menu.delegate = self
        menu.autoenablesItems = false
        let enableItem = NSMenuItem(title: "Enable Shelf", action: #selector(toggleEnabled), keyEquivalent: "")
        enableItem.toolTip = "Turn automatic opening on or off. You can always use Open Shelf."
        menu.addItem(enableItem)
        enableMenuItem = enableItem
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Open Shelf", action: #selector(openShelf), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "About Shelf", action: #selector(openAbout), keyEquivalent: ""))
        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        menu.addItem(updateItem)
        updateMenuItem = updateItem
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Shelf", action: #selector(quitShelf), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        item.menu = menu
        statusItem = item
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        // Defer font measurement and switch layout until AppKit first opens the menu.
        if let item = enableMenuItem, item.view == nil {
            item.view = ShelfStatusControls(target: self, action: #selector(toggleEnabled))
        }
        updateUpdateMenu()
        (enableMenuItem?.view as? ShelfStatusControls)?.update(paused: isPaused)
    }

    private func updateUpdateMenu() {
        updateMenuItem?.isEnabled = updates.canCheck
        updateMenuItem?.title = updates.updateAvailable ? "Update Available…" : "Check for Updates…"
        updateMenuItem?.toolTip = updates.status
    }

    private func updateMenuBarVisibility() {
        // Pause must leave a way back, without overwriting the saved visibility.
        statusItem?.isVisible = isPaused || store.menuBarVisible
        statusItem?.button?.toolTip = isPaused ? "Shelf — Paused" : "Shelf"
    }

    @objc private func toggleEnabled() {
        isPaused.toggle()
        if isPaused {
            hotKey?.invalidate()
            hotKey = nil
            store.updateShortcutAvailability(false, preserveMenuVisibilityPreference: true)
            shakeMonitor.stop()
            store.updateShakeAvailability(false)
        } else {
            updateHotKey()
            updateShakeMonitor()
        }
        (enableMenuItem?.view as? ShelfStatusControls)?.update(paused: isPaused)
        updateMenuBarVisibility()
    }

    private func updateHotKey() {
        guard !isPaused else { return }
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
        guard store.hotkeyEnabled, !isPaused else { return false }
        if hotKey != nil, store.shortcut.matches(shortcut) { return true }
        nextHotKeyID &+= 1
        guard let replacement = HotKeyRegistration(shortcut: shortcut, id: nextHotKeyID, action: { [weak self] in
            guard let self, !self.isPaused, !self.store.isRecordingShortcut else { return }
            self.togglePanel()
        }) else { return false }
        hotKey?.invalidate()
        hotKey = replacement
        store.updateShortcutAvailability(true)
        return true
    }

    private func applyTheme() {
        for window in [shelfPanel, settingsWindow, onboardingWindow].compactMap({ $0 }) {
            applyTheme(to: window)
        }
    }

    private func applyTheme(to window: NSWindow) {
        window.appearance = store.appearancePreference == .system ? nil : store.theme.windowAppearance
        if !(window is ShelfPanel) { window.backgroundColor = store.theme.windowColor }
    }

    private func updateShakeMonitor() {
        if store.shakeEnabled, !isPaused {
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
    @objc private func checkForUpdates() { updates.checkForUpdates() }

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
            applyTheme(to: panel)
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let dropReceiver = DropReceiverView(frame: NSRect(x: 0, y: 0, width: 261, height: 326))
            dropReceiver.onHover = { [weak store] in store?.setDropTargeted($0) }
            dropReceiver.onDrop = { [weak store] in store?.stageDrop($0) == true }
            dropReceiver.onBrowserDrop = { [weak store] in store?.stageBrowserDrop($0) == true }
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
            applyTheme(to: window)
            window.isReleasedWhenClosed = false
            let hostingView = NSHostingView(rootView: SettingsRootView(store: store, launchAtLogin: launchAtLogin, updates: updates))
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
        applyTheme(to: window)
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
            updates.startIfReady()
            updates.readinessDidChange()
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

