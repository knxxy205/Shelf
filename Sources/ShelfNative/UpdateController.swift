import AppKit
import Combine
import Sparkle

/// Sparkle owns discovery, signature verification and installation. Shelf owns the
/// readiness gate; no staged references are cleared to make an update possible.
@MainActor
package final class UpdateController: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    @Published package private(set) var status = "Updates are not configured for this build."
    @Published package private(set) var canCheck = false
    @Published package private(set) var automaticChecks = false
    @Published package private(set) var updateAvailable = false
    var onChange: (() -> Void)?
    package var isUIReady: () -> Bool = { true }
    var onPresent: (() -> Void)?
    var onDismiss: (() -> Void)?
    private let store: ShelfStore
    private let bundle: Bundle
    private var controller: SPUStandardUpdaterController?
    private var observations: [NSKeyValueObservation] = []
    private var pendingInstall: (() -> Void)?
    private var installationRequested = false
    private var terminationWaiting = false
    private var ingressFrozen = false
    private var started = false
    private var evaluatingReadiness = false

    package init(store: ShelfStore, bundle: Bundle = .main) {
        self.store = store
        self.bundle = bundle
        super.init()
    }

    package var isConfigured: Bool { controller != nil }

    package func startIfReady() {
        guard !started, isUIReady() else { return }
        started = true
        guard let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return }
        let qa = bundle.object(forInfoDictionaryKey: "ShelfUpdateMode") as? String == "local-qa"
        let loopback = ["localhost", "127.0.0.1", "::1"].contains(url.host ?? "")
        guard url.scheme == "https" || (qa && loopback && url.scheme == "http" && bundle.bundleIdentifier?.hasPrefix("app.shelf.qa.") == true) else {
            status = "Update configuration is invalid."
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        do {
            try controller.updater.start()
            observations = [
                controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } },
                controller.updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } }
            ]
            status = "Check for a new version of Shelf."
            refresh()
            // Isolated, opt-in QA launch route. Never active in production or on relaunch B.
            if qa, ProcessInfo.processInfo.environment["SHELF_QA_CHECK_UPDATES"] == bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                Task { @MainActor [weak self] in self?.checkForUpdates() }
            }
        } catch {
            self.controller = nil
            status = "The updater could not start: \(error.localizedDescription)"
        }
        onChange?()
    }

    private func refresh() {
        canCheck = controller?.updater.canCheckForUpdates == true && pendingInstall == nil
        automaticChecks = controller?.updater.automaticallyChecksForUpdates == true
        onChange?()
    }

    package func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
        refresh()
    }

    package func checkForUpdates() {
        guard let controller, canCheck else { return }
        guard store.canInstallUpdate, isUIReady() else {
            status = "Finish moving your items and any imports before updating."
            let alert = NSAlert()
            alert.messageText = "Shelf is still in use"
            alert.informativeText = "Finish moving your items and any pending imports, then check again. Your items will stay on Shelf."
            alert.runModal()
            return
        }
        onPresent?()
        controller.checkForUpdates(nil)
    }

    package func readinessDidChange() {
        guard !evaluatingReadiness else { return }
        evaluatingReadiness = true
        defer { evaluatingReadiness = false }
        if let handler = pendingInstall, freezeIfSafe() {
            pendingInstall = nil
            status = "Installing update…"
            handler()
        }
        if terminationWaiting, freezeIfSafe() {
            terminationWaiting = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private func freezeIfSafe() -> Bool {
        guard store.canInstallUpdate, isUIReady() else { return false }
        // Synchronous MainActor gate: ingress cannot race this check and freeze.
        if !ingressFrozen {
            ingressFrozen = true
            store.acceptsNewWork = false
        }
        return true
    }

    package func terminationReply() -> NSApplication.TerminateReply {
        guard installationRequested else { return .terminateNow }
        if freezeIfSafe() { return .terminateNow }
        terminationWaiting = true
        status = "Finish moving your items before Shelf restarts."
        return .terminateLater
    }

    private func endCycle() {
        pendingInstall = nil
        installationRequested = false
        if terminationWaiting { terminationWaiting = false; NSApp.reply(toApplicationShouldTerminate: false) }
        if ingressFrozen { ingressFrozen = false; store.acceptsNewWork = true }
        refresh()
        onDismiss?()
    }

    package func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard isUIReady() else { throw NSError(domain: "ShelfUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Finish setting up Shelf before checking for updates."]) }
    }

    private func postponeInstallation(installHandler: @escaping () -> Void) -> Bool {
        installationRequested = true
        if freezeIfSafe() { return false }
        pendingInstall = installHandler
        status = "Update ready. Finish moving your items before restarting."
        refresh()
        return true
    }

    package func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        postponeInstallation(installHandler: installHandler)
    }

    package func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        installationRequested = true
        _ = freezeIfSafe()
    }

    package func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        updateAvailable = true
        status = "A new version of Shelf is available."
        onChange?()
    }

    private func finishUpdateCycle(error: (any Error)?) {
        if let error {
            let error = error as NSError
            let noUpdate = error.domain == SUSparkleErrorDomain && error.code == Int(SUError.noUpdateError.rawValue)
            if noUpdate { updateAvailable = false }
            status = noUpdate ? "You’re up to date." : "Update check finished: \(error.localizedDescription)"
            endCycle()
        } else if !installationRequested {
            status = "Check for a new version of Shelf."
            endCycle()
        }
    }

    package func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        finishUpdateCycle(error: error)
    }

    package func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) { endCycle() }
    package func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    /// Test seam for the readiness gates. Exercises the same state transitions
    /// as delegate delivery without starting an update or terminating the app.
    package func simulatePostponeRelaunch(installHandler: @escaping () -> Void) -> Bool {
        postponeInstallation(installHandler: installHandler)
    }
    package func simulateFinishCycle(error: (any Error)?) {
        finishUpdateCycle(error: error)
    }
    package func markUpdateAvailableForValidation() {
        updateAvailable = true
    }
    package var ingressFrozenForValidation: Bool { ingressFrozen }
    package var pendingInstallForValidation: (() -> Void)? { pendingInstall }
    package nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
    package nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }
    // Sparkle's standard user driver runs on the main thread (SPUUserDriver.h).
    // Its delegate protocol lacks the actor annotation in the pinned 2.10.1 SDK.
    package nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        MainActor.assumeIsolated {
            updateAvailable = true
            if handleShowingUpdate { onPresent?() }
            onChange?()
        }
    }
    package nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { if !installationRequested { onDismiss?() } }
    }
}
