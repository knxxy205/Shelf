import AppKit
import Combine
import Foundation
import OSLog
import ShelfCore

@MainActor
public final class ShelfStore: ObservableObject {
    @Published public private(set) var entries: [ShelfEntry] = []
    @Published public private(set) var undoMessage: String?
    @Published public private(set) var isDropTargeted = false
    @Published package private(set) var dropFeedbackID: UUID?
    @Published public private(set) var selectedEntryID: UUID?
    @Published public var theme: ShelfTheme {
        didSet {
            defaults.set(theme.rawValue, forKey: Keys.theme)
            onThemeChange?(theme)
        }
    }
    var onThemeChange: ((ShelfTheme) -> Void)?
    @Published var settingsSection = SettingsSection.general
    @Published package var showFilePreviews: Bool {
        didSet {
            defaults.set(showFilePreviews, forKey: Keys.showFilePreviews)
            if showFilePreviews { requestVisibleThumbnails() } else { clearPreviews() }
        }
    }
    @Published package private(set) var shortcut: ShelfShortcut
    var isRecordingShortcut = false
    package var onShortcutReplacement: ((ShelfShortcut) -> Bool)?

    package func replaceShortcut(with candidate: ShelfShortcut) -> Bool {
        guard onShortcutReplacement?(candidate) == true else { return false }
        shortcut = candidate
        if let encoded = try? JSONEncoder().encode(candidate) { defaults.set(encoded, forKey: Keys.shortcut) }
        return true
    }
    @Published public var menuBarVisible: Bool {
        didSet {
            defaults.set(menuBarVisible, forKey: Keys.menuBar)
            onMenuBarVisibilityChange?(menuBarVisible)
        }
    }
    @Published public private(set) var canHideMenuBar = false
    var onMenuBarVisibilityChange: ((Bool) -> Void)?

    func updateShortcutAvailability(_ isRegistered: Bool) {
        canHideMenuBar = isRegistered
        if !isRegistered && !menuBarVisible { menuBarVisible = true }
    }
    @Published public var hideWhenEmpty: Bool { didSet { defaults.set(hideWhenEmpty, forKey: Keys.hideWhenEmpty) } }
    @Published public var hotkeyEnabled: Bool {
        didSet {
            guard oldValue != hotkeyEnabled else { return }
            defaults.set(hotkeyEnabled, forKey: Keys.hotkeyEnabled)
            onShortcutPreferenceChange?()
        }
    }
    @Published var shakeEnabled: Bool {
        didSet {
            guard oldValue != shakeEnabled else { return }
            defaults.set(shakeEnabled, forKey: Keys.shakeEnabled)
            onShakePreferenceChange?()
        }
    }
    @Published var shakeSensitivity: ShakeSensitivity {
        didSet {
            guard oldValue != shakeSensitivity else { return }
            defaults.set(shakeSensitivity.rawValue, forKey: Keys.shakeSensitivity)
            onShakePreferenceChange?()
        }
    }
    @Published private(set) var shakeMonitoring = false
    var onShakePreferenceChange: (() -> Void)?
    var onShortcutPreferenceChange: (() -> Void)?

    func updateShakeAvailability(_ isMonitoring: Bool) {
        if shakeMonitoring != isMonitoring { shakeMonitoring = isMonitoring }
    }

    private enum Keys {
        static let theme = "Shelf.theme"
        static let menuBar = "Shelf.menuBarVisible"
        static let hideWhenEmpty = "Shelf.hideWhenEmpty"
        static let hotkeyEnabled = "Shelf.hotkeyEnabled"
        static let shortcut = "Shelf.shortcut"
        static let showFilePreviews = "Shelf.showFilePreviews"
        static let onboarding = "Shelf.onboardingCompleted"
        static let shakeEnabled = "Shelf.shakeEnabled"
        static let shakeSensitivity = "Shelf.shakeSensitivity"
    }

    private let defaults: UserDefaults
    private let dragLog = Logger(subsystem: "app.shelf.mac", category: "drag")
    private var ledger = ShelfLedger()
    private var undoTask: Task<Void, Never>?
    private let metadataQueue = DispatchQueue(label: "app.shelf.mac.file-metadata", qos: .utility)
    private var pendingFileCount = 0
    private var dropGeneration = 0
    private(set) var autoHidePending = false
    private var fileAccess: [UUID: ShelfFileAccess] = [:]
    private var outboundAccess: [UUID: [ShelfFileAccess]] = [:]
    private var discardSessions: Set<UUID> = []
    private let thumbnailService = ThumbnailService()
    package private(set) var attemptedThumbnails: Set<UUID> = []
    private var panelVisible = false
    @Published public private(set) var thumbnails: [UUID: NSImage] = [:]
    @Published public private(set) var statusMessage: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedTheme = defaults.string(forKey: Keys.theme)
        let systemTheme: ShelfTheme = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        let resolvedTheme = ShelfTheme(rawValue: savedTheme ?? "") ?? (savedTheme == "liquidGlass" ? .dark : systemTheme)
        theme = resolvedTheme
        if savedTheme != resolvedTheme.rawValue { defaults.set(resolvedTheme.rawValue, forKey: Keys.theme) }
        shortcut = ShelfShortcut.restore(from: defaults.data(forKey: Keys.shortcut))
        showFilePreviews = defaults.object(forKey: Keys.showFilePreviews) as? Bool ?? true
        menuBarVisible = defaults.object(forKey: Keys.menuBar) as? Bool ?? true
        hideWhenEmpty = defaults.object(forKey: Keys.hideWhenEmpty) as? Bool ?? true
        hotkeyEnabled = defaults.object(forKey: Keys.hotkeyEnabled) as? Bool ?? true
        shakeEnabled = defaults.object(forKey: Keys.shakeEnabled) as? Bool ?? false
        shakeSensitivity = ShakeSensitivity(rawValue: defaults.string(forKey: Keys.shakeSensitivity) ?? "") ?? .medium
    }

    public var frontEntry: ShelfEntry? {
        if let selectedEntryID, let selected = entries.first(where: { $0.id == selectedEntryID }) { return selected }
        return entries.first
    }

    public var isUndoAvailable: Bool { undoMessage != nil }
    public var onboardingCompleted: Bool { defaults.bool(forKey: Keys.onboarding) }
    public func markOnboardingCompleted() { defaults.set(true, forKey: Keys.onboarding) }

    public func setDropTargeted(_ value: Bool) {
        if isDropTargeted != value { isDropTargeted = value }
    }

    @discardableResult
    public func stageDrop(_ urls: [URL], completion: (@MainActor @Sendable (AddResult) -> Void)? = nil) -> Bool {
        let access = urls.prefix(ledger.capacity - pendingFileCount).filter(\.isFileURL).map(ShelfFileAccess.init)
        let requestedCount = urls.count
        guard !access.isEmpty else {
            completion?(commitDrop([], requestedCount: requestedCount))
            return false
        }
        pendingFileCount += access.count
        let generation = dropGeneration
        metadataQueue.async { [weak self] in
            let candidates = access.compactMap(Self.readMetadata)
            DispatchQueue.main.async { [weak self] in
                self?.pendingFileCount -= access.count
                guard let self, self.dropGeneration == generation else {
                    completion?(AddResult(rejected: requestedCount))
                    return
                }
                let result = self.commitDrop(candidates, requestedCount: requestedCount)
                completion?(result)
            }
        }
        return true
    }

    private nonisolated static func readMetadata(_ access: ShelfFileAccess) -> (ShelfEntry, ShelfFileAccess)? {
        let url = access.url
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileResourceIdentifierKey, .volumeIdentifierKey, .fileSizeKey]),
              let isDirectory = values.isDirectory else { return nil }
        let identity: String?
        if let volume = values.volumeIdentifier, let file = values.fileResourceIdentifier {
            identity = "resource:\(volume):\(file)"
        } else {
            identity = nil
        }
        let entry = ShelfEntry(url: url, identityKey: identity, isDirectory: isDirectory,
                               byteCount: isDirectory ? nil : values.fileSize.map(Int64.init))
        return (entry, access)
    }

    private func commitDrop(_ candidates: [(ShelfEntry, ShelfFileAccess)], requestedCount: Int) -> AddResult {
        var result = ledger.add(candidates.map { $0.0 })
        result.rejected += requestedCount - candidates.count
        let stagedIDs = Set(ledger.entries.map(\.id))
        for (entry, access) in candidates where stagedIDs.contains(entry.id) {
            fileAccess[entry.id] = access
        }
        refresh()
        if result.added > 0, panelVisible { dropFeedbackID = UUID() }
        if result.rejected > 0 { statusMessage = "\(result.rejected) item\(result.rejected == 1 ? "" : "s") couldn't be added." }
        else if result.duplicates > 0 && result.added == 0 { statusMessage = "Already on Shelf." }
        else { statusMessage = nil }
        dragLog.info("Drop resolved: \(result.added, privacy: .public) added, \(result.duplicates, privacy: .public) duplicates, \(result.rejected, privacy: .public) rejected")
        return result
    }

    public func select(_ id: UUID) {
        ledger.select(id)
        refresh()
    }

    public func clearAll() {
        ledger.clear()
        undoTask?.cancel()
        undoTask = nil
        undoMessage = nil
        dropGeneration += 1
        statusMessage = nil
        autoHidePending = false
        refresh(allowAutoHide: false)
    }

    public func remove(_ id: UUID) {
        guard let snapshot = ledger.remove(id) else { return }
        scheduleUndo(for: snapshot)
        refresh()
    }

    public func undo() {
        guard let transactionID = currentUndoID else { return }
        guard ledger.undo(transactionID: transactionID) else { return }
        undoTask?.cancel()
        undoTask = nil
        undoMessage = nil
        refresh()
    }

    public func expireUndo(transactionID: UUID) {
        guard currentUndoID == transactionID else { return }
        ledger.expireUndo(transactionID: transactionID)
        undoTask = nil
        undoMessage = nil
        refresh()
    }

    private var currentUndoID: UUID? { ledger.undoSnapshot?.transactionID }

    private func scheduleUndo(for snapshot: ShelfUndoSnapshot) {
        undoTask?.cancel()
        undoMessage = "\(snapshot.entries.count) item\(snapshot.entries.count == 1 ? "" : "s") removed from Shelf"
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ShelfLedger.undoDuration))
            guard !Task.isCancelled else { return }
            self?.expireUndo(transactionID: snapshot.transactionID)
        }
    }

    public func beginOutbound(entryIDs: [UUID]) -> OutboundSnapshot? {
        guard let snapshot = ledger.beginOutbound(entryIDs: entryIDs) else { return nil }
        outboundAccess[snapshot.sessionID] = snapshot.entryIDs.compactMap { fileAccess[$0] }
        return snapshot
    }

    func canDiscardOutbound(sessionID: UUID) -> Bool {
        guard let snapshot = ledger.activeOutbound[sessionID] else { return false }
        return ledger.entries.contains { snapshot.entryIDs.contains($0.id) }
    }

    package func acceptDiscardDrop(sessionID: UUID) -> Bool {
        guard canDiscardOutbound(sessionID: sessionID) else { return false }
        return discardSessions.insert(sessionID).inserted
    }

    public func finishOutbound(sessionID: UUID, operation: NSDragOperation) {
        guard outboundAccess.removeValue(forKey: sessionID) != nil else { return }
        let discardWasAccepted = discardSessions.remove(sessionID) != nil
        let session = ledger.activeOutbound[sessionID]
        let retired = ledger.finishOutbound(sessionID: sessionID, acceptedMove: operation == .move)
        if discardWasAccepted, operation == .generic, let session,
           let snapshot = ledger.remove(ids: Set(session.entryIDs)) {
            scheduleUndo(for: snapshot)
            statusMessage = nil
            dragLog.info("Shelf trash removed \(snapshot.entries.count, privacy: .public) staged references")
        }
        dragLog.info("Outbound drag ended with operation \(operation.rawValue, privacy: .public); \(retired.count, privacy: .public) references retired")
        refresh()
    }

    public func showDidOccur() {
        panelVisible = true
        autoHidePending = false
        requestVisibleThumbnails()
    }

    public func hideDidOccur() {
        panelVisible = false
        autoHidePending = false
        setDropTargeted(false)
        clearPreviews()
    }

    private func clearPreviews() {
        thumbnailService.cancelAll()
        attemptedThumbnails.removeAll(keepingCapacity: false)
        thumbnails.removeAll(keepingCapacity: false)
    }

    public func revealInFinder(_ entry: ShelfEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    private func refresh(allowAutoHide: Bool = true) {
        let retainedIDs = Set(ledger.entries.map(\.id)).union(ledger.undoSnapshot?.entries.map(\.id) ?? [])
        fileAccess = fileAccess.filter { retainedIDs.contains($0.key) }
        if entries != ledger.entries {
            autoHidePending = allowAutoHide && panelVisible && ledger.entries.isEmpty
            entries = ledger.entries
        }
        if selectedEntryID != ledger.frontEntry?.id { selectedEntryID = ledger.frontEntry?.id }
        requestVisibleThumbnails()
    }

    private func requestVisibleThumbnails() {
        guard panelVisible, showFilePreviews else { return }
        let visible = frontEntry.map { [$0] } ?? []
        let visibleIDs = Set(visible.map(\.id))
        let removed = Set(thumbnails.keys).subtracting(visibleIDs)
        if !removed.isEmpty { thumbnails = thumbnails.filter { visibleIDs.contains($0.key) } }
        attemptedThumbnails.formIntersection(visibleIDs)
        thumbnailService.update(entries: visible.filter { !attemptedThumbnails.contains($0.id) }, access: fileAccess) { [weak self] id, image in
            guard let self else { return }
            self.attemptedThumbnails.insert(id)
            if let image { self.thumbnails[id] = image }
        }
    }
}
