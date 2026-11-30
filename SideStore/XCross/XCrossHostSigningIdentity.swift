// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import Foundation
import SideSign

enum XCrossHostSigningIdentity {
    static func current(authenticatedTeamIdentifier: String) throws -> XCrossPreservedHostIdentity {
        let running = Bundle.Info.activeBundle
        guard let signedTeam = running.xcrossSigningTeamIdentifier,
              let embedded = try? ALTProvisioningProfile(url: running.provisioningProfileURL) else {
            throw OperationError.invalidParameters("The running XCross signature could not be verified. Repair the installation from Windows with the same Apple account.")
        }
        do {
            return try XCrossSigningIdentity.preserveHost(
                bundleIdentifier: Bundle.Info.activeBundleIdentifier,
                signedTeamIdentifier: signedTeam,
                profileBundleIdentifier: embedded.bundleIdentifier,
                profileTeamIdentifier: embedded.teamIdentifier,
                authenticatedTeamIdentifier: authenticatedTeamIdentifier,
                entitledGroups: running.appGroups,
                profileGroups: embedded.entitlements[ALTEntitlement.appGroups.rawValue] as? [String] ?? [])
        } catch {
            throw OperationError.invalidParameters("XCross requires the same Apple team and exact shared App Group as the installed app. No replacement identity was registered. Sign in with the account used for the Windows installation.")
        }
    }
}

/// Created only after unpacking our own bundled SideBackup helper. Its scope ends
/// when StageAppOperation returns to the user's original app, so no arbitrary IPA
/// can request access to the host container by putting a marker in Info.plist.
struct XCrossBackupSigningState {
    let host: XCrossPreservedHostIdentity
    let targetBundleIdentifier: String
    let appGroups: [String]
    let stagedBundleURL: URL
    let previousAdditionalAppGroups: [String]?
}
