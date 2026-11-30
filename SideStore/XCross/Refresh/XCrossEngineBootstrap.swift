// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CryptoKit
import Minimuxer

enum XCrossEngineBootstrapError: LocalizedError {
    case pairingRequired
    case operationInProgress
    case pairingNotLoaded

    var errorDescription: String? {
        switch self {
        case .pairingRequired: return "Importa primero el archivo de emparejamiento del iPhone."
        case .operationInProgress: return "Hay una instalación en curso. La conexión se actualizará cuando termine."
        case .pairingNotLoaded: return "El motor no pudo cargar el emparejamiento. Revisa el archivo y la VPN local."
        }
    }
}

/// Minimuxer.start tears down its old gateway. All XCross launch/intent entrypoints
/// share this gate to avoid reconnecting while another operation uses that gateway.
@MainActor
enum XCrossEngineBootstrap {
    private struct Boot {
        let id: UUID
        let fingerprint: String
        let task: Task<Void, Error>
    }
    private static var boot: Boot?
    private static var loadedFingerprint: String?

    static func ensureStarted(forRefresh: Bool = false) async throws {
        while true {
            try Task.checkCancellation()
            guard let pairing = PairingFileManager.shared.fetchPairingFile(), !pairing.isEmpty else {
                AppBootManager.shared.needsPairingPrompt = true
                throw XCrossEngineBootstrapError.pairingRequired
            }
            let preferred = PairingFileManager.shared.preferredProtocol?.rawValue ?? "automatic"
            // A digest is used only in memory for change detection, never in UI or logs.
            let fingerprint = SHA256.hash(data: Data((preferred + "\n" + pairing).utf8))
                .map { String(format: "%02x", $0) }.joined()

            if let current = boot {
                do {
                    try await current.task.value
                    if boot?.id == current.id {
                        loadedFingerprint = current.fingerprint
                        boot = nil
                    }
                } catch {
                    if boot?.id == current.id { boot = nil }
                    // A new pairing import must not be lost behind a failing earlier boot.
                    if current.fingerprint != fingerprint { continue }
                    throw error
                }
                // Re-read the pairing after suspension: import/repair may have changed it.
                continue
            }
            if loadedFingerprint == fingerprint && minimuxer.core.isPairingFileLoaded { return }
            guard !AppManager.shared.isActivelyManagingAnyApp,
                  forRefresh || !XCrossRefreshCoordinator.shared.isRefreshing else {
                // Do not consume the new fingerprint. A later inactive call will retry it.
                throw XCrossEngineBootstrapError.operationInProgress
            }
            let id = UUID()
            let task = Task { @MainActor in
                try await AppBootManager.shared.startMinimuxer(pairingFile: pairing)
                guard minimuxer.core.isPairingFileLoaded else {
                    throw XCrossEngineBootstrapError.pairingNotLoaded
                }
            }
            boot = Boot(id: id, fingerprint: fingerprint, task: task)
            // The next iteration joins this task through the same coalescing path.
        }
    }
}
