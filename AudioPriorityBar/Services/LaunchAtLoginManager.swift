import Foundation
import ServiceManagement
import OSLog

@MainActor
final class LaunchAtLoginManager: ObservableObject {
    static let shared = LaunchAtLoginManager()

    private let logger = Logger(subsystem: "app.audioprioritybar", category: "LaunchAtLogin")
    private var isSyncing = false

    @Published var isEnabled: Bool {
        didSet {
            guard !isSyncing, isEnabled != oldValue else { return }
            if isEnabled {
                enableLaunchAtLogin()
            } else {
                disableLaunchAtLogin()
            }
        }
    }

    private init() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    private func enableLaunchAtLogin() {
        do {
            try SMAppService.mainApp.register()
        } catch {
            logger.error("Failed to enable launch at login: \(error.localizedDescription, privacy: .public)")
            syncStatus(false)
        }
    }

    private func disableLaunchAtLogin() {
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            logger.error("Failed to disable launch at login: \(error.localizedDescription, privacy: .public)")
            syncStatus(true)
        }
    }

    func refresh() {
        let newStatus = SMAppService.mainApp.status == .enabled
        syncStatus(newStatus)
    }

    private func syncStatus(_ newValue: Bool) {
        guard isEnabled != newValue else { return }
        isSyncing = true
        isEnabled = newValue
        isSyncing = false
    }
}
