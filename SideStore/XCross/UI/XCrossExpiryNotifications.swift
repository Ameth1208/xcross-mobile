// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import Foundation
import UserNotifications

/// Reminders use the stored profile expiry, never a fabricated seven-day date.
/// They remain useful if iOS does not grant another background refresh window.
@MainActor
final class XCrossExpiryNotifications {
    static let shared = XCrossExpiryNotifications()
    private var updateTask: Task<Void, Never>?
    private let prefix = "xcross.expiry."

    func refreshFromDatabase() {
        guard DatabaseManager.shared.isStarted,
              let installed = try? DatabaseManager.shared.viewContext.fetch(InstalledApp.activeAppsFetchRequest()) else { return }
        update(apps: installed.map { app in
            XCrossAppSummary(id: app.bundleIdentifier, name: app.name,
                             expirationDate: min(app.expirationDate, app.appExtensions.map(\.expirationDate).min() ?? app.expirationDate),
                             refreshedDate: app.refreshedDate,
                             isHost: app.bundleIdentifier == StoreApp.altstoreAppID)
        })
    }

    func update(apps: [XCrossAppSummary]) {
        updateTask?.cancel()
        updateTask = Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let existing = await center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            let wanted = Set(apps.flatMap { [prefix + $0.id + ".24h", prefix + $0.id + ".4h"] })
            let obsolete = existing.filter { $0.identifier.hasPrefix(prefix) && !wanted.contains($0.identifier) }.map(\.identifier)
            center.removePendingNotificationRequests(withIdentifiers: obsolete)
            for app in apps {
                for (suffix, hours) in [("24h", 24.0), ("4h", 4.0)] {
                    guard !Task.isCancelled else { return }
                    let identifier = prefix + app.id + "." + suffix
                    let date = app.expirationDate.addingTimeInterval(-hours * 60 * 60)
                    guard date > Date() else {
                        center.removePendingNotificationRequests(withIdentifiers: [identifier])
                        continue
                    }
                    let content = UNMutableNotificationContent()
                    content.title = XCrossText.text("Una firma está por caducar", "A signature is nearing expiry")
                    let name = app.isHost ? "XCross Mobile" : app.name
                    content.body = XCrossText.text("Abre XCross Mobile y renueva \(name). Activa antes la VPN local.",
                                                  "Open XCross Mobile and refresh \(name). Enable the local VPN first.")
                    content.sound = .default
                    let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    do {
                        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                    } catch {
                        // A disabled/unavailable notification service must not prevent signing.
                    }
                }
            }
        }
    }
}
