// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import UIKit
import UserNotifications
import BackgroundTasks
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
    @Published private(set) var isPairing = false
    @Published private(set) var pairingMessage = ""
    @Published private(set) var pairingPIN: String?
    @Published private(set) var pairingHostName: String?
    @Published private(set) var shouldShowPairingStatus = false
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
    private var pairingBackgroundTask = UIBackgroundTaskIdentifier.invalid
    private var continuedPairingTask: BGTask?
    private var pairingCountdown: Task<Void, Never>?
    private var pairingBackgroundTaskWarning = false
    private var pairingBackgroundTaskIssue: String?
    private var activePairingSessionID: UUID?

    var selectedTeam: XCrossSigningTeam? {
        account?.teams.first { $0.identifier == account?.selectedTeamIdentifier }
    }

    var dueCount: Int {
        state.applications.filter {
            state.pending[$0.id.uuidString] != nil || XCrossRefreshPolicy.standard.isDue(
                expirationDate: $0.expirationDate, refreshedDate: $0.refreshedAt)
        }.count
    }

    func iconURL(for application: XCrossManagedApplication) -> URL? {
        store?.iconURL(named: application.iconFileName)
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
            connectionStatus = hasPairing ? "Sin comprobar" : "Listo para enlazar"
            account = try await engine.account()
            try mergeInstalledHost()
            await restoreMissingAppIcons()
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
        guard hasPairing else {
            connectionStatus = "Listo para enlazar"
            return
        }
        let connected = await checkConnection(showError: false)
        if connected,
           !ProcessInfo.processInfo.arguments.contains("--xcross-network-diagnostics"),
           state.settings.automaticRefresh, account != nil {
            _ = await refresh(manual: false)
        }
    }

    func startOnDevicePairing() async {
        await startup()
        guard !isBusy, !isPairing, let transport else { return }

        let sessionID = UUID()
        activePairingSessionID = sessionID
        let hostName = "XCross Mobile \(UUID().uuidString.suffix(6))"
        pairingHostName = hostName
        pairingPIN = nil
        shouldShowPairingStatus = true
        pairingBackgroundTaskWarning = false
        pairingBackgroundTaskIssue = nil
        pairingMessage = "Preparando el enlace seguro…"
        connectionStatus = "Esperando autorización en Ajustes"
        isPairing = true

        let notifications = UNUserNotificationCenter.current()
        _ = try? await notifications.requestAuthorization(options: [.alert, .sound])

        beginPairingBackgroundTask(for: sessionID)
        if #available(iOS 26.0, *) {
            if !XCrossPairingBackground.isRegistered {
                pairingBackgroundTaskWarning = true
                pairingBackgroundTaskIssue = "iOS no registró la tarea de emparejamiento."
            }
        } else {
            pairingBackgroundTaskWarning = true
            pairingBackgroundTaskIssue = "Esta versión de iOS no admite la espera continua en segundo plano."
        }

        pairingMessage = pairingBackgroundTaskWarning
            ? "\(pairingBackgroundTaskIssue ?? "iOS no pudo mantener el enlace en segundo plano.") Deja XCross Mobile abierta mientras autorizas el enlace en Ajustes."
            : "XCross está preparando el servicio seguro para anunciarse como «\(hostName)»."
        do {
            try transport.startOnDevicePairing(
                hostName: hostName,
                onReady: { [weak self] in
                    guard let self, self.activePairingSessionID == sessionID else { return }
                    self.submitPairingBackgroundTaskIfPossible()
                    self.pairingMessage = self.pairingBackgroundTaskWarning
                        ? "XCross está listo, pero la espera en segundo plano no está disponible. Deja esta app abierta mientras en Ajustes → Privacidad y seguridad → Modo de desarrollador → Macs enlazados → Otros dispositivos tocas «\(hostName)»."
                        : "XCross está listo. En Ajustes → Privacidad y seguridad → Modo de desarrollador → Macs enlazados → Otros dispositivos toca «\(hostName)». No elijas una entrada XCross Mobile antigua; el PIN aparecerá aquí al iniciar el enlace."
                    self.postPairingNotification(
                        identifier: "xcross.pairing.ready",
                        title: "XCross Mobile está listo",
                        body: "En Ajustes → Modo de desarrollador → Macs enlazados → Otros dispositivos toca «\(hostName)»."
                    )
                },
                onAdvertisingFailure: { [weak self] message in
                    guard let self, self.activePairingSessionID == sessionID else { return }
                    self.activePairingSessionID = nil
                    self.isPairing = false
                    self.pairingBackgroundTaskWarning = true
                    self.pairingBackgroundTaskIssue = message
                    self.connectionStatus = "No se pudo anunciar"
                    self.pairingMessage = message
                    self.shouldShowPairingStatus = true
                    self.finishPairingBackgroundTask(success: false)
                },
                onPIN: { [weak self] pin in
                    guard let self, self.activePairingSessionID == sessionID else { return }
                    self.isPairing = true
                    self.pairingPIN = pin
                    self.connectionStatus = "Código de emparejamiento recibido"
                    self.pairingMessage = self.pairingBackgroundTaskWarning
                        ? "Código recibido para «\(hostName)». XCross volvió a recibir el enlace; escribe el PIN si iOS lo solicita."
                        : "Código recibido para «\(hostName)». Escríbelo en la pantalla de iOS si lo solicita."
                    self.updatePairingBackgroundTask(subtitle: "Código de emparejamiento: \(pin)")
                    self.postPairingNotification(
                        identifier: "xcross.pairing.pin",
                        title: "Código de XCross Mobile",
                        body: "Tu código de emparejamiento es \(pin)."
                    )
                },
                completion: { [weak self] result in
                    guard let self, self.activePairingSessionID == sessionID else { return }
                    self.activePairingSessionID = nil
                    self.isPairing = false
                    switch result {
                    case .success:
                        self.finishPairingBackgroundTask(success: true)
                        self.shouldShowPairingStatus = false
                        self.pairingPIN = nil
                        self.hasPairing = true
                        self.connectionStatus = "Emparejamiento guardado"
                        self.pairingMessage = "iPhone enlazado. Activando LocalDevVPN…"
                        self.activateLocalVPN()
                    case .failure(let error):
                        self.finishPairingBackgroundTask(success: false)
                        self.shouldShowPairingStatus = true
                        self.connectionStatus = "No se pudo enlazar"
                        self.pairingMessage = Self.friendly(error)
                        self.errorMessage = Self.friendly(error)
                    }
                }
            )
        } catch {
            activePairingSessionID = nil
            isPairing = false
            shouldShowPairingStatus = true
            finishPairingBackgroundTask(success: false)
            connectionStatus = "No se pudo enlazar"
            pairingMessage = Self.friendly(error)
            errorMessage = Self.friendly(error)
        }
    }

    private func submitPairingBackgroundTaskIfPossible() {
        guard #available(iOS 26.0, *), !pairingBackgroundTaskWarning else { return }
        guard UIApplication.shared.applicationState == .active else {
            pairingBackgroundTaskWarning = true
            pairingBackgroundTaskIssue = "Vuelve a XCross y espera a que aparezca el nombre actual antes de abrir Ajustes."
            return
        }
        do {
            // Submit only after the TCP listener and Bonjour host are ready.
            // Starting the task before setup leaves it at near-zero progress,
            // which iOS was expiring almost immediately after backgrounding.
            try XCrossPairingBackground.submit()
        } catch {
            pairingBackgroundTaskWarning = true
            pairingBackgroundTaskIssue = Self.friendly(error)
        }
    }

    @available(iOS 26.0, *)
    func attachPairingBackgroundTask(_ task: BGContinuedProcessingTask) {
        guard isPairing, let sessionID = activePairingSessionID, continuedPairingTask == nil else {
            task.setTaskCompleted(success: false)
            return
        }
        continuedPairingTask = task
        let authorizationSeconds: Int64 = 120
        let startedAt = ContinuousClock.now
        let progress = task.progress
        progress.totalUnitCount = authorizationSeconds
        progress.completedUnitCount = 0
        if let pairingPIN {
            updatePairingBackgroundTask(subtitle: "Código de emparejamiento: \(pairingPIN)")
        } else {
            updatePairingBackgroundTask(subtitle: "Quedan \(authorizationSeconds) s para autorizar")
        }
        // Report elapsed time in the bounded authorization window. Keep the PIN
        // visible if it has arrived while the user finishes in Settings.
        pairingCountdown = Task { [weak self, weak task] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                guard let self, let task, self.activePairingSessionID == sessionID,
                      self.continuedPairingTask === task else { return }
                let elapsed = startedAt.duration(to: .now).components.seconds
                let remaining = authorizationSeconds - elapsed
                guard remaining > 0 else {
                    self.activePairingSessionID = nil
                    self.isPairing = false
                    self.pairingPIN = nil
                    self.connectionStatus = "Se agotó el tiempo para enlazar"
                    self.pairingMessage = "Toca Enlazar para abrir una nueva ventana de autorización."
                    self.transport?.stopOnDevicePairing()
                    self.finishPairingBackgroundTask(success: false)
                    return
                }
                progress.completedUnitCount = elapsed
                if self.pairingPIN == nil {
                    self.updatePairingBackgroundTask(subtitle: "Quedan \(remaining) s para autorizar")
                }
            }
        }
        task.expirationHandler = { [weak self, weak task] in
            Task { @MainActor in
                guard let self, let task, self.activePairingSessionID == sessionID,
                      self.continuedPairingTask === task else { return }
                self.pairingCountdown?.cancel()
                self.pairingCountdown = nil
                self.continuedPairingTask = nil
                task.setTaskCompleted(success: false)
                if self.pairingBackgroundTask == .invalid {
                    self.pairingBackgroundTaskExpired()
                }
            }
        }
    }

    private func beginPairingBackgroundTask(for sessionID: UUID) {
        pairingBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "XCross pairing") { [weak self] in
            Task { @MainActor in
                guard let self, self.activePairingSessionID == sessionID else { return }
                self.endUIApplicationPairingTask()
                if self.continuedPairingTask == nil {
                    self.pairingBackgroundTaskExpired()
                }
            }
        }
    }

    private func updatePairingBackgroundTask(subtitle: String) {
        guard #available(iOS 26.0, *) else { return }
        guard let task = continuedPairingTask as? BGContinuedProcessingTask else { return }
        task.updateTitle("Enlazando XCross Mobile", subtitle: subtitle)
    }

    private func pairingBackgroundTaskExpired() {
        guard activePairingSessionID != nil else {
            finishPairingBackgroundTask(success: false)
            return
        }
        isPairing = false
        shouldShowPairingStatus = true
        pairingBackgroundTaskWarning = true
        connectionStatus = "Vuelve a XCross Mobile"
        pairingMessage = "iOS pausó la espera en segundo plano. Vuelve a esta pantalla: si la sesión sigue activa, el PIN aparecerá aquí. Si no llega, toca Enlazar para iniciar otro intento."
        postPairingNotification(
            identifier: "xcross.pairing.expired",
            title: "Vuelve a XCross Mobile",
            body: "iOS pausó la espera. Si la sesión sigue activa, el código aparecerá en XCross Mobile."
        )
        finishPairingBackgroundTask(success: false)
    }

    private func finishPairingBackgroundTask(success: Bool) {
        pairingCountdown?.cancel()
        pairingCountdown = nil
        if #available(iOS 26.0, *) {
            if let task = continuedPairingTask as? BGContinuedProcessingTask {
                continuedPairingTask = nil
                task.expirationHandler = nil
                if success {
                    task.progress.completedUnitCount = task.progress.totalUnitCount
                }
                task.setTaskCompleted(success: success)
            }
        }
        endUIApplicationPairingTask()
    }

    private func endUIApplicationPairingTask() {
        guard pairingBackgroundTask != .invalid else { return }
        let identifier = pairingBackgroundTask
        pairingBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    func activateLocalVPN() {
        guard !isBusy, !isPairing else { return }
        guard let url = URL(string: "localdevvpn://enable?scheme=xcross"),
              let appURL = URL(string: "localdevvpn://") else { return }
        guard UIApplication.shared.canOpenURL(appURL) else {
            errorMessage = "Instala LocalDevVPN desde App Store y vuelve a tocar “Activar conexión local”."
            return
        }
        connectionStatus = "Abriendo LocalDevVPN…"
        UIApplication.shared.open(url) { [weak self] success in
            guard !success else { return }
            Task { @MainActor in
                self?.connectionStatus = "No se pudo abrir LocalDevVPN"
                self?.errorMessage = "No se pudo iniciar LocalDevVPN. Ábrela y activa su conexión."
            }
        }
    }

    private func endPairingBackgroundTask() {
        guard pairingBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(pairingBackgroundTask)
        pairingBackgroundTask = .invalid
    }

    private func postPairingNotification(identifier: String, title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        Task { try? await center.add(request) }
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

    private func restoreMissingAppIcons() async {
        guard let store else { return }
        for app in state.applications where app.iconFileName == nil && !app.isSelf {
            guard let archive = try? store.originalURL(named: app.sourceArchive),
                  let data = try? await engine.iconData(sourceURL: archive),
                  let iconName = try? store.saveAppIcon(data, for: app.id) else { continue }
            try? persist { state in
                guard let index = state.applications.firstIndex(where: { $0.id == app.id }) else { return }
                state.applications[index].iconFileName = iconName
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

    @discardableResult
    func checkConnection(showError: Bool = true) async -> Bool {
        await perform("Comprobando conexión con el iPhone…", showError: showError) { [self] in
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
            if let iconData = signed.iconData, let iconName = try? store.saveAppIcon(iconData, for: app.id) {
                app.iconFileName = iconName
            }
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
    func removeApplication(_ applicationID: UUID, uninstallFromDevice: Bool) async -> Bool {
        await startup()
        guard !isBusy, let app = state.applications.first(where: { $0.id == applicationID }), !app.isSelf else {
            return false
        }
        let success = await perform(uninstallFromDevice ? "Desinstalando \(app.name)…" : "Quitando \(app.name) de XCross…") { [self] in
            guard let store else { throw XCrossMobileError.sourceMissing }
            if uninstallFromDevice {
                guard let transport else { throw XCrossMobileError.pairingRequired }
                _ = try await connectToDevice()
                try await transport.uninstallApplication(bundleIdentifier: app.descriptor.installedBundleIdentifier)
            }
            try persist { state in
                state.applications.removeAll { $0.id == applicationID }
                state.pending.removeValue(forKey: applicationID.uuidString)
                state.activity.append(XCrossActivity(applicationName: app.name, result: .verified,
                    message: uninstallFromDevice
                        ? "App desinstalada del iPhone y retirada de XCross."
                        : "App retirada de XCross; sigue instalada en el iPhone."))
            }
            try? store.removeOriginal(named: app.sourceArchive)
            try? store.removeIcon(named: app.iconFileName)
        }
        await scheduleNotifications()
        return success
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
                        if let iconData = signed.iconData,
                           let iconName = try? store.saveAppIcon(iconData, for: app.id) {
                            try persist { state in
                                guard let index = state.applications.firstIndex(where: { $0.id == app.id }) else { return }
                                state.applications[index].iconFileName = iconName
                            }
                        }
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
            if ProcessInfo.processInfo.arguments.contains("--xcross-network-diagnostics") {
                print("[XCross connection] \(String(reflecting: error))")
            }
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
            let activityMessage: String
            if Self.isFreeProfileAppLimit(error) {
                activityMessage = "Apple alcanzó el límite de apps con perfiles gratuitos. Libera un espacio y vuelve a intentarlo."
            } else if error is CancellationError {
                activityMessage = "Operación interrumpida; se comprobará antes de reintentar."
            } else if error is MinimuxerError {
                activityMessage = "No se pudo confirmar por la conexión local. Comprueba LocalDevVPN y vuelve a intentarlo."
            } else {
                activityMessage = "La operación no se completó. Abre los detalles para revisar el error y reintentar."
            }
            state.activity.append(XCrossActivity(applicationName: app.name, result: pending ? .pending : .failed,
                message: activityMessage))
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
        if isFreeProfileAppLimit(error) {
            return "Apple rechazó la instalación porque este iPhone llegó al límite de apps con perfiles gratuitos. Elimina una app instalada con ese perfil e inténtalo de nuevo con “Reintentar instalación”. La conexión local sí está funcionando."
        }
        if let error = error as? DeveloperPortalError {
            return "Apple: \(error.localizedDescription)"
        }
        if error is MinimuxerError {
            return "No se pudo completar la operación con el iPhone por LocalDevVPN. Comprueba la conexión en Ajustes; si la app quedó pendiente, usa “Reintentar instalación” después de corregir el problema."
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

    private static func isFreeProfileAppLimit(_ error: Error) -> Bool {
        guard let minimuxer = error as? MinimuxerError,
              case .installApp(let detail) = minimuxer else { return false }
        return detail.localizedCaseInsensitiveContains("maximum number of installed apps using a free developer profile")
    }
}
