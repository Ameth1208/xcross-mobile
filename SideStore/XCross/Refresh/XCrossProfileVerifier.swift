// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import SideSign

struct XCrossInstalledProfileEvidence: Sendable {
    let bundleIdentifier: String
    let expirationDate: Date
    let certificateSerials: Set<String>
}

enum XCrossProfileVerificationError: Error {
    case simulatorUnsupported
    case noReadableProfiles
}

/// Reads profiles back from misagent on the device. A freshly downloaded profile or
/// an optimistic Core Data date alone is deliberately not considered proof of renewal.
@MainActor
enum XCrossProfileVerifier {
    static func installedProfiles() async throws -> [XCrossInstalledProfileEvidence] {
        #if targetEnvironment(simulator)
        throw XCrossProfileVerificationError.simulatorUnsupported
        #else
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("XCrossProfileVerification-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        defer { try? FileManager.default.removeItem(at: root) }
        let output = try await safeDumpProfiles(root.path, mode: .raw)
        try Task.checkCancellation()
        let blobs = try XCrossProfileDumpReader.read(output, allowedDirectory: root)
        let evidence = blobs.compactMap { data -> XCrossInstalledProfileEvidence? in
            // An unrelated malformed profile must not prevent checking the requested apps.
            guard let profile = try? ALTProvisioningProfile(data: data) else { return nil }
            return XCrossInstalledProfileEvidence(
                bundleIdentifier: profile.bundleIdentifier,
                expirationDate: profile.expirationDate,
                certificateSerials: Set(profile.certificates.map { normalizedSerial($0.serialNumber) })
            )
        }
        guard !evidence.isEmpty else { throw XCrossProfileVerificationError.noReadableProfiles }
        return evidence
        #endif
    }

    static func verifiedExpiration(for app: XCrossRefreshAppSnapshot,
                                   profiles: [XCrossInstalledProfileEvidence],
                                   now: Date = Date()) -> Date? {
        let expectedSerials: Set<String>
        let targets: [XCrossRefreshProfileSnapshot]
        if app.isHost {
            // The live application's embedded certificate proves which identity is executing.
            // This works for profile-only renewal too: its embedded expiry may remain old.
            guard let embedded = try? ALTProvisioningProfile(url: Bundle.Info.activeBundle.provisioningProfileURL) else { return nil }
            expectedSerials = Set(embedded.certificates.map { normalizedSerial($0.serialNumber) })
            // A first host-to-mobile resign can change the team suffix before this
            // process relaunches. Read exact identities from the executing signed bundle.
            guard let liveTargets = currentHostTargets(previous: app, teamIdentifier: embedded.teamIdentifier) else { return nil }
            targets = liveTargets
        } else if let serial = app.signingCertificateSerial {
            expectedSerials = [normalizedSerial(serial)]
            targets = app.profiles
        } else {
            // Missing signing identity must remain visibly unverified.
            return nil
        }
        guard !expectedSerials.isEmpty else { return nil }
        var verifiedDates: [Date] = []
        for target in targets {
            let matching = profiles.filter {
                $0.bundleIdentifier == target.bundleIdentifier &&
                !$0.certificateSerials.isDisjoint(with: expectedSerials) &&
                XCrossRefreshPolicy.standard.verifiesRenewal(previousExpiration: target.expirationDate,
                                                            installedExpiration: $0.expirationDate,
                                                            now: now)
            }
            guard let newest = matching.map(\.expirationDate).max() else { return nil }
            verifiedDates.append(newest)
        }
        return verifiedDates.min()
    }

    private static func currentHostTargets(previous: XCrossRefreshAppSnapshot,
                                           teamIdentifier: String) -> [XCrossRefreshProfileSnapshot]? {
        let actualRootID = Bundle.Info.activeBundleIdentifier
        guard !actualRootID.isEmpty else { return nil }
        let oldMain = previous.profiles.first { $0.originalBundleIdentifier == previous.bundleIdentifier }
        var targets = [XCrossRefreshProfileSnapshot(originalBundleIdentifier: previous.bundleIdentifier,
            bundleIdentifier: actualRootID, expirationDate: oldMain?.expirationDate ?? previous.expirationDate)]
        let pluginsURL = Bundle.Info.activeBundleURL.appendingPathComponent("PlugIns", isDirectory: true)
        guard FileManager.default.fileExists(atPath: pluginsURL.path) else { return targets }
        guard let plugins = try? FileManager.default.contentsOfDirectory(at: pluginsURL, includingPropertiesForKeys: nil) else { return nil }
        for plugin in plugins where plugin.pathExtension == "appex" {
            guard let actualID = Bundle(url: plugin)?.bundleIdentifier, !actualID.isEmpty else { return nil }
            let old = previous.profiles.first { candidate in
                guard candidate.originalBundleIdentifier != previous.bundleIdentifier else { return false }
                if candidate.bundleIdentifier == actualID || candidate.originalBundleIdentifier == actualID ||
                    candidate.originalBundleIdentifier + "." + teamIdentifier == actualID { return true }
                if candidate.bundleIdentifier.hasPrefix(previous.installedBundleIdentifier + ".") {
                    let suffix = candidate.bundleIdentifier.dropFirst(previous.installedBundleIdentifier.count)
                    if actualRootID + String(suffix) == actualID { return true }
                }
                if candidate.originalBundleIdentifier.hasPrefix(previous.bundleIdentifier + ".") {
                    let suffix = candidate.originalBundleIdentifier.dropFirst(previous.bundleIdentifier.count)
                    if actualRootID + String(suffix) == actualID { return true }
                }
                return false
            }
            // A newly included extension still needs a newer, installed profile for its
            // exact signed identifier and the live host's certificate. Missing old metadata
            // is compared conservatively with the pre-renewal whole-app expiration.
            targets.append(XCrossRefreshProfileSnapshot(originalBundleIdentifier: old?.originalBundleIdentifier ?? actualID,
                bundleIdentifier: actualID, expirationDate: old?.expirationDate ?? previous.expirationDate))
        }
        return targets
    }

    static func normalizedSerial(_ serial: String) -> String {
        let normalized = serial.uppercased().filter { $0.isHexDigit }
        let trimmed = normalized.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
}
