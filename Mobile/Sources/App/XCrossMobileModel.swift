// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import UIKit
import UserNotifications
import SideSign
import Minimuxer

struct XCrossVerificationPrompt: Identifiable {
    let id = UUID()
    let request: TwoFactorRequest
}

struct XCrossAccountRepairPrompt: Identifiable {
    let id = UUID()
    let url: URL
    let message: String
}

@MainActor
final class XCrossMobileModel: ObservableObject {
    static let shared = XCrossMobileModel()
    @Published private(set) var state = XCrossMobileState()
    @Published private(set) var account: XCrossSigningAccount?
    @Published private(set) var isBusy = false
    @Published private(set) var phase = "Preparando XCross Mobile…"
    @Published private(set) var hasPairing = false
    @Published private(set) var connectionStatus = "Sin comprobar"
    @Published private(set) var needsReturnHome = false
    @Published var errorMessage: String?
    @Published var verificationPrompt: XCrossVerificationPrompt?
    @Published var accountRepairPrompt: XCrossAccountRepairPrompt?

    private var store: XCrossMobileStore?
    private var transport: XCrossDeviceTransport?
    private let engine = XCrossSigningEngine.shared
    private var started = false
    private var operationID: UUID?
    private var currentTask: Task<Bool, Never>?
    private var verification: CheckedContinuation<TwoFactorResponse, Never>?
    private var repair: CheckedContinuation<AccountRepairDecision, Never>?

    var selectedTeam: XCrossSigningTeam? {
        account?.teams.first { $0.identifier == account?.selectedTeamIdentifier }
    }

    var dueCount: Int {
        state.applications.filter {
            state.pending[$0.id.uuidString] != nil || XCrossRefreshPolicy.standard.isDue(
                expirationDate: $0.expirationDate, refreshedDate: $0.refreshedAt)
        }.count
    }

    func startup() async {
        guard !started else { return }
        started = true
        do {
            let store = try XCrossMobileStore()
            self.store = store
            let transport = XCrossDeviceTransport(store: store)
            self.transport = transport
            // Keep a failed bootstrap transfer for repair; do not discard an existing pairing.
            do { try transport.importBootstrapIfPresent() }
            catch { errorMessage = Self.friendly(error) }
            state = store.state
            hasPairing = transport.hasPairing
            account = try await engine.account()
            try mergeInstalledHost()
            phase = "Listo"
            await scheduleNotifications()
            XCrossBackgroundRefresh.schedule()
        } catch {
            started = false
            errorMessage = Self.friendly(error)
            phase = "Revisa la configuración"
        }
    }

    func becameActive() async {
        await startup()
        guard !isBusy else { return }
        if let transport {
            do {
                _ = try transport.importBootstrapIfPresent()
                hasPairing = transport.hasPairing
            } catch { errorMessage = Self.friendly(error) }
        }
        if state.settings.automaticRefresh, account != nil, hasPairing {
            _ = await refresh(manual: false)
        }
    }

    private func mergeInstalledHost() throws {
        let live = try XCrossSigningEngine.inspectInstalledHost()
        try persist { state in
            if let index = state.applications.firstIndex(where: \.isSelf) {
                let previous = state.applications[index].descriptor
                let sameIdentity = previous.installedBundleIdentifier == live.installedBundleIdentifier &&
                    previous.teamIdentifier == live.teamIdentifier && previous.version == live.version &&
                    previous.components.map(\.certificateSerialNumber) == live.components.map(\.certificateSerialNumber)
                // The embedded profile stays old after a successful profile-only refresh.
                if !sameIdentity || previous.expirationDate < live.expirationDate {
                    state.applications[index].descriptor = live
                }
            } else {
                state.applications.append(XCrossManagedApplication(descriptor: live, sourceArchive: nil,
                    isSelf: true, refreshedAt: Date()))
            }
        }
    }

    func signIn(appleID: String, password: String) async {
        _ = await perform("Conectando con Apple…") { [self] in
            account = try await engine.signIn(appleID: appleID, password: password,
                verificationHandler: { [weak self] request in
                    guard let self else { return .cancel }
                    return await self.requestVerification(request)
                }, accountRepairHandler: { [weak self] url, message in
                    guard let self else { return .cancel }
                    return await self.requestRepair(url: url, message: message)
                })
        }
    }

    func selectTeam(_ identifier: String) async {
        _ = await perform("Seleccionando equipo…") { [self] in
            account = try await engine.selectTeam(identifier: identifier)
        }
    }

    func signOut() async {
        _ = await perform("Cerrando sesión…") { [self] in
            try await engine.signOut()
            account = nil
        }
    }

    func importCertificate(from url: URL, password: String) async {
        _ = await perform("Importando certificado…") { [self] in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size < 2 * 1024 * 1024 else {
                throw XCrossMobileError.message("Selecciona el certificado .p12 usado para firmar la app.")
            }
            account = try await engine.importSigningIdentity(p12Data: Data(contentsOf: url), password: password.isEmpty ? nil : password)
        }
    }

    func importPairing(from url: URL) async {
        _ = await perform("Guardando emparejamiento…") { [self] in
            guard let transport else { throw XCrossMobileError.pairingRequired }
            _ = try transport.importPairing(from: url)
            hasPairing = true
            connectionStatus = "Emparejamiento guardado"
        }
    }

    func checkConnection() async {
        _ = await perform("Comprobando conexión con el iPhone…") { [self] in
            _ = try await connectToDevice()
            try await reconcilePending()
        }
    }

    func updateSettings(_ mutation: (inout XCrossMobileSettings) -> Void) {
        guard !isBusy else { return }
        do { try persist { mutation(&$0.settings) }; XCrossBackgroundRefresh.schedule() }
        catch { errorMessage = Self.friendly(error) }
    }

    func requestNotifications() async {
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            if allowed { await scheduleNotifications() }
            else { errorMessage = "Puedes activar los avisos en Ajustes → Notificaciones → XCross Mobile." }
        } catch { errorMessage = "No se pudo activar el aviso de caducidad." }
    }

    func importIPA(from url: URL) async {
        _ = await perform("Preparando IPA…") { [self] in
            guard let store, let transport else { throw XCrossMobileError.sourceMissing }
            guard selectedTeam != nil else { throw XCrossMobileError.accountRequired }
            let original = try store.copyOriginal(from: url)
            var retained = false
            defer {
                if !retained, let savedURL = try? store.originalURL(named: original) {
                    try? FileManager.default.removeItem(at: savedURL)
                }
            }
            let device = try await connectToDevice()
            phase = "Firmando con Apple…"
            let signed = try await engine.sign(sourceURL: store.originalURL(named: original),
                deviceUDID: device.udid, deviceName: device.name)
            defer { try? FileManager.default.removeItem(at: signed.workspaceURL) }
            try Task.checkCancellation()
            guard signed.descriptor.installedBundleIdentifier != Bundle.main.bundleIdentifier else {
                throw XCrossMobileError.message("Para renovar XCross Mobile, utiliza Renovar en su ficha.")
            }
            let existing = state.applications.first { $0.descriptor.installedBundleIdentifier == signed.descriptor.installedBundleIdentifier }
            var app = existing ?? XCrossManagedApplication(descriptor: signed.descriptor, sourceArchive: original,
                                                           isSelf: false, refreshedAt: .distantPast)
            let oldOriginal = app.sourceArchive
            app.sourceArchive = original
            try persist { state in
                if let index = state.applications.firstIndex(where: { $0.id == app.id }) { state.applications[index] = app }
                else { state.applications.append(app) }
            }
            retained = true
            try beginPending(app: app, expected: signed.descriptor, action: .install,
                             previousExpiration: nil)
            do {
                phase = "Instalando \(app.name)…"
                try await transport.install(signed)
                try confirmInstall(app.id)
                phase = "Comprobando instalación…"
                // An update may use the same valid profile; freshness is required for renewal, not app import.
                try await transport.verify(signed.descriptor, laterThan: nil)
                try verified(app.id, descriptor: signed.descriptor)
                if oldOriginal != original, let oldURL = try? store.originalURL(named: oldOriginal) {
                    try? FileManager.default.removeItem(at: oldURL)
                }
            } catch {
                try recordFailure(app, error: error)
                throw error
            }
        }
        await scheduleNotifications()
    }

    @discardableResult
    func refresh(manual: Bool, only applicationID: UUID? = nil) async -> Bool {
        await startup()
        if !manual, !state.settings.automaticRefresh { return true }
        let success = await perform("Comprobando renovaciones…", showError: manual) { [self] in
            guard let transport, let store else { throw XCrossMobileError.pairingRequired }
            let policy = XCrossRefreshPolicy.standard
            let candidates = state.applications.filter { app in
                (applicationID == nil || app.id == applicationID) && policy.shouldAttempt(
                    expirationDate: app.expirationDate, refreshedDate: app.refreshedAt,
                    hasUnresolvedAttempt: state.pending[app.id.uuidString] != nil,
                    nextRetryDate: app.nextRetryAt, manuallyRequested: manual)
            }.sorted { !$0.isSelf && $1.isSelf }
            guard !candidates.isEmpty else { return }
            let device: XCrossConnectedDevice
            do {
                guard selectedTeam != nil else { throw XCrossMobileError.accountRequired }
                device = try await connectToDevice()
            } catch {
                for app in candidates { try recordFailure(app, error: error) }
                throw error
            }
            try await reconcilePending()
            var firstError: Error?
            for snapshot in candidates {
                try Task.checkCancellation()
                guard let app = state.applications.first(where: { $0.id == snapshot.id }) else { continue }
                if !manual, !policy.shouldAttempt(expirationDate: app.expirationDate, refreshedDate: app.refreshedAt,
                    hasUnresolvedAttempt: state.pending[app.id.uuidString] != nil,
                    nextRetryDate: app.nextRetryAt) { continue }
                do {
                    phase = "Renovando \(app.name)…"
                    let unresolvedInstall = state.pending[app.id.uuidString].map {
                        $0.action == .install && !$0.installationConfirmed
                    } ?? false
                    do {
                        if unresolvedInstall { throw XCrossSigningError.requiresResigning }
                        let components = try await engine.renewProfiles(components: app.descriptor.components,
                            deviceUDID: device.udid, deviceName: device.name)
                        try Task.checkCancellation()
                        let renewed = XCrossAppDescriptor(name: app.descriptor.name, version: app.descriptor.version,
                            originalBundleIdentifier: app.descriptor.originalBundleIdentifier,
                            installedBundleIdentifier: app.descriptor.installedBundleIdentifier,
                            teamIdentifier: app.descriptor.teamIdentifier, components: components)
                        try beginPending(app: app, expected: renewed, action: .profiles, previousExpiration: app.expirationDate)
                        try await transport.installProfiles(components)
                        try await transport.verify(renewed, laterThan: app.expirationDate)
                        try verified(app.id, descriptor: renewed)
                    } catch XCrossSigningError.requiresResigning {
                        let source = app.isSelf ? Bundle.main.bundleURL : try store.originalURL(named: app.sourceArchive)
                        let signed = try await engine.sign(sourceURL: source, deviceUDID: device.udid, deviceName: device.name,
                            preferredBundleIdentifier: app.descriptor.installedBundleIdentifier, isSelf: app.isSelf)
                        defer { try? FileManager.default.removeItem(at: signed.workspaceURL) }
                        try Task.checkCancellation()
                        try beginPending(app: app, expected: signed.descriptor, action: .install,
                            previousExpiration: unresolvedInstall ? nil : app.expirationDate)
                        phase = app.isSelf ? "Reinstalando XCross Mobile; puede cerrarse…" : "Instalando \(app.name)…"
                        try await installSigned(signed, isSelf: app.isSelf)
                        try confirmInstall(app.id)
                        try await transport.verify(signed.descriptor, laterThan: unresolvedInstall ? nil : app.expirationDate)
                        try verified(app.id, descriptor: signed.descriptor)
                    }
                } catch {
                    try recordFailure(app, error: error)
                    if firstError == nil { firstError = error }
                    if error is CancellationError { throw error }
                }
            }
            account = try await engine.account()
            if let firstError { throw firstError }
        }
        await scheduleNotifications()
        XCrossBackgroundRefresh.schedule()
        return success
    }

    private func reconcilePending() async throws {
        guard let transport else { return }
        for pending in Array(state.pending.values) {
            try Task.checkCancellation()
            guard let app = state.applications.first(where: { $0.id == pending.applicationID }) else { continue }
            if pending.action == .install, !pending.installationConfirmed {
                // A profile on the device alone cannot prove that a secondary app installed.
                guard app.isSelf, let live = try? XCrossSigningEngine.inspectInstalledHost(),
                      live.installedBundleIdentifier == pending.expected.installedBundleIdentifier,
                      live.version == pending.expected.version,
                      live.components.map(\.certificateSerialNumber) == pending.expected.components.map(\.certificateSerialNumber),
                      live.components.map(\.profileUUID) == pending.expected.components.map(\.profileUUID) else { continue }
            }
            do {
                try await transport.verify(pending.expected, laterThan: pending.previousExpiration)
                try verified(app.id, descriptor: pending.expected)
            } catch is CancellationError { throw CancellationError() }
            catch { /* Remains pending until an install receipt or installed profile can verify it. */ }
        }
    }

    private func connectToDevice() async throws -> XCrossConnectedDevice {
        connectionStatus = "Comprobando…"
        do {
            guard let transport else { throw XCrossMobileError.pairingRequired }
            let device = try await transport.connect(settings: state.settings)
            try Task.checkCancellation()
            connectionStatus = "iPhone conectado"
            return device
        } catch {
            connectionStatus = "Sin conexión"
            throw error
        }
    }

    private func beginPending(app: XCrossManagedApplication, expected: XCrossAppDescriptor,
                              action: XCrossPendingAction, previousExpiration: Date?) throws {
        try persist { state in
            state.pending[app.id.uuidString] = XCrossPendingOperation(id: UUID(), applicationID: app.id,
                startedAt: Date(), action: action, expected: expected, previousExpiration: previousExpiration,
                installationConfirmed: false)
            state.activity.append(XCrossActivity(applicationName: app.name, result: .started,
                message: action == .profiles ? "Instalando perfiles renovados." : "Instalando la app firmada."))
        }
    }

    private func installSigned(_ signed: XCrossSignedIPA, isSelf: Bool) async throws {
        guard let transport else { throw XCrossMobileError.pairingRequired }
        let assertion = XCrossSelfInstallAssertion()
        defer {
            needsReturnHome = false
            assertion.end()
        }
        try await transport.install(signed, willInstall: { [self] in
            guard isSelf else { return }
            needsReturnHome = UIApplication.shared.applicationState == .active
            assertion.start { [weak self] in self?.cancelCurrentOperation() }
        })
    }

    private func confirmInstall(_ id: UUID) throws {
        try persist { $0.pending[id.uuidString]?.installationConfirmed = true }
    }

    private func verified(_ id: UUID, descriptor: XCrossAppDescriptor) throws {
        try persist { state in
            guard let index = state.applications.firstIndex(where: { $0.id == id }) else { return }
            state.applications[index].descriptor = descriptor
            state.applications[index].refreshedAt = Date()
            state.applications[index].failureCount = 0
            state.applications[index].nextRetryAt = nil
            state.pending.removeValue(forKey: id.uuidString)
            state.activity.append(XCrossActivity(applicationName: descriptor.name, result: .verified,
                message: "Instalación y vigencia del perfil comprobadas en el iPhone."))
        }
    }

    private func recordFailure(_ app: XCrossManagedApplication, error: Error) throws {
        try persist { state in
            guard let index = state.applications.firstIndex(where: { $0.id == app.id }) else { return }
            state.applications[index].failureCount += 1
            state.applications[index].nextRetryAt = XCrossRefreshPolicy.standard.retryDate(
                failureCount: state.applications[index].failureCount, expirationDate: app.expirationDate)
            let pending = state.pending[app.id.uuidString] != nil
            state.activity.append(XCrossActivity(applicationName: app.name, result: pending ? .pending : .failed,
                message: error is CancellationError ? "Operación interrumpida; se comprobará antes de reintentar." :
                    "No se pudo confirmar la renovación. Revisa cuenta, conexión y emparejamiento."))
        }
    }

    private func persist(_ mutation: (inout XCrossMobileState) throws -> Void) throws {
        guard let store else { throw XCrossMobileError.message("No se puede acceder a los datos de la app.") }
        try store.update(mutation)
        state = store.state
    }

    private func perform(_ label: String, showError: Bool = true,
                         operation: @escaping @MainActor () async throws -> Void) async -> Bool {
        guard !isBusy, !Task.isCancelled else { return false }
        let id = UUID()
        operationID = id
        isBusy = true
        phase = label
        let task = Task { @MainActor [self] in
            do { try await operation(); return true }
            catch {
                if showError { errorMessage = Self.friendly(error) }
                return false
            }
        }
        currentTask = task
        let timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 180_000_000_000) } catch { return }
            guard let self, self.operationID == id else { return }
            self.cancelCurrentOperation()
            self.phase = "Esperando a que el motor cierre la operación…"
            if showError { self.errorMessage = XCrossMobileError.timedOut.localizedDescription }
        }
        let result = await withTaskCancellationHandler(operation: { await task.value },
            onCancel: { task.cancel() })
        timeout.cancel()
        answerVerification(.cancel)
        answerRepair(.cancel)
        if operationID == id {
            operationID = nil
            currentTask = nil
            isBusy = false
            phase = result ? "Listo" : "Pendiente de revisar"
        }
        // Cancellation does not unlock the engine while a native install is still running.
        return result
    }

    func cancelCurrentOperation() {
        currentTask?.cancel()
        answerVerification(.cancel)
        answerRepair(.cancel)
    }

    private func requestVerification(_ request: TwoFactorRequest) async -> TwoFactorResponse {
        guard !Task.isCancelled else { return .cancel }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                verification?.resume(returning: .cancel)
                verification = continuation
                verificationPrompt = XCrossVerificationPrompt(request: request)
            }
        }, onCancel: { Task { @MainActor [weak self] in self?.answerVerification(.cancel) } })
    }

    func answerVerification(_ response: TwoFactorResponse) {
        let continuation = verification
        verification = nil
        verificationPrompt = nil
        continuation?.resume(returning: response)
    }

    private func requestRepair(url: URL, message: String) async -> AccountRepairDecision {
        guard !Task.isCancelled else { return .cancel }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                repair?.resume(returning: .cancel)
                repair = continuation
                accountRepairPrompt = XCrossAccountRepairPrompt(url: url, message: message)
            }
        }, onCancel: { Task { @MainActor [weak self] in self?.answerRepair(.cancel) } })
    }

    func answerRepair(_ decision: AccountRepairDecision) {
        let continuation = repair
        repair = nil
        accountRepairPrompt = nil
        continuation?.resume(returning: decision)
    }

    private func scheduleNotifications() async {
        let center = UNUserNotificationCenter.current()
        let authorization = await center.notificationSettings()
        guard authorization.authorizationStatus == .authorized || authorization.authorizationStatus == .provisional else { return }
        let old = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("xcross.expiry.") }
        center.removePendingNotificationRequests(withIdentifiers: old.map(\.identifier))
        for app in state.applications {
            for hours in [24, 2] {
                let date = app.expirationDate.addingTimeInterval(-TimeInterval(hours * 3600))
                guard date > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Renueva \(app.name)"
                content.body = "Su firma vence en unas \(hours) horas. Abre XCross Mobile con la VPN local activa."
                content.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
                try? await center.add(UNNotificationRequest(identifier: "xcross.expiry.\(app.id).\(hours)", content: content, trigger: trigger))
            }
        }
    }

    private static func friendly(_ error: Error) -> String {
        if error is CancellationError { return "La operación se interrumpió y queda pendiente de comprobar." }
        if let error = error as? XCrossMobileError { return error.localizedDescription }
        if let error = error as? XCrossSigningError { return error.localizedDescription }
        if let error = error as? DeveloperPortalError {
            return "Apple: \(error.localizedDescription)"
        }
        if error is MinimuxerError {
            return "No se pudo conectar con este iPhone. Activa LocalDevVPN y Wi-Fi, permite el acceso a la red local y comprueba el emparejamiento."
        }
        if let localized = (error as? LocalizedError)?.errorDescription,
           !localized.isEmpty {
            let detail = String(localized.prefix(360))
            if detail.contains("401") || detail.localizedCaseInsensitiveContains("unauthorized") {
                return "Apple rechazó la sesión (401). Comprueba la contraseña, desactiva la VPN durante el inicio de sesión y vuelve a intentarlo; si pide código, introdúcelo aquí."
            }
            return "Apple/servicio: \(detail)"
        }
        if (error as NSError).domain == NSURLErrorDomain { return "La conexión de red falló. Revisa Internet y vuelve a intentarlo." }
        return "No se pudo completar la operación. Revisa la cuenta de Apple, el equipo seleccionado y la conexión; vuelve a iniciar sesión si hace falta."
    }
}
