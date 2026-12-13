import AppKit
import Combine
import Foundation
import OSLog
import ShelfCore
import UniformTypeIdentifiers

@MainActor
public final class ShelfStore: ObservableObject {
    @Published public private(set) var entries: [ShelfEntry] = []
    @Published public private(set) var undoMessage: String?
    @Published public private(set) var isDropTargeted = false
    @Published package private(set) var hasPendingImports = false
    @Published package private(set) var dropFeedbackID: UUID?
    @Published public private(set) var selectedEntryID: UUID?
    @Published public private(set) var theme: ShelfTheme
    @Published package var appearancePreference: ShelfAppearancePreference {
        didSet {
            guard oldValue != appearancePreference else { return }
            defaults.set(appearancePreference.rawValue, forKey: Keys.theme)
            refreshResolvedTheme()
            onThemeChange?()
        }
    }
    private var systemTheme: ShelfTheme
    var onThemeChange: (() -> Void)?

    package func updateSystemTheme(_ theme: ShelfTheme) {
        systemTheme = theme
        if refreshResolvedTheme() { onThemeChange?() }
    }

    @discardableResult
    private func refreshResolvedTheme() -> Bool {
        let resolved = appearancePreference.resolve(systemTheme: systemTheme)
        guard resolved != theme else { return false }
        theme = resolved
        return true
    }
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

    func updateShortcutAvailability(_ isRegistered: Bool, preserveMenuVisibilityPreference: Bool = false) {
        canHideMenuBar = isRegistered
        if !isRegistered && !preserveMenuVisibilityPreference && !menuBarVisible { menuBarVisible = true }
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
    private struct Reservation {
        let id: UUID
        let generation: Int
        let cost: Int
        let requested: Int
        var duplicates = 0
        var localURLs: Set<URL> = []
        var result: [(ShelfEntry, ShelfFileAccess?, OwnedArtifact?)]?
        var importNotice: BrowserImportNotice?
        let completion: (@MainActor @Sendable (AddResult) -> Void)?
    }
    private var reservations: [Reservation] = []
    private var browserQueue: [(UUID, BrowserDropPayload, URL?)] = []
    private var browserTask: Task<Void, Never>?
    private var browserActiveID: UUID?
    // Charged until the task unwinds, including after Clear cancels it.
    private var activeFallbackBytes = 0
    private var unresolvedPromises: [UUID: PromiseReceipt] = [:]
    private var promiseQuarantines: [UUID: URL] = [:]
    private var pendingPromiseCleanup = 0
    private lazy var promiseQueue: OperationQueue = {
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1; queue.qualityOfService = .utility; return queue
    }()
    package var artifactBaseForValidation: URL?
    package var cleanOrphansForValidation = true
    package var downloadConfigurationForValidation: URLSessionConfiguration?
    private var artifacts: OwnedArtifactStore?
    private var browserService: BrowserImportService?
    private var ownedEntries: [UUID: OwnedArtifact] = [:]
    private var outboundArtifacts: [UUID: [UUID: OwnedArtifact]] = [:]
    package var acceptsNewWork = true { didSet { notifyReadiness() } }
    package var onUpdateReadinessChange: (() -> Void)?
    private func notifyReadiness() {
        let pending = !reservations.isEmpty || pendingFileCount > 0 || !browserQueue.isEmpty || browserActiveID != nil || browserTask != nil
        if hasPendingImports != pending { hasPendingImports = pending }
        onUpdateReadinessChange?()
    }
    package var canInstallUpdate: Bool {
        ledger.entries.isEmpty && ledger.undoSnapshot == nil && reservations.isEmpty && pendingFileCount == 0
        && browserActiveID == nil && browserTask == nil && browserQueue.isEmpty && unresolvedPromises.isEmpty && pendingPromiseCleanup == 0
        && copyingImageID == nil && ledger.activeOutbound.isEmpty && outboundAccess.isEmpty && outboundArtifacts.isEmpty && !isDropTargeted && !thumbnailService.hasWork && artifacts?.hasLeases != true
    }
    private var reservedCount: Int { reservations.reduce(0) { $0 + $1.cost } }
    package var copiesAll: Bool { entries.contains(where: \.requiresCopy) }
    @Published package private(set) var copyingImageID: UUID?

    package func toggleKeep(_ id: UUID) {
        ledger.toggleKeep(id)
        refresh()
    }

    @discardableResult
    package func copyImage(_ id: UUID, to board: NSPasteboard = .general) async throws -> Bool {
        guard acceptsNewWork, copyingImageID == nil,
              let entry = entries.first(where: { $0.id == id }), entry.isPhoto else { return false }
        let access = fileAccess[id], artifact = ownedEntries[id]
        guard let url = artifact?.url ?? access?.url else { throw CocoaError(.fileReadNoPermission) }
        copyingImageID = id
        notifyReadiness()
        defer { copyingImageID = nil; notifyReadiness() }
        let initialChange = board.changeCount
        let data = try await Task.detached(priority: .utility) { [access, artifact] in
            defer { withExtendedLifetime((access, artifact)) {} }
            return try autoreleasepool { try ShelfMedia.clipboardPNG(url) }
        }.value
        guard !Task.isCancelled, entries.contains(where: { $0.id == id }), board.changeCount == initialChange else { return false }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
        board.clearContents()
        guard board.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
        return true
    }
    private func artifactStore() throws -> OwnedArtifactStore {
        if let artifacts { return artifacts }
        let store = try OwnedArtifactStore(base: artifactBaseForValidation, cleanOrphans: cleanOrphansForValidation)
        store.setLeaseObserver { [weak self] in
            Task { @MainActor [weak self] in self?.notifyReadiness() }
        }
        artifacts = store
        browserService = BrowserImportService(artifacts: store, configuration: downloadConfigurationForValidation)
        return store
    }
    private(set) var autoHidePending = false
    private var fileAccess: [UUID: ShelfFileAccess] = [:]
    private var outboundAccess: [UUID: [ShelfFileAccess]] = [:]
    private var discardSessions: Set<UUID> = []
    private let thumbnailService = ThumbnailService()
    package private(set) var attemptedThumbnails: Set<UUID> = []
    private var visibleImageRows: Set<UUID> = []
    private var thumbnailSizes: [UUID: Int] = [:]
    private var thumbnailCosts: [UUID: Int] = [:]
    package var decodedThumbnailBytes: Int { thumbnailCosts.values.reduce(0, +) }
    @Published private(set) var panelVisible = false
    @Published public private(set) var thumbnails: [UUID: NSImage] = [:]
    @Published public private(set) var statusMessage: String?
    @Published package private(set) var browserImportActivity: BrowserImportActivity?
    @Published package private(set) var browserImportNotice: BrowserImportNotice?

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, systemTheme: ShelfTheme(effectiveAppearance: NSApp?.effectiveAppearance))
    }

    package init(defaults: UserDefaults, systemTheme: ShelfTheme) {
        self.defaults = defaults
        self.systemTheme = systemTheme
        let savedTheme = defaults.string(forKey: Keys.theme)
        let preference = ShelfAppearancePreference(savedValue: savedTheme)
        appearancePreference = preference
        theme = preference.resolve(systemTheme: systemTheme)
        if savedTheme != preference.rawValue { defaults.set(preference.rawValue, forKey: Keys.theme) }
        shortcut = ShelfShortcut.restore(from: defaults.data(forKey: Keys.shortcut))
        showFilePreviews = defaults.object(forKey: Keys.showFilePreviews) as? Bool ?? true
        menuBarVisible = defaults.object(forKey: Keys.menuBar) as? Bool ?? true
        hideWhenEmpty = defaults.object(forKey: Keys.hideWhenEmpty) as? Bool ?? true
        hotkeyEnabled = defaults.object(forKey: Keys.hotkeyEnabled) as? Bool ?? true
        shakeEnabled = defaults.object(forKey: Keys.shakeEnabled) as? Bool ?? false
        shakeSensitivity = ShakeSensitivity(rawValue: defaults.string(forKey: Keys.shakeSensitivity) ?? "") ?? .medium
        thumbnailService.onActivityChange = { [weak self] in self?.notifyReadiness() }
    }

    public var frontEntry: ShelfEntry? {
        if let selectedEntryID, let selected = entries.first(where: { $0.id == selectedEntryID }) { return selected }
        return entries.first
    }

    package var deckPreviewEntries: [ShelfEntry] {
        guard let frontEntry, let frontIndex = entries.firstIndex(where: { $0.id == frontEntry.id }) else { return [] }
        let ordered = Array(entries.dropFirst(frontIndex + 1)) + Array(entries.prefix(frontIndex))
        return Array(ordered.lazy.filter { entry in
            guard !entry.isDirectory, entry.kind != .webLink else { return false }
            return entry.isPhoto || entry.isPDF
        }.prefix(2))
    }

    public var isUndoAvailable: Bool { undoMessage != nil }
    public var onboardingCompleted: Bool { defaults.bool(forKey: Keys.onboarding) }
    public func markOnboardingCompleted() { defaults.set(true, forKey: Keys.onboarding) }

    public func setDropTargeted(_ value: Bool) {
        if isDropTargeted != value { isDropTargeted = value; notifyReadiness() }
    }

    @discardableResult
    public func stageDrop(_ urls: [URL], completion: (@MainActor @Sendable (AddResult) -> Void)? = nil) -> Bool {
        guard acceptsNewWork else { completion?(AddResult(rejected: urls.count)); return false }
        // Filter before capacity so text/remote URLs cannot steal local slots.
        var known = Set((ledger.entries + (ledger.undoSnapshot?.entries ?? [])).filter { $0.kind == .local }.map { $0.url.standardizedFileURL })
        for reservation in reservations { known.formUnion(reservation.localURLs) }
        var duplicates = 0
        let local = urls.filter { url in
            guard url.isFileURL else { return false }
            guard known.insert(url.standardizedFileURL).inserted else { duplicates += 1; return false }
            return true
        }
        let slots = max(0, ledger.capacity - ledger.retainedReferenceCount - reservedCount)
        let access = local.prefix(slots).map(ShelfFileAccess.init)
        guard !access.isEmpty else {
            completion?(commitDrop([], requestedCount: urls.count, duplicates: duplicates))
            return false
        }
        browserImportNotice = nil
        let id = UUID()
        var reservation = Reservation(id: id, generation: dropGeneration, cost: access.count, requested: urls.count, completion: completion)
        reservation.duplicates = duplicates
        reservation.localURLs = Set(access.map { $0.url.standardizedFileURL })
        reservations.append(reservation)
        pendingFileCount += access.count
        let knownIdentities = ledger.retainedIdentityKeys
        notifyReadiness()
        metadataQueue.async { [weak self] in
            var identities = knownIdentities
            var resourceDuplicates = 0
            var candidates: [(ShelfEntry, ShelfFileAccess)] = []
            // A duplicate/hardlink or unreadable candidate must not steal the final
            // reserved slot from a later valid file in the same drop.
            for (offset, url) in local.enumerated() {
                guard candidates.count < access.count else { break }
                let candidateAccess = offset < access.count ? access[offset] : ShelfFileAccess(url)
                guard let candidate = Self.readMetadata(candidateAccess) else { continue }
                guard identities.insert(candidate.0.identityKey).inserted else { resourceDuplicates += 1; continue }
                candidates.append(candidate)
            }
            let resolvedCandidates = candidates
            let resolvedDuplicates = resourceDuplicates
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingFileCount -= access.count
                if let index = self.reservations.firstIndex(where: { $0.id == id }) { self.reservations[index].duplicates += resolvedDuplicates }
                self.resolve(id, resolvedCandidates.map { ($0.0, $0.1, nil) })
                self.notifyReadiness()
            }
        }
        return true
    }

    /// Reserve in drop order, then drain only consecutive terminal reservations.
    /// Clear releases reservations immediately; late workers have no authority to commit.
    private func resolve(_ id: UUID, _ result: [(ShelfEntry, ShelfFileAccess?, OwnedArtifact?)], notice: BrowserImportNotice? = nil) {
        guard let index = reservations.firstIndex(where: { $0.id == id }),
              reservations[index].generation == dropGeneration, reservations[index].result == nil else { return }
        reservations[index].result = result
        reservations[index].importNotice = notice
        while let first = reservations.first, let result = first.result {
            reservations.removeFirst()
            let added = commitDrop(result, requestedCount: first.requested, duplicates: first.duplicates)
            switch first.importNotice {
            case .failed: browserImportNotice = first.importNotice
            case .addedDroppedImage where added.added > 0:
                if case .failed = browserImportNotice {} else { browserImportNotice = first.importNotice }
            default: break
            }
            first.completion?(added)
        }
        notifyReadiness()
    }

    @discardableResult
    package func stageBrowserDrop(_ payloads: [BrowserDropPayload]) -> Bool {
        guard acceptsNewWork else { return false }
        // Finder's all-file drop must retain batch admission: one invalid file or
        // hardlink must not reserve the final slot ahead of a later valid file.
        let localURLs = payloads.compactMap { payload -> URL? in
            if case let .local(url) = payload { return url }
            return nil
        }
        if !payloads.isEmpty, localURLs.count == payloads.count { return stageDrop(localURLs) }
        var accepted = false
        var rejected = 0
        let promisesPresent = payloads.contains { if case .promise = $0 { return true }; return false }
        let quarantine: URL?
        do { quarantine = promisesPresent ? try artifactStore().quarantine() : nil }
        catch { statusMessage = "Browser storage couldn't be opened."; return false }
        for var payload in payloads {
            if case .rejected = payload { rejected += 1; continue }
            if case let .local(url) = payload { accepted = stageDrop([url]) || accepted; continue }
            guard ledger.retainedReferenceCount + reservedCount < ledger.capacity else { rejected += 1; continue }
            let id = UUID()
            switch payload {
            case let .link(raw):
                guard let url = ShelfLedger.validWebURL(raw) else { rejected += 1; continue }
                reservations.append(Reservation(id: id, generation: dropGeneration, cost: 1, requested: 1, completion: nil))
                resolve(id, [(ShelfEntry(url: url, identityKey: "web:\(url.absoluteString)", displayName: url.host ?? url.absoluteString, kind: .webLink, sourceURL: url), nil, nil)])
            case .imageData, .pasteboardImage, .directImage, .pinterest, .promise:
                // Unresolved promise producers remain admitted even after their first
                // card resolves. The public SDK cannot prove a legacy producer ended.
                let ordinaryActive = browserActiveID != nil && unresolvedPromises[browserActiveID!] == nil ? 1 : 0
                guard browserQueue.count + ordinaryActive + unresolvedPromises.count < 4 else { rejected += 1; continue }
                if case let .pasteboardImage(item, type, source) = payload {
                    guard let data = item.data(forType: type) else { rejected += 1; continue }
                    payload = .imageData(data, source: source)
                }
                if case let .imageData(data, _) = payload, data.count > OwnedArtifactStore.imageLimit { rejected += 1; continue }
                // Read the same item's raster only after admission, while the drop is live.
                let queuedBytes = browserQueue.reduce(0) { $0 + $1.1.retainedFallbackBytes }
                payload.captureFallback(upTo: Int(OwnedArtifactStore.imageLimit) - activeFallbackBytes - queuedBytes)
                reservations.append(Reservation(id: id, generation: dropGeneration, cost: 1, requested: 1, completion: nil))
                browserQueue.append((id, payload, quarantine))
            case .local, .rejected: break
            }
            accepted = true
        }
        if accepted { browserImportNotice = nil }
        startNextBrowserJob()
        if rejected > 0 { statusMessage = "\(rejected) item(s) rejected: Shelf capacity or browser import limit (4 images)." }
        notifyReadiness()
        return accepted
    }

    private func startNextBrowserJob() {
        guard browserActiveID == nil, browserTask == nil, !browserQueue.isEmpty else { return }
        let (id, payload, quarantine) = browserQueue.removeFirst()
        browserActiveID = id
        activeFallbackBytes = payload.retainedFallbackBytes
        do {
            let artifacts = try artifactStore()
            if case let .promise(receiver) = payload, let quarantine {
                let receipt = PromiseReceipt(receiver)
                unresolvedPromises[id] = receipt
                promiseQuarantines[id] = quarantine
                artifacts.markPromiseStarted(id)
                let generation = dropGeneration
                receiver.receivePromisedFiles(atDestination: quarantine, options: [:], operationQueue: promiseQueue) { @Sendable [weak self, artifacts, receipt] url, error in
                    let outcome = receipt.outcome(url: url, failed: error != nil)
                    // The coordinated URL must be copied before this callback returns.
                    let result: Result<OwnedArtifact, any Error> = Result {
                        if let error { throw error }
                        guard outcome.importFirst else { throw CancellationError() }
                        return try artifacts.importImage(at: url, containedIn: quarantine)
                    }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        // One reservation per pasteboard item. Legacy extra results
                        // cannot consume unreserved slots or resurrect a cleared drop.
                        if generation == self.dropGeneration, self.reservations.contains(where: { $0.id == id && $0.result == nil }) {
                            self.finishBrowser(id, result: result, source: nil)
                        }
                        if generation == self.dropGeneration, !outcome.importFirst, error == nil {
                            self.statusMessage = "Additional output from one promise item wasn't staged."
                        }
                        if outcome.completed { self.completePromise(id, artifacts: artifacts) }
                        // The coordinated copy for this item has ended. An ambiguous
                        // producer remains admitted, but cannot stall unrelated jobs.
                        if self.browserActiveID == id {
                            self.browserActiveID = nil
                            self.browserImportActivity = nil
                            self.startNextBrowserJob()
                        }
                        self.notifyReadiness()
                    }
                }
                browserImportActivity = .receivingPromise
            } else {
                let source: URL?
                switch payload {
                case let .directImage(url, _, _), let .pinterest(url, _): source = url
                case let .imageData(_, url): source = url
                default: source = nil
                }
                let service = browserService!
                browserTask = Task { [weak self] in
                    let result: Result<BrowserImageImport, any Error>
                    do {
                        result = .success(try await service.image(payload) { activity in
                            guard let self, self.browserActiveID == id, !Task.isCancelled else { return }
                            self.browserImportActivity = activity
                        })
                    } catch { result = .failure(error) }
                    guard let self else { return }
                    let imported = try? result.get()
                    self.finishBrowser(id, result: result.map(\.artifact), source: imported?.selectedSource ?? source,
                                       usedDroppedImage: imported?.usedDroppedImage == true)
                    self.browserTask = nil
                    if self.browserActiveID == id {
                        self.browserActiveID = nil
                        self.browserImportActivity = nil
                        self.activeFallbackBytes = 0
                    }
                    self.startNextBrowserJob()
                    self.notifyReadiness()
                }
            }
        } catch {
            resolve(id, [], notice: .failed(.storage))
            browserActiveID = nil
            browserImportActivity = nil
            activeFallbackBytes = 0
            startNextBrowserJob()
        }
        notifyReadiness()
    }

    private func completePromise(_ id: UUID, artifacts: OwnedArtifactStore) {
        // Run behind the coordinated callback, so no quarantine is removed while
        // AppKit is still reading it. Keep readiness blocked through cleanup.
        pendingPromiseCleanup += 1
        promiseQueue.addOperation { [weak self, artifacts] in
            artifacts.markPromiseFinished(id)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.unresolvedPromises.removeValue(forKey: id)
                let quarantine = self.promiseQuarantines.removeValue(forKey: id)
                if self.browserActiveID == id {
                    self.browserActiveID = nil
                    self.browserImportActivity = nil
                }
                if let quarantine,
                   !self.promiseQuarantines.values.contains(quarantine),
                   !self.browserQueue.contains(where: { $0.2 == quarantine }) {
                    self.promiseQueue.addOperation { [weak self, artifacts] in
                        artifacts.removeQuarantine(quarantine)
                        Task { @MainActor [weak self] in
                            self?.pendingPromiseCleanup -= 1
                            self?.notifyReadiness()
                        }
                    }
                } else { self.pendingPromiseCleanup -= 1 }
                self.startNextBrowserJob()
                self.notifyReadiness()
            }
        }
    }

    private func finishBrowser(_ id: UUID, result: Result<OwnedArtifact, any Error>, source: URL?, usedDroppedImage: Bool = false) {
        switch result {
        case let .success(artifact):
            let name = source?.lastPathComponent.isEmpty == false ? source!.lastPathComponent : "Browser image.\(artifact.url.pathExtension)"
            let entry = ShelfEntry(url: artifact.url, identityKey: "image:\(artifact.digest)", displayName: name,
                                   byteCount: artifact.byteCount, kind: .ownedImage, sourceURL: source, imageSize: artifact.imageSize)
            resolve(id, [(entry, nil, artifact)], notice: usedDroppedImage ? .addedDroppedImage : nil)
        case let .failure(error):
            let notice: BrowserImportNotice? = error is CancellationError ? nil : .failed(BrowserImportIssue.classify(error))
            resolve(id, [], notice: notice)
        }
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

    private func commitDrop(_ candidates: [(ShelfEntry, ShelfFileAccess?, OwnedArtifact?)], requestedCount: Int, duplicates: Int = 0) -> AddResult {
        var result = ledger.add(candidates.map { $0.0 })
        result.rejected += requestedCount - candidates.count - duplicates
        result.duplicates += duplicates
        let stagedIDs = Set(ledger.entries.map(\.id))
        for (entry, access, artifact) in candidates where stagedIDs.contains(entry.id) {
            fileAccess[entry.id] = access
            ownedEntries[entry.id] = artifact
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
        let cancelled = reservations
        reservations.removeAll()
        browserQueue.removeAll()
        for receipt in unresolvedPromises.values { receipt.abandon() }
        browserTask?.cancel()
        if let active = browserActiveID, unresolvedPromises[active] != nil { browserActiveID = nil }
        for reservation in cancelled { reservation.completion?(AddResult(rejected: reservation.requested)) }
        browserImportActivity = nil
        browserImportNotice = nil
        statusMessage = nil
        autoHidePending = false
        visibleImageRows.removeAll()
        refresh(allowAutoHide: false)
    }

    package func shutdown() {
        acceptsNewWork = false
        hideDidOccur()
        clearAll()
        // Running outbound/AppKit callbacks retain their own leases. Shutdown
        // never removes unresolved promise quarantines or any original file.
        browserService = nil
        artifacts = nil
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
        guard acceptsNewWork else { return nil }
        let selected = ledger.entries.filter { entryIDs.contains($0.id) }
        var leases: [UUID: OwnedArtifact] = [:]
        // Reserve the actual bytes before AppKit starts the drag. Providers take
        // their own strong references for fulfillment after draggingSession ended.
        do {
            for entry in selected {
                switch entry.kind {
                case .local: break
                case .webLink: leases[entry.id] = try artifactStore().webLocation(entry.url)
                case .ownedImage:
                    guard let artifact = ownedEntries[entry.id] else {
                        statusMessage = "The staged image is no longer available."
                        return nil
                    }
                    leases[entry.id] = artifact
                }
            }
        } catch OwnedArtifactStore.Failure.busy {
            statusMessage = "Image storage is busy. Try dragging again."
            return nil
        } catch { statusMessage = "Link export couldn't be created."; return nil }
        guard let snapshot = ledger.beginOutbound(entryIDs: entryIDs) else { return nil }
        outboundAccess[snapshot.sessionID] = snapshot.entryIDs.compactMap { fileAccess[$0] }
        outboundArtifacts[snapshot.sessionID] = leases
        notifyReadiness()
        return snapshot
    }

    package func exportArtifacts(for sessionID: UUID) -> [UUID: OwnedArtifact] {
        outboundArtifacts[sessionID] ?? [:]
    }

    package func externalDragOperations(for sessionID: UUID) -> NSDragOperation {
        guard let snapshot = ledger.activeOutbound[sessionID] else { return [] }
        return snapshot.copyOnly ? .copy : [.copy, .move]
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
        outboundArtifacts.removeValue(forKey: sessionID)
        let discardWasAccepted = discardSessions.remove(sessionID) != nil
        let session = ledger.activeOutbound[sessionID]
        let retired = ledger.finishOutbound(sessionID: sessionID, acceptedMove: operation == .move,
                                            acceptedCopy: operation == .copy)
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
        visibleImageRows.removeAll()
        autoHidePending = false
        setDropTargeted(false)
        clearPreviews()
    }

    private func clearPreviews() {
        thumbnailService.cancelAll()
        attemptedThumbnails.removeAll(keepingCapacity: false)
        thumbnailSizes.removeAll(keepingCapacity: false)
        thumbnailCosts.removeAll(keepingCapacity: false)
        thumbnails.removeAll(keepingCapacity: false)
    }

    package func setVisibleImageRows(_ ids: Set<UUID>) {
        guard panelVisible, visibleImageRows != ids else { return }
        visibleImageRows = ids
        requestVisibleThumbnails()
    }

    func saveImageAs(_ id: UUID) {
        Task {
            do {
                try await saveOwnedImage(id) { suggestedName, fileExtension in
                    let panel = NSSavePanel()
                    panel.title = "Save Image As…"
                    panel.nameFieldStringValue = suggestedName
                    if let type = UTType(filenameExtension: fileExtension) { panel.allowedContentTypes = [type] }
                    let response: NSApplication.ModalResponse
                    if let window = NSApp.keyWindow {
                        response = await panel.beginSheetModal(for: window)
                    } else {
                        response = await panel.begin()
                    }
                    if response == .cancel { return nil }
                    guard response == .OK, let url = panel.url else { throw CocoaError(.fileWriteUnknown) }
                    return url
                }
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    package func saveOwnedImage(_ id: UUID, chooseDestination: @MainActor (String, String) async throws -> URL?) async throws {
        guard let entry = entries.first(where: { $0.id == id && $0.kind == .ownedImage }),
              let artifact = ownedEntries[id] else { return }
        let ext = artifact.url.pathExtension
        let name = ((entry.displayName as NSString).lastPathComponent as NSString).deletingPathExtension
        let suggestion = (name.isEmpty || name.hasPrefix(".") ? "Image" : name) + "." + ext
        guard let destination = try await chooseDestination(suggestion, ext) else { return }

        try await Task.detached(priority: .utility) { [artifact] in
            defer { withExtendedLifetime(artifact) {} }
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            // Session cleanup owns this directory. A saved copy must outlive that cleanup.
            let session = artifact.url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            let target = destination.resolvingSymlinksInPath().standardizedFileURL
            guard destination.isFileURL, !target.path.hasPrefix(session.path + "/") else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let data = try Data(contentsOf: artifact.url, options: .mappedIfSafe)
            try data.write(to: destination, options: .atomic)
        }.value
    }

    public func revealInFinder(_ entry: ShelfEntry) {
        if entry.kind == .webLink { NSWorkspace.shared.open(entry.url) }
        else { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
    }

    private func refresh(allowAutoHide: Bool = true) {
        let retainedIDs = Set(ledger.entries.map(\.id)).union(ledger.undoSnapshot?.entries.map(\.id) ?? [])
        fileAccess = fileAccess.filter { retainedIDs.contains($0.key) }
        ownedEntries = ownedEntries.filter { retainedIDs.contains($0.key) }
        if entries != ledger.entries {
            autoHidePending = allowAutoHide && panelVisible && ledger.entries.isEmpty
            entries = ledger.entries
        }
        if selectedEntryID != ledger.frontEntry?.id { selectedEntryID = ledger.frontEntry?.id }
        requestVisibleThumbnails()
        notifyReadiness()
    }

    private func requestVisibleThumbnails() {
        guard panelVisible, showFilePreviews else { return }
        let front = frontEntry.flatMap { entry in
            entry.kind == .webLink || entry.isDirectory ? nil : entry
        }
        let frontID = front?.id
        let rearEntries = deckPreviewEntries
        let visible = visibleImageRows
        let rows = entries.lazy.filter {
            ($0.isPhoto || $0.isPDF) && $0.id != frontID && visible.contains($0.id)
        }.prefix(5) // 153 pt viewport, including partial rows at either edge.
        var sizes = Dictionary(uniqueKeysWithValues: rearEntries.map { ($0.id, 96) })
        // A 32 pt row needs 64 px on Retina. Reuse a larger deck preview if present.
        for entry in rows where sizes[entry.id] == nil { sizes[entry.id] = 64 }
        if let front { sizes[front.id] = 288 }
        let targets = entries.filter { sizes[$0.id] != nil }
        guard sizes != thumbnailSizes else { return }
        let retained = Set(sizes.keys.filter { thumbnailSizes[$0] == sizes[$0] })
        thumbnailSizes = sizes
        attemptedThumbnails.formIntersection(retained)
        thumbnailCosts = thumbnailCosts.filter { retained.contains($0.key) }
        if thumbnails.keys.contains(where: { !retained.contains($0) }) {
            thumbnails = thumbnails.filter { retained.contains($0.key) }
        }
        thumbnailService.update(entries: targets.filter { !attemptedThumbnails.contains($0.id) }, maxPixelsByID: sizes,
                                access: fileAccess, artifacts: ownedEntries) { [weak self] id, size, image, cost in
            guard let self, self.thumbnailSizes[id] == size else { return }
            self.attemptedThumbnails.insert(id)
            if let image, cost <= 4 * 1024 * 1024 - self.decodedThumbnailBytes {
                self.thumbnailCosts[id] = cost
                self.thumbnails[id] = image
            }
        }
    }
}
