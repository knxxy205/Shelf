import Combine
import Foundation
import ServiceManagement

package enum LaunchAtLoginStatus: Equatable {
    case notRegistered, enabled, requiresApproval, notFound, unknown
}

@MainActor
package protocol LaunchAtLoginService {
    var status: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
    func openLoginItems()
}

@MainActor
private struct SystemLaunchAtLoginService: LaunchAtLoginService {
    var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .unknown
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}

@MainActor
package final class LaunchAtLoginSettings: ObservableObject {
    private let service: any LaunchAtLoginService
    @Published package private(set) var status: LaunchAtLoginStatus
    @Published package private(set) var errorMessage: String?

    convenience init() { self.init(service: SystemLaunchAtLoginService()) }

    package init(service: any LaunchAtLoginService) {
        self.service = service
        status = service.status
    }

    package var isEnabled: Bool { status == .enabled }

    var canToggle: Bool { canRequestRegistration || status == .enabled }
    private var canRequestRegistration: Bool { status == .notRegistered || status == .notFound }

    var detail: String {
        switch status {
        case .notRegistered, .enabled:
            "Start Shelf in the menu bar when you log in to your Mac."
        case .requiresApproval:
            "Approve Shelf in macOS Login Items before it can start at login."
        case .notFound:
            "Turn on to add Shelf to Login Items. For best results, open Shelf from Applications."
        case .unknown:
            "macOS didn't report whether Shelf can start at login."
        }
    }

    package func refresh() {
        let latest = service.status
        guard status != latest else { return }
        status = latest
        errorMessage = nil
    }

    package func setEnabled(_ enabled: Bool) {
        refresh()
        if enabled {
            guard canRequestRegistration else { return }
        } else {
            guard status == .enabled || status == .requiresApproval else { return }
        }

        errorMessage = nil
        do {
            if enabled { try service.register() } else { try service.unregister() }
            refresh()
            let isExpected = enabled ? (status == .enabled || status == .requiresApproval) : status == .notRegistered
            if !isExpected { errorMessage = "macOS did not confirm the change. Check Login Items in System Settings." }
        } catch {
            refresh()
            let action = enabled ? "enable" : "disable"
            errorMessage = "Couldn't \(action) Launch at Login. \(error.localizedDescription)"
        }
    }

    func openLoginItems() { service.openLoginItems() }
}
