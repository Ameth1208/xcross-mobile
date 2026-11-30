import Foundation

let team = "AB12CD34EF"
let otherTeam = "ZY98XW76VU"
let canonical = XCrossSigningIdentity.canonicalBundleIdentifier
let nativeID = "XCR-" + team + "." + canonical
let xtoolID = "XTL-" + team + "." + canonical
let nativeGroup = "group." + nativeID
var checks = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else { fatalError("FAILED: \(message)") }
}

func expectError(_ expected: XCrossSigningIdentityError, _ message: String,
                 _ operation: () throws -> Void) {
    do {
        try operation()
        fatalError("FAILED: \(message)")
    } catch let actual as XCrossSigningIdentityError {
        expect(actual == expected, message)
    } catch {
        fatalError("FAILED: unexpected error for \(message)")
    }
}

func preserve(_ bundleID: String = nativeID, signedTeam: String = team,
              profileID: String? = nil, profileTeam: String = team,
              selectedTeam: String = team, groups: [String]? = nil,
              grants: [String]? = nil) throws -> XCrossPreservedHostIdentity {
    let groups = groups ?? ["group." + bundleID]
    return try XCrossSigningIdentity.preserveHost(bundleIdentifier: bundleID,
        signedTeamIdentifier: signedTeam,
        profileBundleIdentifier: profileID ?? bundleID,
        profileTeamIdentifier: profileTeam,
        authenticatedTeamIdentifier: selectedTeam,
        entitledGroups: groups, profileGroups: grants ?? groups)
}

for identifier in [canonical, canonical + "." + team, nativeID, xtoolID] {
    let group = "group." + identifier
    expect(XCrossSigningIdentity.sharedGroup(in: [group], teamIdentifier: team) == group,
           "Recognize the exact signed desktop/mobile group before database startup")
    let kept = try preserve(identifier)
    expect(kept.bundleIdentifier == identifier && kept.sharedGroup == group && kept.appGroups == [group],
           "Self-refresh preserves the actual installed bundle and container")
}

expect(XCrossSigningIdentity.sharedGroup(in: [nativeGroup, "group.unrelated"], teamIdentifier: team) == nativeGroup,
       "Unrelated entitled groups are not confused with the database group")
expect(XCrossSigningIdentity.sharedGroup(in: [nativeGroup, nativeGroup], teamIdentifier: team) == nativeGroup,
       "Duplicate copies of one entitlement do not invent a second container")
expect(XCrossSigningIdentity.sharedGroup(in: [nativeGroup, "group." + canonical], teamIdentifier: team) == nil,
       "Two candidate containers require repair instead of guessing")
for invalid in [nativeGroup + ".other", "evil." + nativeGroup,
                "group.XCR-" + otherTeam + "." + canonical,
                "group.XTL-" + otherTeam + "." + canonical,
                "group." + canonical + "." + otherTeam] {
    expect(XCrossSigningIdentity.sharedGroup(in: [invalid], teamIdentifier: team) == nil,
           "Reject a substring or a different team's group")
}
expect(XCrossSigningIdentity.sharedGroup(in: ["group." + canonical], teamIdentifier: "") == nil,
       "Missing signed team cannot select a database")
expect(XCrossSigningIdentity.sharedGroup(in: [nativeGroup], teamIdentifier: team.lowercased()) == nil,
       "A malformed signing team does not broaden matching")
expectError(.differentTeam, "Another signed-in team must not create a replacement app") {
    _ = try preserve(selectedTeam: otherTeam)
}
expectError(.differentTeam, "Embedded profile and executing signature must have the same team") {
    _ = try preserve(profileTeam: otherTeam)
}
expectError(.profileMismatch, "Embedded profile must authorize this exact executing bundle") {
    _ = try preserve(profileID: canonical + "." + team)
}
expectError(.unrecognizedIdentity, "An arbitrary prefix is not an XCross host") {
    _ = try preserve("FAKE-" + team + "." + canonical)
}
expectError(.missingSharedGroup, "Missing provisioning grant cannot be silently replaced by a new group") {
    _ = try preserve(grants: [])
}
expectError(.missingSharedGroup, "Every preserved entitled group must be granted by the profile") {
    _ = try preserve(groups: [nativeGroup, "group.extra"], grants: [nativeGroup])
}
let withExtra = try preserve(groups: [nativeGroup, "group.extra"], grants: [nativeGroup, "group.extra"])
expect(Set(withExtra.appGroups) == [nativeGroup, "group.extra"], "Preserve all already authorized host groups verbatim")
let host = try preserve()
let backupGroups = try XCrossSigningIdentity.backupGroups(targetGroups: ["group.target." + team], host: host)
expect(Set(backupGroups) == ["group.target." + team, nativeGroup], "Backup retains the exact target and XCR storage groups without another suffix")
expect(XCrossSigningIdentity.sharedGroup(in: backupGroups, teamIdentifier: team) == nativeGroup,
       "SideBackup resolves the same database container as its host")
let noTargetGroups = try XCrossSigningIdentity.backupGroups(targetGroups: [], host: host)
expect(noTargetGroups == [nativeGroup], "Apps without shared storage still back up into the existing host group")
expectError(.missingSharedGroup, "A conflicting old host group cannot silently select another backup container") {
    _ = try XCrossSigningIdentity.backupGroups(targetGroups: ["group." + canonical + "." + team], host: host)
}
print("PASS: \(checks) signing identity and shared-container checks")
