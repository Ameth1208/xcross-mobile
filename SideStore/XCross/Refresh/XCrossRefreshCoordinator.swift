// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import CoreData
@preconcurrency import UIKit

struct XCrossRefreshSummary: Sendable {
    var verifiedCount = 0
    var failedCount = 0
    var pendingCount = 0
    var skippedCount = 0

    var backgroundFetchResult: UIBackgroundFetchResult {
        if failedCount > 0 || pendingCount > 0 { return .failed }
        return verifiedCount > 0 ? .newData : .noData
    }
}

private enum XCrossRefreshScope: Equatable { case due, all }

private struct XCrossEngineResults: @unchecked Sendable {
    let results: [String: Result<InstalledApp, Error>]
    let interrupted: Bool
}

/// Resolves exactly once even if timeout, cancellation and the engine callback race.
private final class XCrossEngineContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<XCrossEngineResults, Never>?
    private var result: XCrossEngineResults?

    func install(_ continuation: CheckedContinuation<XCrossEngineResults, Never>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(returning: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func finish(_ result: XCrossEngineResults) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }
}

@MainActor
final class XCrossRefreshCoordinator: ObservableObject {
    static let shared = XCrossRefreshCoordinator()

    @Published private(set) var isRefreshing = false
    @Published private(set) var statusMessage = "La renovación se intentará cuando iOS permita ejecutar la app."
    @Published private(set) var journal: [XCrossRefreshEvent] = []
    @Published private(set) var lastSummary: XCrossRefreshSummary?

    var automaticRefreshEnabled: Bool {
        get { UserDefaults.standard.isBackgroundRefreshEnabled }
        set {
            objectWillChange.send()
            UserDefaults.standard.isBackgroundRefreshEnabled = newValue
            UIApplication.shared.setMinimumBackgroundFetchInterval(newValue
                ? UIApplication.backgroundFetchIntervalMinimum : UIApplication.backgroundFetchIntervalNever)
        }
    }

    private var journalStore: XCrossRefreshJournalStore?
    private var activeGroup: RefreshGroup?
    private var activeContinuation: XCrossEngineContinuation?
    private var lastReconciliation: Date?
    private var defaultsObserver: AnyCancellable?
    private let policy = XCrossRefreshPolicy.standard

    private init() {
        do {
            journalStore = try XCrossRefreshJournalStore()
            publishJournal()
        } catch {
            statusMessage = "No se pudo leer el historial de renovación. No se iniciará una operación sin poder guardarla."
        }
        defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// Automatic entry point: obeys the shared setting, due window and durable retry delay.
    func refreshDue(presentingViewController: UIViewController? = nil) async -> XCrossRefreshSummary {
        await performRefresh(scope: .due, presentingViewController: presentingViewController)
    }

    /// Explicit user request: bypasses the automatic toggle and retry delay, never device checks.
    func refreshAll(presentingViewController: UIViewController? = nil) async -> XCrossRefreshSummary {
        await performRefresh(scope: .all, presentingViewController: presentingViewController)
    }

    /// The finite deadline only governs this fetch callback. It does not promise a periodic schedule.
    /// The engine owns and ends its finite background assertions; XCross creates no keepalive service.
    func performBackgroundFetch(completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let completion = XCrossBackgroundFetchCompletion(handler: completionHandler)
        let work = Task { @MainActor in
            let summary = await self.refreshDue()
            completion.finish(summary.backgroundFetchResult)
        }
        let deadline = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) }
            catch { return }
            guard !completion.finished else { return }
            work.cancel()
            self.cancelActiveAttempt()
            completion.finish(.failed)
        }
        Task { @MainActor in
            await work.value
            deadline.cancel()
        }
    }

    /// Called after the engine's database and pairing boot sequence. Interrupted self-installations
    /// remain pending until the live device exposes a newer profile for the executing identity.
    func reconcileAfterLaunch() async {
        guard !isRefreshing, !AppManager.shared.isActivelyManagingAnyApp,
              let store = journalStore, !store.state.pending.isEmpty else { return }
        if let lastReconciliation, Date().timeIntervalSince(lastReconciliation) < 30 { return }
        lastReconciliation = Date()
        isRefreshing = true
        defer { isRefreshing = false }
        statusMessage = "Comprobando renovaciones pendientes en el iPhone…"
        do {
            try await DatabaseManager.shared.start()
            for pending in store.state.pending.values { try restoreUnverifiedDates(pending.app) }
            try await XCrossEngineBootstrap.ensureStarted(forRefresh: true)
            let evidence = try await XCrossProfileVerifier.installedProfiles()
            try Task.checkCancellation()
            let now = Date()
            var summary = XCrossRefreshSummary()
            for pending in Array(store.state.pending.values) {
                if let expiration = XCrossProfileVerifier.verifiedExpiration(for: pending.app, profiles: evidence, now: now) {
                    try recordVerified(pending.app, expiration: expiration)
                    summary.verifiedCount += 1
                } else if now.timeIntervalSince(pending.startedAt) >= 120 {
                    // A process exit is not success. Do not keep a lost attempt pending forever.
                    try recordFailure(pending.app, state: .interrupted,
                        message: "La operación se interrumpió y no se pudo verificar una fecha nueva. Se volverá a intentar.")
                    summary.failedCount += 1
                } else {
                    summary.pendingCount += 1
                }
            }
            finish(summary)
        } catch {
            // Keep the existing pending records when VPN/network/device verification is unavailable.
            XCrossExpiryNotifications.shared.refreshFromDatabase()
            statusMessage = "Hay renovaciones pendientes de verificar. Activa la VPN local y vuelve a abrir la app."
        }
    }

    private func performRefresh(scope: XCrossRefreshScope,
                                presentingViewController: UIViewController?) async -> XCrossRefreshSummary {
        guard !isRefreshing, !AppManager.shared.isActivelyManagingAnyApp else {
            return XCrossRefreshSummary(skippedCount: 1)
        }
        guard scope == .all || automaticRefreshEnabled else {
            statusMessage = "La renovación automática está desactivada."
            return XCrossRefreshSummary()
        }
        if scope == .due && (!AuthManager.shared.isAuthenticated || !PairingFileManager.shared.hasPairingFile()) {
            statusMessage = "Completa el inicio de sesión y el emparejamiento antes de activar la renovación."
            return XCrossRefreshSummary(skippedCount: 1)
        }
        if journalStore == nil {
            // File protection can temporarily prevent a cold background launch from
            // opening the journal. Retry on later foreground attempts without erasing it.
            journalStore = try? XCrossRefreshJournalStore()
            publishJournal()
        }
        guard let store = journalStore else {
            statusMessage = "No se puede guardar el estado de renovación. No se inició ninguna firma."
            let summary = XCrossRefreshSummary(failedCount: 1)
            lastSummary = summary
            return summary
        }
        isRefreshing = true
        defer {
            activeGroup = nil
            activeContinuation = nil
            isRefreshing = false
        }
        statusMessage = "Comprobando qué aplicaciones necesitan renovar su firma…"
        var attempted: [XCrossRefreshAppSnapshot] = []
        var summary = XCrossRefreshSummary()
        do {
            try Task.checkCancellation()
            try await DatabaseManager.shared.start()
            try Task.checkCancellation()
            let context = DatabaseManager.shared.viewContext
            let available = InstalledApp.fetchAppsForRefreshingAll(in: context)
            let now = Date()
            let chosen = available.filter { app in
                let snapshot = Self.snapshot(app)
                let manuallyRequested = scope == .all
                if !manuallyRequested, let pending = store.state.pending[snapshot.bundleIdentifier],
                   now.timeIntervalSince(pending.startedAt) < 120 { return false }
                let hasUnresolvedAttempt = store.state.retries[snapshot.bundleIdentifier] != nil ||
                    store.state.pending[snapshot.bundleIdentifier] != nil
                return policy.shouldAttempt(expirationDate: snapshot.expirationDate,
                    refreshedDate: snapshot.refreshedDate, hasUnresolvedAttempt: hasUnresolvedAttempt,
                    nextRetryDate: store.state.retries[snapshot.bundleIdentifier]?.nextRetryDate,
                    now: now, manuallyRequested: manuallyRequested)
            }
            guard !chosen.isEmpty else {
                let summary = XCrossRefreshSummary(skippedCount: available.count)
                statusMessage = available.isEmpty ? "Aún no hay aplicaciones para renovar." : "No hay renovaciones pendientes de intentar ahora."
                lastSummary = summary
                return summary
            }
            // PipelineRunner uses concurrent tasks internally. Submit one app at a time,
            // and persist its result before the host is allowed to replace this process.
            let ordered = chosen.filter { $0.bundleIdentifier != StoreApp.altstoreAppID } +
                          chosen.filter { $0.bundleIdentifier == StoreApp.altstoreAppID }
            for (index, app) in ordered.enumerated() {
                try Task.checkCancellation()
                let previous = Self.snapshot(app)
                attempted = [previous]
                let attemptID = UUID()
                try store.update { state in
                    state.pending[previous.bundleIdentifier] = XCrossPendingRefresh(attemptID: attemptID, startedAt: Date(), app: previous)
                    state.events.append(Self.event(previous, state: .started,
                        message: "Renovación iniciada. Pendiente de confirmación del dispositivo."))
                }
                publishJournal()
                statusMessage = "Renovando \(index + 1) de \(ordered.count): \(previous.name)…"
                do {
                    try await XCrossEngineBootstrap.ensureStarted(forRefresh: true)
                } catch {
                    try recordFailure(previous, message: "No se pudo preparar la conexión con el iPhone. Revisa el emparejamiento y la VPN local.")
                    summary.failedCount += 1
                    attempted = []
                    continue
                }
                let engine = await runEngine([app], presentingViewController: presentingViewController)
                if engine.interrupted || Task.isCancelled {
                    try markPending([previous], message: "La ejecución se interrumpió. La firma no se marcará como renovada hasta comprobar el perfil instalado.")
                    summary.pendingCount += 1
                    summary.skippedCount += ordered.count - index - 1
                    finish(summary)
                    return summary
                }
                guard let outcome = engine.results[previous.bundleIdentifier] else {
                    try markPending([previous], message: "No llegó un resultado final. Se comprobará el dispositivo al abrir la app.")
                    summary.pendingCount += 1
                    attempted = []
                    continue
                }
                switch outcome {
                case .failure(let error):
                    try recordFailure(previous, message: Self.safeFailureMessage(error))
                    summary.failedCount += 1
                case .success(let installed):
                    let updated = await Self.readSnapshot(installed)
                    let candidate = Self.rebasedSnapshot(previous: previous, updated: updated)
                    // If verification is interrupted, retain the actual post-sign identity
                    // while still comparing against the old expiration, not an optimistic DB date.
                    try store.update { state in
                        state.pending[previous.bundleIdentifier] = XCrossPendingRefresh(
                            attemptID: attemptID, startedAt: Date(), app: candidate)
                    }
                    attempted = [candidate]
                    statusMessage = "Verificando el perfil instalado de \(previous.name)…"
                    do {
                        let evidence = try await XCrossProfileVerifier.installedProfiles()
                        try Task.checkCancellation()
                        if let expiration = XCrossProfileVerifier.verifiedExpiration(for: candidate, profiles: evidence) {
                            try recordVerified(candidate, expiration: expiration)
                            summary.verifiedCount += 1
                        } else {
                            try recordFailure(candidate,
                                message: "No se verificó una fecha de vencimiento posterior para todos los perfiles. La renovación no se considera completada.")
                            summary.failedCount += 1
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try markPending([candidate], message: "El motor terminó, pero no se pudo leer el perfil instalado. Verificación pendiente.")
                        summary.pendingCount += 1
                    }
                }
                attempted = []
                // Give the upstream cleanup task its main-actor turn before the next pipeline.
                await Task.yield()
            }
            finish(summary)
            return summary
        } catch is CancellationError {
            // The durable records written before the engine started survive cancellation.
            // Also restore optimistic dates if cancellation interrupted profile verification.
            do {
                if !attempted.isEmpty {
                    try markPending(attempted, message: "La ejecución se canceló antes de verificar el perfil instalado.")
                }
            } catch {
                statusMessage = "La ejecución se interrumpió y no se pudo actualizar el historial."
            }
            summary.pendingCount += attempted.count
            summary.skippedCount += attempted.isEmpty ? 1 : 0
            finish(summary)
            return summary
        } catch {
            statusMessage = "La operación no se pudo completar ni registrar con seguridad. Revisa Actividad y vuelve a intentarlo."
            summary.failedCount += max(attempted.count, 1)
            lastSummary = summary
            return summary
        }
    }

    private func runEngine(_ apps: [InstalledApp], presentingViewController: UIViewController?) async -> XCrossEngineResults {
        let bridge = XCrossEngineContinuation()
        let group = RefreshGroup(dbContext: DatabaseManager.shared.persistentContainer.newBackgroundContext())
        activeGroup = group
        activeContinuation = bridge
        // Install the callback before starting the detached pipeline, eliminating a completion race.
        group.completionHandler = { results in
            bridge.finish(XCrossEngineResults(results: results, interrupted: false))
        }
        let deadline = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 180_000_000_000) }
            catch { return }
            group.cancel()
            bridge.finish(XCrossEngineResults(results: [:], interrupted: true))
        }
        defer { deadline.cancel() }
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                bridge.install(continuation)
                guard !Task.isCancelled else {
                    bridge.finish(XCrossEngineResults(results: [:], interrupted: true))
                    return
                }
                AppManager.shared.refresh(apps, presentingViewController: presentingViewController, group: group)
            }
        }, onCancel: {
            bridge.finish(XCrossEngineResults(results: [:], interrupted: true))
            Task { @MainActor in group.cancel() }
        })
    }

    private func cancelActiveAttempt() {
        activeGroup?.cancel()
        activeContinuation?.finish(XCrossEngineResults(results: [:], interrupted: true))
    }

    private func recordVerified(_ app: XCrossRefreshAppSnapshot, expiration: Date) throws {
        // Repair dates after an interrupted callback or a failed upstream database save.
        // The minimum verified expiration is conservative for the whole app + extensions.
        let context = DatabaseManager.shared.viewContext
        let request = InstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "bundleIdentifier == %@", app.bundleIdentifier)
        request.fetchLimit = 1
        if let installed = try context.fetch(request).first {
            installed.expirationDate = expiration
            installed.refreshedDate = Date()
            for appExtension in installed.appExtensions {
                appExtension.expirationDate = expiration
                appExtension.refreshedDate = Date()
            }
            try context.save()
        }
        try journalStore?.update { state in
            state.pending.removeValue(forKey: app.bundleIdentifier)
            state.retries.removeValue(forKey: app.bundleIdentifier)
            state.events.append(Self.event(app, state: .verified,
                message: "Perfil instalado verificado con una fecha de vencimiento posterior.", expiration: expiration))
        }
        publishJournal()
    }

    private func recordFailure(_ app: XCrossRefreshAppSnapshot, state eventState: XCrossRefreshEventState = .failed,
                               message: String) throws {
        try restoreUnverifiedDates(app)
        try journalStore?.update { state in
            let failures = (state.retries[app.bundleIdentifier]?.failureCount ?? 0) + 1
            state.retries[app.bundleIdentifier] = XCrossRetryState(failureCount: failures,
                nextRetryDate: policy.retryDate(failureCount: failures, expirationDate: app.expirationDate))
            state.pending.removeValue(forKey: app.bundleIdentifier)
            state.events.append(Self.event(app, state: eventState, message: message))
        }
        publishJournal()
    }

    private func markPending(_ apps: [XCrossRefreshAppSnapshot], message: String) throws {
        for app in apps { try restoreUnverifiedDates(app) }
        try journalStore?.update { state in
            for app in apps {
                let failures = (state.retries[app.bundleIdentifier]?.failureCount ?? 0) + 1
                state.retries[app.bundleIdentifier] = XCrossRetryState(failureCount: failures,
                    nextRetryDate: policy.retryDate(failureCount: failures, expirationDate: app.expirationDate))
                state.events.append(Self.event(app, state: .pending, message: message))
            }
        }
        publishJournal()
    }

    private func restoreUnverifiedDates(_ app: XCrossRefreshAppSnapshot) throws {
        // The engine may update its metadata before installd/verification completes.
        // Keep the last known expiry visible until device evidence confirms a later one.
        let context = DatabaseManager.shared.viewContext
        let request = InstalledApp.fetchRequest()
        request.predicate = NSPredicate(format: "bundleIdentifier == %@", app.bundleIdentifier)
        request.fetchLimit = 1
        guard let installed = try context.fetch(request).first else { return }
        installed.expirationDate = min(installed.expirationDate, app.expirationDate)
        installed.refreshedDate = min(installed.refreshedDate, app.refreshedDate)
        for appExtension in installed.appExtensions {
            let old = app.profiles.first { $0.originalBundleIdentifier == appExtension.bundleIdentifier }
            appExtension.expirationDate = min(appExtension.expirationDate, old?.expirationDate ?? app.expirationDate)
            appExtension.refreshedDate = min(appExtension.refreshedDate, app.refreshedDate)
        }
        if context.hasChanges { try context.save() }
    }

    private func publishJournal() {
        journal = Array((journalStore?.state.events ?? []).reversed())
    }

    private func finish(_ summary: XCrossRefreshSummary) {
        XCrossExpiryNotifications.shared.refreshFromDatabase()
        lastSummary = summary
        if summary.pendingCount > 0 {
            statusMessage = "\(summary.verifiedCount) verificadas · \(summary.pendingCount) pendientes de comprobar · \(summary.failedCount) con errores."
        } else if summary.failedCount > 0 {
            statusMessage = "\(summary.verifiedCount) verificadas · \(summary.failedCount) con errores. Se reintentará con margen."
        } else if summary.verifiedCount > 0 {
            statusMessage = "\(summary.verifiedCount) aplicación(es) renovadas y verificadas."
        } else {
            statusMessage = "No había renovaciones por completar."
        }
    }

    private nonisolated static func event(_ app: XCrossRefreshAppSnapshot, state: XCrossRefreshEventState,
                                         message: String, expiration: Date? = nil) -> XCrossRefreshEvent {
        XCrossRefreshEvent(id: UUID(), date: Date(), appName: app.name, bundleIdentifier: app.bundleIdentifier,
                          state: state, message: message, previousExpiration: app.expirationDate, newExpiration: expiration)
    }

    private nonisolated static func snapshot(_ app: InstalledApp) -> XCrossRefreshAppSnapshot {
        let main = XCrossRefreshProfileSnapshot(originalBundleIdentifier: app.bundleIdentifier,
            bundleIdentifier: app.resignedBundleIdentifier, expirationDate: app.expirationDate)
        let extensions = app.appExtensions.sorted { $0.bundleIdentifier < $1.bundleIdentifier }.map {
            XCrossRefreshProfileSnapshot(originalBundleIdentifier: $0.bundleIdentifier,
                bundleIdentifier: $0.resignedBundleIdentifier, expirationDate: $0.expirationDate)
        }
        return XCrossRefreshAppSnapshot(bundleIdentifier: app.bundleIdentifier, installedBundleIdentifier: app.resignedBundleIdentifier,
            name: app.name, expirationDate: min(app.expirationDate, extensions.map(\.expirationDate).min() ?? app.expirationDate),
            refreshedDate: app.refreshedDate, isHost: app.bundleIdentifier == StoreApp.altstoreAppID,
            signingCertificateSerial: app.certificateSerialNumber, profiles: [main] + extensions)
    }

    private nonisolated static func rebasedSnapshot(previous: XCrossRefreshAppSnapshot,
                                                   updated: XCrossRefreshAppSnapshot) -> XCrossRefreshAppSnapshot {
        let previousByOriginalID = Dictionary(uniqueKeysWithValues: previous.profiles.map {
            ($0.originalBundleIdentifier, $0.expirationDate)
        })
        let profiles = updated.profiles.map { profile in
            XCrossRefreshProfileSnapshot(originalBundleIdentifier: profile.originalBundleIdentifier,
                bundleIdentifier: profile.bundleIdentifier,
                expirationDate: previousByOriginalID[profile.originalBundleIdentifier] ?? previous.expirationDate)
        }
        return XCrossRefreshAppSnapshot(bundleIdentifier: previous.bundleIdentifier,
            installedBundleIdentifier: updated.installedBundleIdentifier,
            name: previous.name, expirationDate: previous.expirationDate,
            refreshedDate: previous.refreshedDate, isHost: previous.isHost,
            signingCertificateSerial: updated.signingCertificateSerial, profiles: profiles)
    }

    private nonisolated static func readSnapshot(_ app: InstalledApp) async -> XCrossRefreshAppSnapshot {
        guard let context = app.managedObjectContext else { return snapshot(app) }
        return await context.perform { snapshot(app) }
    }

    private nonisolated static func safeFailureMessage(_ error: Error) -> String {
        if error is CancellationError {
            return "La operación fue cancelada. No se confirmó una renovación."
        }
        if let operation = error as? OperationError {
            switch operation {
            case .noVPN: return "No se detectó la VPN local. Actívala y vuelve a intentar."
            case .noConnection: return "No se pudo conectar al iPhone. Revisa la conexión y el emparejamiento."
            default: break
            }
        }
        // Raw engine descriptions may contain account details, host paths or identifiers.
        return "El motor devolvió un error (código \((error as NSError).code)). Revisa la cuenta, la VPN y el emparejamiento en Ajustes."
    }
}

@MainActor
private final class XCrossBackgroundFetchCompletion {
    private let handler: (UIBackgroundFetchResult) -> Void
    private(set) var finished = false

    init(handler: @escaping (UIBackgroundFetchResult) -> Void) { self.handler = handler }

    func finish(_ result: UIBackgroundFetchResult) {
        guard !finished else { return }
        finished = true
        handler(result)
    }
}
