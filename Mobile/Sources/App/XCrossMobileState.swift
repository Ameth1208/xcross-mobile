// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct XCrossManagedApplication: Codable, Identifiable, Sendable {
    var id: UUID = UUID()
    var descriptor: XCrossAppDescriptor
    var sourceArchive: String?
    var iconFileName: String?
    var isSelf: Bool
    var refreshedAt: Date
    var failureCount: Int = 0
    var nextRetryAt: Date?

    var name: String { descriptor.name }
    var expirationDate: Date { descriptor.expirationDate }
}

enum XCrossPendingAction: String, Codable, Sendable {
    case profiles, install
}

struct XCrossPendingOperation: Codable, Sendable {
    let id: UUID
    let applicationID: UUID
    let startedAt: Date
    let action: XCrossPendingAction
    let expected: XCrossAppDescriptor
    let previousExpiration: Date?
    var installationConfirmed: Bool
}

struct XCrossActivity: Codable, Identifiable, Sendable {
    enum Result: String, Codable, Sendable {
        case started, verified, pending, failed
    }
    var id = UUID()
    var date = Date()
    let applicationName: String
    let result: Result
    /// Fixed UI messages only: never raw Apple responses, tokens, or pairing data.
    let message: String
}

struct XCrossMobileSettings: Codable, Sendable {
    var automaticRefresh = true
    var wireGuardProxy = false
    /// Zero means discover the local Remote Pairing service before using its default.
    var remotePairingPort: UInt16 = 0
}

struct XCrossMobileState: Codable, Sendable {
    var schemaVersion = 1
    var applications: [XCrossManagedApplication] = []
    var pending: [String: XCrossPendingOperation] = [:]
    var activity: [XCrossActivity] = []
    var settings = XCrossMobileSettings()
}

enum XCrossMobileError: LocalizedError {
    case message(String)
    case storageVersion
    case pairingRequired
    case invalidPairing
    case deviceMismatch
    case profileUnverified
    case sourceMissing
    case operationInProgress
    case accountRequired
    case timedOut

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .storageVersion: return "El estado guardado pertenece a otra versión. Conserva los datos y actualiza la app."
        case .pairingRequired: return "Este iPhone aún no está enlazado. Usa “Conectar este iPhone” en Inicio y autorízalo una vez en Ajustes."
        case .invalidPairing: return "No se pudo leer la autorización de este iPhone. Vuelve a enlazarlo desde Inicio → Conectar este iPhone."
        case .deviceMismatch: return "El emparejamiento corresponde a otro dispositivo. Vuelve a prepararlo para este iPhone."
        case .profileUnverified: return "La operación sigue pendiente: no se pudo confirmar el perfil nuevo en el iPhone."
        case .sourceMissing: return "Falta la IPA original. Impórtala otra vez para poder firmarla."
        case .operationInProgress: return "Espera a que termine la operación en curso."
        case .accountRequired: return "Inicia sesión con Apple y selecciona un equipo antes de firmar."
        case .timedOut: return "Se agotó el tiempo disponible. La operación queda pendiente de comprobar."
        }
    }
}

/// A single atomic document replaces the Xcode/Core Data model for this target.
/// Session tokens and private keys belong to the engine's Keychain, never this file.
@MainActor
final class XCrossMobileStore {
    let root: URL
    let originals: URL
    private let icons: URL
    let pairingURL: URL
    private let stateURL: URL
    private(set) var state: XCrossMobileState

    init(directory: URL? = nil) throws {
        root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("XCrossMobile", isDirectory: true)
        originals = root.appendingPathComponent("Originals", isDirectory: true)
        icons = root.appendingPathComponent("AppIcons", isDirectory: true)
        pairingURL = root.appendingPathComponent("pairing.plist")
        stateURL = root.appendingPathComponent("state.json")
        try Self.prepareDirectory(root)
        try Self.prepareDirectory(originals)
        try Self.prepareDirectory(icons)
        if FileManager.default.fileExists(atPath: stateURL.path) {
            state = try JSONDecoder().decode(XCrossMobileState.self, from: Data(contentsOf: stateURL))
            guard state.schemaVersion == 1 else { throw XCrossMobileError.storageVersion }
            guard Set(state.applications.map(\.id)).count == state.applications.count else {
                throw XCrossMobileError.message("El estado guardado contiene aplicaciones duplicadas y no se modificará.")
            }
        } else {
            state = XCrossMobileState()
        }
    }

    func update(_ mutation: (inout XCrossMobileState) throws -> Void) throws {
        var next = state
        try mutation(&next)
        next.activity = Array(next.activity.suffix(100))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try Self.writePrivate(encoder.encode(next), to: stateURL)
        state = next
    }

    func copyOriginal(from source: URL) throws -> String {
        let name = UUID().uuidString + ".ipa"
        let target = originals.appendingPathComponent(name)
        #if os(iOS)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        #endif
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              source.pathExtension.lowercased() == "ipa" else {
            throw XCrossMobileError.message("Selecciona un archivo IPA válido.")
        }
        do {
            try FileManager.default.copyItem(at: source, to: target)
            try Self.protect(target)
            return name
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    func originalURL(named name: String?) throws -> URL {
        guard let name, UUID(uuidString: String(name.dropLast(4))) != nil,
              name.hasSuffix(".ipa"), name == (name as NSString).lastPathComponent else {
            throw XCrossMobileError.sourceMissing
        }
        let url = originals.appendingPathComponent(name)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw XCrossMobileError.sourceMissing
        }
        return url
    }

    func removeOriginal(named name: String?) throws {
        guard name != nil else { return }
        try FileManager.default.removeItem(at: originalURL(named: name))
    }

    func removeIcon(named name: String?) throws {
        guard let url = iconURL(named: name) else { return }
        try FileManager.default.removeItem(at: url)
    }

    func saveAppIcon(_ data: Data, for applicationID: UUID) throws -> String {
        let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
        guard data.count <= 2 * 1024 * 1024, data.starts(with: signature) else {
            throw XCrossMobileError.message("El icono de la app no es un PNG válido.")
        }
        let name = applicationID.uuidString + ".png"
        try Self.writePrivate(data, to: icons.appendingPathComponent(name))
        return name
    }

    func iconURL(named name: String?) -> URL? {
        guard let name, let identifier = UUID(uuidString: String(name.dropLast(4))),
              name == identifier.uuidString + ".png" else { return nil }
        let url = icons.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func prepareDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try protect(url)
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        try protect(url)
    }

    static func protect(_ url: URL) throws {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try target.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                             ofItemAtPath: url.path)
        #endif
    }
}
