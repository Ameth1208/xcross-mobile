// SPDX-License-Identifier: AGPL-3.0-or-later
import AppIntents

/// A foreground Shortcut action is deliberate: the user can run it on charger connection,
/// but iOS may require an unlocked phone. It never promises an invisible scheduled launch.
@available(iOS 17, tvOS 17, *)
struct XCrossRenewDueAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "Renovar apps"
    static var description = IntentDescription("Abre XCross Mobile y renueva las aplicaciones próximas a vencer. El iPhone debe estar desbloqueado y la VPN local activa.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard AuthManager.shared.isAuthenticated, PairingFileManager.shared.hasPairingFile() else {
            return .result(dialog: "Abre XCross Mobile y completa el inicio de sesión y el emparejamiento.")
        }
        let coordinator = XCrossRefreshCoordinator.shared
        guard coordinator.automaticRefreshEnabled else {
            return .result(dialog: "La renovación automática está desactivada en XCross Mobile.")
        }
        if coordinator.isRefreshing || AppManager.shared.isActivelyManagingAnyApp {
            return .result(dialog: "XCross Mobile ya está gestionando una aplicación. Revisa Actividad al terminar.")
        }
        try await DatabaseManager.shared.start()
        // Join the same boot task as AppDelegate; restarting minimuxer is not idempotent.
        try await XCrossEngineBootstrap.ensureStarted()
        await coordinator.reconcileAfterLaunch()
        let result = await coordinator.refreshDue()
        if result.failedCount > 0 || result.pendingCount > 0 {
            return .result(dialog: "Verificadas: \(result.verifiedCount). Pendientes de comprobar: \(result.pendingCount). Con errores: \(result.failedCount). Revisa Actividad en XCross Mobile.")
        }
        if result.verifiedCount > 0 {
            return .result(dialog: "Se renovaron y verificaron \(result.verifiedCount) aplicaciones.")
        }
        // The dashboard can start a refresh while this intent awaits bootstrap.
        // A skipped duplicate is ongoing work, not evidence that nothing is due.
        if coordinator.isRefreshing || AppManager.shared.isActivelyManagingAnyApp {
            return .result(dialog: "La renovación ya está en curso en XCross Mobile. Revisa Actividad al terminar.")
        }
        return .result(dialog: "No hay renovaciones pendientes de intentar ahora. Las aplicaciones con errores respetan el intervalo de reintento.")
    }
}
