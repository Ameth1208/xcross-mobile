// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import Combine
import CoreData
import Foundation
import UIKit

struct XCrossAppSummary: Identifiable {
    let id: String
    let name: String
    let expirationDate: Date
    let refreshedDate: Date
    let isHost: Bool

    var remaining: TimeInterval { expirationDate.timeIntervalSinceNow }
    var needsAttention: Bool { remaining <= 48 * 60 * 60 }
    var expiryLabel: String {
        guard remaining > 0 else { return XCrossText.text("Caducada", "Expired") }
        if remaining < 24 * 60 * 60 {
            return XCrossText.text("Menos de 24 h", "Less than 24 h")
        }
        let days = Int(ceil(remaining / (24 * 60 * 60)))
        return XCrossText.text("\(days) días", "\(days) days")
    }

    var validityFraction: Double {
        let duration = expirationDate.timeIntervalSince(refreshedDate)
        guard duration > 0 else { return 0 }
        return min(1, max(0, remaining / duration))
    }
}

@MainActor
final class XCrossDashboardModel: ObservableObject {
    enum ConnectionState { case unchecked, checking, connected, unavailable }

    @Published private(set) var apps: [XCrossAppSummary] = []
    @Published private(set) var isSignedIn = false
    @Published private(set) var hasPairing = false
    @Published private(set) var connection: ConnectionState = .unchecked
    @Published private(set) var bootstrapError: String?
    @Published private(set) var dataError: String?
    @Published private(set) var backgroundStatus: UIBackgroundRefreshStatus = .denied
    private var observations = Set<AnyCancellable>()

    init() {
        NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.connection = .unchecked
                self?.reload()
            }
            .store(in: &observations)
        reload()
    }

    func reload() {
        isSignedIn = AuthManager.shared.isAuthenticated
        hasPairing = PairingFileManager.shared.hasPairingFile()
        bootstrapError = UserDefaults.standard.string(forKey: XCrossBootstrap.errorKey)
        backgroundStatus = UIApplication.shared.backgroundRefreshStatus
        guard DatabaseManager.shared.isStarted else { return }

        do {
            let request = InstalledApp.activeAppsFetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "expirationDate", ascending: true)]
            let installed = try DatabaseManager.shared.viewContext.fetch(request)
            apps = installed.map { app in
                XCrossAppSummary(id: app.bundleIdentifier, name: app.name,
                                 expirationDate: min(app.expirationDate, app.appExtensions.map(\.expirationDate).min() ?? app.expirationDate),
                                 refreshedDate: app.refreshedDate,
                                 isHost: app.bundleIdentifier == StoreApp.altstoreAppID)
            }.sorted { $0.expirationDate < $1.expirationDate }
            XCrossExpiryNotifications.shared.update(apps: apps)
            dataError = nil
        } catch {
            dataError = XCrossText.text("No se pudo leer la lista de aplicaciones.", "The application list could not be read.")
        }
    }

    func checkConnection() async {
        guard connection != .checking, !AppManager.shared.isActivelyManagingAnyApp,
              !XCrossRefreshCoordinator.shared.isRefreshing else { return }
        connection = .checking
        do {
            guard PairingFileManager.shared.hasPairingFile() else {
                connection = .unavailable
                return
            }
            try await XCrossEngineBootstrap.ensureStarted()
            // A saved file alone is not proof that the local device is reachable.
            _ = try await fetchUDID(forceLive: true)
            connection = .connected
        } catch {
            connection = .unavailable
        }
        reload()
    }
}
