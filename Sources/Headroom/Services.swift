import Foundation
import ServiceManagement
import UserNotifications

/// True when running from a real .app bundle (not `swift run`), which login items and notifications need.
var isBundledApp: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

enum LoginItem {
    static var isEnabled: Bool {
        guard isBundledApp else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    static var needsApproval: Bool {
        isBundledApp && SMAppService.mainApp.status == .requiresApproval
    }

    /// Returns an error message to show, or nil on success.
    @discardableResult
    static func set(_ enabled: Bool) -> String? {
        guard isBundledApp else { return "Open at login works once Headroom is installed as an app." }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return "macOS refused the change: \(error.localizedDescription)"
        }
    }
}

enum Notifier {
    static func requestPermission() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        guard isBundledApp else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
