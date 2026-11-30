// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import Foundation

/// The desktop installer transfers only a pairing record to Documents. Apple
/// credentials never travel in this bootstrap file. Import before starting
/// minimuxer so the selected pairing protocol is persisted by the real parser.
@MainActor
enum XCrossBootstrap {
    static let fileName = "XCrossBootstrap-pairing.plist"
    static let errorKey = "xcross.bootstrapError"

    @discardableResult
    static func importPendingPairing() -> Bool {
        let fileManager = FileManager.default
        let source = fileManager.documentsDirectory.appendingPathComponent(fileName)
        guard fileManager.fileExists(atPath: source.path) else { return false }
        // Repair may arrive while an operation still uses the current pairing.
        // Leave the transfer pending until the engine is idle.
        guard !AppManager.shared.isActivelyManagingAnyApp,
              !XCrossRefreshCoordinator.shared.isRefreshing else { return false }

        do {
            let attributes = try fileManager.attributesOfItem(atPath: source.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= 2 * 1024 * 1024,
                  attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                          ofItemAtPath: source.path)
            try PairingFileManager.shared.importPairingFile(from: source)
            if let mode = PairingFileManager.shared.persistedActiveProtocol {
                PairingFileManager.shared.preferredProtocol = mode
                var destination = PairingFileManager.shared.pairingFileURL(for: mode)
                try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: destination.path)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try destination.setResourceValues(values)
            }
            // Delete only after validation and protected persistence succeed.
            try fileManager.removeItem(at: source)
            UserDefaults.standard.removeObject(forKey: errorKey)
            return true
        } catch {
            // Do not persist the error's description: parsers can include data
            // from the pairing record. The user can re-import it in Settings.
            UserDefaults.standard.set(
                XCrossText.text("No se pudo importar el emparejamiento. Vuelve a ejecutar repair o impórtalo en Ajustes.",
                                "Pairing could not be imported. Run repair again or import it in Settings."),
                forKey: errorKey)
            return false
        }
    }
}
