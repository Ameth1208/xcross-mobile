// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum XCrossProfileDumpReadError: Error {
    case unexpectedOutputDirectory
    case noProfiles
}

/// Minimuxer's gateways expose two real raw formats: a directory (idevice/RSD)
/// or an XML plist containing CMS data blobs (classic libimobiledevice lockdown).
/// Keep this adapter independent of UIKit and signing libraries for regression tests.
struct XCrossProfileDumpReader {
    static func read(_ output: String, allowedDirectory: URL) throws -> [Data] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let blobs: [Data]
        if trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<plist") {
            let decoded = try PropertyListSerialization.propertyList(from: Data(trimmed.utf8), options: [], format: nil)
            blobs = profileBlobs(decoded)
        } else {
            let root = allowedDirectory.standardizedFileURL.resolvingSymlinksInPath()
            let directory = URL(fileURLWithPath: output).standardizedFileURL.resolvingSymlinksInPath()
            guard directory.path.hasPrefix(root.path + "/") else {
                throw XCrossProfileDumpReadError.unexpectedOutputDirectory
            }
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            blobs = try files.filter { $0.pathExtension == "mobileprovision" }.map { file in
                let resolved = file.resolvingSymlinksInPath()
                guard resolved.path.hasPrefix(root.path + "/") else {
                    throw XCrossProfileDumpReadError.unexpectedOutputDirectory
                }
                return try Data(contentsOf: resolved)
            }
        }
        guard !blobs.isEmpty else { throw XCrossProfileDumpReadError.noProfiles }
        return blobs
    }

    private static func profileBlobs(_ value: Any) -> [Data] {
        if let data = value as? Data { return [data] }
        if let items = value as? [Any] { return items.flatMap(profileBlobs) }
        if let dictionary = value as? [String: Any] {
            // Only protocol container keys, never unrelated arbitrary plist data.
            return ["ProfileArray", "Payload", "Profiles"].flatMap { key in
                dictionary[key].map(profileBlobs) ?? []
            }
        }
        return []
    }
}
