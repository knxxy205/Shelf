import Foundation
import ShelfCore
import ShelfNative
import Sparkle

@MainActor
enum UpdateChecks {
    private struct Failure: Error { let message: String }
    private static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(message: message) }
    }
    private static func eventually(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message: "store did not settle")
    }

    static func run() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("shelf-update-checks-\(UUID())")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let suite = "app.shelf.update-checks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "Shelf.onboardingCompleted")
        defaults.set(false, forKey: "Shelf.hotkeyEnabled")
        defaults.set(false, forKey: "Shelf.shakeEnabled")
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShelfStore(defaults: defaults)
        store.artifactBaseForValidation = directory.appendingPathComponent("store")
        store.cleanOrphansForValidation = false
        defer { store.shutdown() }

        let stagingFile = directory.appendingPathComponent("kept.png")
        try Data([0x89]).write(to: stagingFile)

        let updates = UpdateController(store: store)
        updates.isUIReady = { true }
        try check(!updates.isConfigured, "unconfigured build reports not configured")

        // Busy store: postponement defers, does not clear anything or install.
        try check(store.stageDrop([stagingFile]), "staged local reference for busy readiness")
        try await eventually { store.entries.count == 1 && !store.hasPendingImports }
        try check(!store.canInstallUpdate, "staged reference blocks install readiness")
        var installed = 0
        try check(updates.simulatePostponeRelaunch { installed += 1 } == true, "busy store postpones relaunch")
        try check(installed == 0, "busy store never invokes install handler")
        try check(updates.pendingInstallForValidation != nil, "postponed install handler retained")
        try check(store.acceptsNewWork, "postponement alone does not freeze new work")
        try check(store.entries.count == 1, "busy state keeps the staged reference")

        // Hover blocks too; release then resume via readiness transition.
        store.setDropTargeted(true)
        try check(!store.canInstallUpdate, "hover blocks install readiness")
        store.setDropTargeted(false)

        // Clearing the deck is the user's action; the pending install resumes exactly once.
        store.clearAll()
        updates.readinessDidChange()
        try check(installed == 1, "idle store invokes the deferred install handler exactly once")
        try check(updates.pendingInstallForValidation == nil, "deferred handler released after single delivery")
        try check(updates.ingressFrozenForValidation, "install freeze enabled only on safe path")
        try check(store.acceptsNewWork == false, "ingress stays frozen through the install transition")
        updates.simulateFinishCycle(error: NSError(domain: SUSparkleErrorDomain, code: 4011))
        try check(store.acceptsNewWork, "failed install cycle restores ingress")

        // A canceled update cycle restores ingress and clears pending state.
        store.clearAll()
        try await eventually { store.entries.isEmpty && store.canInstallUpdate }
        try check(store.stageDrop([stagingFile]), "busy again for cancellation path")
        try await eventually { store.entries.count == 1 && !store.hasPendingImports }
        try check(!store.canInstallUpdate, "busy again blocks install")
        var canceled = 0
        try check(updates.simulatePostponeRelaunch { canceled += 1 } == true, "second postponement defers")
        updates.simulateFinishCycle(error: NSError(domain: SUSparkleErrorDomain, code: 4011))
        try check(canceled == 0, "canceled cycle never runs the install handler")
        try check(store.acceptsNewWork, "canceled cycle unfreezes ingress")
        store.clearAll()
        try await eventually { store.entries.isEmpty && store.canInstallUpdate }

        // No-update error resets the available badge honestly.
        updates.markUpdateAvailableForValidation()
        try check(updates.updateAvailable, "valid update marks the available badge")
        updates.simulateFinishCycle(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        try check(!updates.updateAvailable, "no-update result clears the available state")
        try check(store.acceptsNewWork, "no-update cycle leaves normal work accepted")

        // Freeze rejects new browser work while an update is being installed.
        var freezing = 0
        try check(updates.simulatePostponeRelaunch { freezing += 1 } == false, "idle store proceeds without postponement")
        try check(freezing == 0, "safe path lets Sparkle proceed without invoking deferred handler")
        try check(updates.ingressFrozenForValidation && !store.acceptsNewWork, "safe path freezes new ingress before Sparkle terminates")
        try check(!store.stageDrop([stagingFile]), "frozen ingress rejects new drops")
        try check(!store.stageBrowserDrop([.link(URL(string: "https://example.com")!)]), "frozen ingress rejects browser drops")
        updates.simulateFinishCycle(error: NSError(domain: SUSparkleErrorDomain, code: 4011))
        try check(store.acceptsNewWork, "failed install cycle restores ingress")
        try check(freezing == 0, "immediate install path never invokes deferred handler")

        print("PASS: updater postponement, single-delivery install, cancellation, no-update reset, and ingress freeze")
    }
}
