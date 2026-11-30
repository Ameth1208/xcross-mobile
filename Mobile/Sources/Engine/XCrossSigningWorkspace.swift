import Foundation
import SideSign

enum XCrossSigningWorkspace {
    static let originalIdentifierKey = "XCrossOriginalBundleIdentifier"
    static let originalGroupsKey = "XCrossOriginalAppGroups"

    static func prepare(sourceURL: URL) throws -> (directory: URL, appURL: URL) {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("XCrossSigning-" + UUID().uuidString,
                                                                     isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let accessed = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
            let appURL: URL
            if sourceURL.pathExtension.lowercased() == "app" {
                appURL = directory.appendingPathComponent(sourceURL.lastPathComponent, isDirectory: true)
                try fm.copyItem(at: sourceURL, to: appURL)
            } else if sourceURL.pathExtension.lowercased() == "ipa" {
                // SideSign's convenience extractor does not validate archive paths.
                // Validate the complete central directory before any file is written.
                try validateArchive(at: sourceURL)
                try fm.unzipArchive(at: sourceURL, to: directory)
                let payload = directory.appendingPathComponent("Payload", isDirectory: true)
                let apps = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])
                    .filter { $0.pathExtension.lowercased() == "app" }
                guard apps.count == 1 else {
                    throw XCrossSigningError.invalidIPA("Payload debe contener exactamente una app.")
                }
                appURL = apps[0]
            } else {
                throw XCrossSigningError.invalidIPA("El archivo debe ser una IPA o un paquete .app.")
            }
            try validateBundleTree(at: appURL)
            return (directory, appURL)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    static func remove(_ directory: URL) throws {
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let temp = fm.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard parent == temp, directory.lastPathComponent.hasPrefix("XCrossSigning-") else {
            throw XCrossSigningError.invalidIPA("La carpeta temporal no pertenece a esta operación.")
        }
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
    }

    private static func validateArchive(at url: URL) throws {
        let reader = try Archive.Reader.open(at: url)
        let entries = try reader.entries()
        guard !entries.isEmpty, entries.count <= 100_000 else {
            throw XCrossSigningError.invalidIPA("El catálogo del ZIP no es válido.")
        }
        var paths = Set<String>()
        var total: Int64 = 0
        for entry in entries {
            let name = entry.filename
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            let fileType = (entry.externalAttributes >> 16) & 0o170000
            guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"),
                  !name.contains("\0"), !parts.contains(".."), !parts.contains("."),
                  fileType != 0o120000, entry.uncompressedSize >= 0 else {
                throw XCrossSigningError.invalidIPA("El ZIP contiene una ruta o enlace no permitido.")
            }
            let canonical = name.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            guard paths.insert(canonical).inserted else {
                throw XCrossSigningError.invalidIPA("El ZIP contiene archivos duplicados.")
            }
            let (next, overflow) = total.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, next <= 16 * 1_024 * 1_024 * 1_024 else {
                throw XCrossSigningError.invalidIPA("La IPA excede el límite de descompresión de 16 GB.")
            }
            total = next
        }
    }

    private static func validateBundleTree(at appURL: URL) throws {
        let fm = FileManager.default
        guard let main = AppBundle(fileURL: appURL) else {
            throw XCrossSigningError.invalidIPA("No se puede leer Info.plist de la app.")
        }
        let permittedBundles = Set(([main] + main.appExtensions.sorted { $0.bundleIdentifier < $1.bundleIdentifier })
            .map { $0.fileURL.standardizedFileURL.path })
        let basePath = appURL.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard let iterator = fm.enumerator(at: appURL, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                          options: []) else {
            throw XCrossSigningError.invalidIPA("No se pueden leer los archivos de la app.")
        }
        for case let url as URL in iterator {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(basePath) else {
                throw XCrossSigningError.invalidIPA("Un enlace sale del paquete de la app.")
            }
            if ["app", "appex"].contains(url.pathExtension.lowercased()),
               !permittedBundles.contains(url.standardizedFileURL.path) {
                throw XCrossSigningError.unsupportedEmbeddedApp(url.lastPathComponent)
            }
        }
    }
}
