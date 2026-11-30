// XCross Mobile additions. Distributed under the repository's AGPL-3.0 license.
import Foundation

enum XCrossSigningIdentityError: Error, Equatable {
    case unrecognizedIdentity
    case differentTeam
    case profileMismatch
    case missingSharedGroup
}

struct XCrossPreservedHostIdentity: Equatable, Sendable {
    let bundleIdentifier: String
    let teamIdentifier: String
    let sharedGroup: String
    let appGroups: [String]
}

/// The desktop tools qualify App IDs differently from SideStore. These are exact
/// identities bound to the team in the running signature, never substring matches.
/// This file depends only on Foundation so the first-install boundary is testable.
enum XCrossSigningIdentity {
    static let canonicalBundleIdentifier = "com.xcross.mobile"

    static func isValidTeamIdentifier(_ team: String) -> Bool {
        team.utf8.count == 10 && team.utf8.allSatisfy {
            (65...90).contains($0) || (48...57).contains($0)
        }
    }

    static func hostBundleIdentifiers(teamIdentifier: String) -> Set<String> {
        guard isValidTeamIdentifier(teamIdentifier) else { return [] }
        return [canonicalBundleIdentifier,
                canonicalBundleIdentifier + "." + teamIdentifier,
                "XCR-" + teamIdentifier + "." + canonicalBundleIdentifier,
                "XTL-" + teamIdentifier + "." + canonicalBundleIdentifier]
    }

    static func sharedGroup(in entitledGroups: [String], teamIdentifier: String) -> String? {
        let permitted = Set(hostBundleIdentifiers(teamIdentifier: teamIdentifier).map { "group." + $0 })
        let matches = Set(entitledGroups).intersection(permitted)
        // Choosing arbitrarily between two containers can silently lose the database.
        guard matches.count == 1 else { return nil }
        return matches.first
    }

    static func preserveHost(bundleIdentifier: String,
                             signedTeamIdentifier: String,
                             profileBundleIdentifier: String,
                             profileTeamIdentifier: String,
                             authenticatedTeamIdentifier: String,
                             entitledGroups: [String],
                             profileGroups: [String]) throws -> XCrossPreservedHostIdentity {
        guard isValidTeamIdentifier(signedTeamIdentifier),
              signedTeamIdentifier == profileTeamIdentifier,
              signedTeamIdentifier == authenticatedTeamIdentifier else {
            throw XCrossSigningIdentityError.differentTeam
        }
        guard hostBundleIdentifiers(teamIdentifier: signedTeamIdentifier).contains(bundleIdentifier) else {
            throw XCrossSigningIdentityError.unrecognizedIdentity
        }
        guard profileBundleIdentifier == bundleIdentifier else {
            throw XCrossSigningIdentityError.profileMismatch
        }
        guard let sharedGroup = sharedGroup(in: entitledGroups, teamIdentifier: signedTeamIdentifier),
              Set(entitledGroups).isSubset(of: Set(profileGroups)) else {
            throw XCrossSigningIdentityError.missingSharedGroup
        }
        return XCrossPreservedHostIdentity(bundleIdentifier: bundleIdentifier,
            teamIdentifier: signedTeamIdentifier, sharedGroup: sharedGroup,
            appGroups: Array(Set(entitledGroups)).sorted())
    }

    static func backupGroups(targetGroups: [String], host: XCrossPreservedHostIdentity) throws -> [String] {
        let combined = Array(Set(targetGroups + [host.sharedGroup])).sorted()
        guard sharedGroup(in: combined, teamIdentifier: host.teamIdentifier) == host.sharedGroup else {
            throw XCrossSigningIdentityError.missingSharedGroup
        }
        return combined
    }
}
