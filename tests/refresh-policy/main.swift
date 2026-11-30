import Foundation

let policy = XCrossRefreshPolicy.standard
let now = Date(timeIntervalSince1970: 1_800_000_000)
let hour: TimeInterval = 60 * 60
let day = 24 * hour
var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else { fatalError("FAILED: \(message)") }
}

expect(!policy.isDue(expirationDate: now.addingTimeInterval(49 * hour), refreshedDate: now.addingTimeInterval(-4 * day), now: now), "Healthy apps do not repeatedly refresh")
expect(policy.isDue(expirationDate: now.addingTimeInterval(48 * hour), refreshedDate: now.addingTimeInterval(-4 * day), now: now), "48-hour renewal boundary is inclusive")
expect(policy.isDue(expirationDate: now.addingTimeInterval(30 * day), refreshedDate: now.addingTimeInterval(-5 * day), now: now), "Five-day age independently triggers renewal")
expect(policy.isDue(expirationDate: now.addingTimeInterval(-1), refreshedDate: now, now: now), "Expired apps stay eligible")
expect(!policy.isDue(expirationDate: now.addingTimeInterval(7 * day), refreshedDate: now.addingTimeInterval(day), now: now), "Future timestamps do not cause a renewal loop")
expect(policy.canAttempt(nextRetryDate: nil, now: now), "New app is immediately eligible")
expect(!policy.canAttempt(nextRetryDate: now.addingTimeInterval(1), now: now), "Automatic attempts respect persisted backoff")
expect(policy.canAttempt(nextRetryDate: now, now: now), "Retry deadline is inclusive")
expect(policy.canAttempt(nextRetryDate: now.addingTimeInterval(day), now: now, manuallyRequested: true), "Explicit retry bypasses backoff")
expect(policy.retryDate(failureCount: 1, expirationDate: now.addingTimeInterval(7 * day), now: now) == now.addingTimeInterval(15 * 60), "First failure leaves a 15-minute delay")
expect(policy.retryDate(failureCount: 50, expirationDate: now.addingTimeInterval(7 * day), now: now) == now.addingTimeInterval(12 * hour), "Backoff is capped, even after repeated failures")
expect(policy.retryDate(failureCount: 50, expirationDate: now.addingTimeInterval(hour), now: now) == now.addingTimeInterval(15 * 60), "Near expiration retains multiple retry opportunities")
expect(policy.retryDate(failureCount: 50, expirationDate: now.addingTimeInterval(-day), now: now) == now.addingTimeInterval(15 * 60), "Expired app retries remain bounded")
expect(!policy.verifiesRenewal(previousExpiration: now.addingTimeInterval(day), installedExpiration: now.addingTimeInterval(day), now: now), "A copied or cached unchanged profile is not success")
expect(!policy.verifiesRenewal(previousExpiration: now.addingTimeInterval(-day), installedExpiration: now.addingTimeInterval(-hour), now: now), "A later but expired profile is not success")
expect(policy.verifiesRenewal(previousExpiration: now.addingTimeInterval(day), installedExpiration: now.addingTimeInterval(7 * day), now: now), "Only a newer unexpired installed profile confirms renewal")


// Regression: optimistic engine dates must not hide a failed or unverified attempt.
expect(policy.shouldAttempt(expirationDate: now.addingTimeInterval(7 * day), refreshedDate: now,
    hasUnresolvedAttempt: true, nextRetryDate: now, now: now), "Unverified attempts remain eligible despite optimistic future metadata")
expect(!policy.shouldAttempt(expirationDate: now.addingTimeInterval(7 * day), refreshedDate: now,
    hasUnresolvedAttempt: true, nextRetryDate: now.addingTimeInterval(hour), now: now), "Unverified attempts still respect retry delay")
expect(!policy.shouldAttempt(expirationDate: now.addingTimeInterval(7 * day), refreshedDate: now,
    hasUnresolvedAttempt: false, nextRetryDate: nil, now: now), "Confirmed healthy apps do not renew opportunistically")
expect(policy.shouldAttempt(expirationDate: now.addingTimeInterval(7 * day), refreshedDate: now,
    hasUnresolvedAttempt: false, nextRetryDate: now.addingTimeInterval(hour), now: now, manuallyRequested: true), "Manual renewal bypasses both due window and backoff")

// Regression: the classic lockdown gateway returns XML instead of a path.
let profileFixture = Data([0x30, 0x82, 0x01, 0x02])
let fixtureRoot = FileManager.default.temporaryDirectory.appendingPathComponent("xcross-profile-reader-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: fixtureRoot) }
let rawArray = try PropertyListSerialization.data(fromPropertyList: [profileFixture], format: .xml, options: 0)
let decodedArray = try XCrossProfileDumpReader.read(String(decoding: rawArray, as: UTF8.self), allowedDirectory: fixtureRoot)
expect(decodedArray == [profileFixture], "Classic lockdown XML profile array is decoded")
let rawWrapper = try PropertyListSerialization.data(fromPropertyList: ["ProfileArray": [profileFixture]], format: .xml, options: 0)
let decodedWrapper = try XCrossProfileDumpReader.read(String(decoding: rawWrapper, as: UTF8.self), allowedDirectory: fixtureRoot)
expect(decodedWrapper == [profileFixture], "Remote-pairing response wrapper is decoded")
let profilesDirectory = fixtureRoot.appendingPathComponent("Profiles", isDirectory: true)
try FileManager.default.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
try profileFixture.write(to: profilesDirectory.appendingPathComponent("test.mobileprovision"))
let decodedDirectory = try XCrossProfileDumpReader.read(profilesDirectory.path, allowedDirectory: fixtureRoot)
expect(decodedDirectory == [profileFixture], "Directory output from idevice is decoded")
do {
    _ = try XCrossProfileDumpReader.read(FileManager.default.temporaryDirectory.path, allowedDirectory: fixtureRoot)
    fatalError("FAILED: output outside private staging folder was accepted")
} catch XCrossProfileDumpReadError.unexpectedOutputDirectory {
    checks += 1
}
let noProfiles = try PropertyListSerialization.data(fromPropertyList: ["UnrelatedSecret": profileFixture], format: .xml, options: 0)
do {
    _ = try XCrossProfileDumpReader.read(String(decoding: noProfiles, as: UTF8.self), allowedDirectory: fixtureRoot)
    fatalError("FAILED: arbitrary XML data was treated as a profile")
} catch XCrossProfileDumpReadError.noProfiles {
    checks += 1
}
print("PASS: \(checks) refresh policy and profile-reader checks")
