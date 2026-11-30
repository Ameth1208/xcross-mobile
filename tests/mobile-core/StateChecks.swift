import Foundation

@main
struct MobileStateChecks {
    @MainActor
    static func main() throws {
        var checks = 0
        func expect(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            if !value() { fatalError("FAILED: \(message)") }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xcross-state-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let profile = XCrossSignedComponent(originalBundleIdentifier: "test.demo", bundleIdentifier: "test.demo.TEAM",
            teamIdentifier: "TEAM", certificateSerialNumber: "ABCD", profileData: Data([1, 2, 3]),
            profileUUID: UUID().uuidString, expirationDate: now.addingTimeInterval(7 * 86400))
        let extensionProfile = XCrossSignedComponent(originalBundleIdentifier: "test.demo.extension",
            bundleIdentifier: "test.demo.TEAM.extension", teamIdentifier: "TEAM", certificateSerialNumber: "ABCD",
            profileData: Data([4]), profileUUID: UUID().uuidString, expirationDate: now.addingTimeInterval(6 * 86400))
        let descriptor = XCrossAppDescriptor(name: "Demo", version: "1.0", originalBundleIdentifier: "test.demo",
            installedBundleIdentifier: "test.demo.TEAM", teamIdentifier: "TEAM", components: [profile, extensionProfile])
        expect(descriptor.expirationDate == extensionProfile.expirationDate, "Earliest extension expiry controls the app deadline")
        let store = try XCrossMobileStore(directory: root)
        let app = XCrossManagedApplication(descriptor: descriptor, sourceArchive: nil, isSelf: false, refreshedAt: now)
        let pending = XCrossPendingOperation(id: UUID(), applicationID: app.id, startedAt: now, action: .install,
            expected: descriptor, previousExpiration: nil, installationConfirmed: false)
        try store.update { state in
            state.applications.append(app)
            state.pending[app.id.uuidString] = pending
            state.settings.automaticRefresh = false
        }
        let reopened = try XCrossMobileStore(directory: root)
        expect(reopened.state.applications.count == 1, "Managed app survives a process restart")
        expect(reopened.state.applications[0].descriptor == descriptor, "All component identities and profiles survive the journal")
        expect(reopened.state.pending[app.id.uuidString]?.installationConfirmed == false, "An interrupted install does not become successful on restart")
        expect(reopened.state.pending[app.id.uuidString]?.expected.components.count == 2, "Pending install keeps extension evidence")
        expect(!reopened.state.settings.automaticRefresh, "Automatic refresh opt-out survives restart")

        try store.update { state in
            for _ in 0..<120 { state.activity.append(XCrossActivity(applicationName: "Demo", result: .pending, message: "Pending")) }
        }
        expect(store.state.activity.count == 100, "Activity is bounded without removing unresolved attempts")
        expect(store.state.pending.count == 1, "History pruning never removes an unresolved installation")

        let source = root.appendingPathComponent("sample.ipa")
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: source)
        let name = try store.copyOriginal(from: source)
        let original = try store.originalURL(named: name)
        try FileManager.default.removeItem(at: source)
        expect(FileManager.default.fileExists(atPath: original.path), "Original archive is retained after the file picker source disappears")
        let originalBytes = try Data(contentsOf: original)
        expect(originalBytes == Data([0x50, 0x4b, 0x03, 0x04]), "Original archive bytes remain unchanged")
        do {
            _ = try store.originalURL(named: "../outside.ipa")
            fatalError("FAILED: path traversal was accepted")
        } catch XCrossMobileError.sourceMissing { checks += 1 }
        let symlink = root.appendingPathComponent("alias.ipa")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: original)
        do {
            _ = try store.copyOriginal(from: symlink)
            fatalError("FAILED: symbolic IPA source was accepted")
        } catch { checks += 1 }

        // A failed write must leave the previously committed in-memory document intact.
        let stateURL = root.appendingPathComponent("state.json")
        let savedData = try Data(contentsOf: stateURL)
        try FileManager.default.removeItem(at: stateURL)
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: true)
        do {
            try store.update { $0.applications.removeAll() }
            fatalError("FAILED: an impossible atomic write succeeded")
        } catch { checks += 1 }
        expect(store.state.applications.count == 1, "Disk write failure rolls back the in-memory mutation")
        expect(store.state.pending.count == 1, "Disk write failure preserves pending verification")
        try FileManager.default.removeItem(at: stateURL)
        try savedData.write(to: stateURL)

        var unsupported = store.state
        unsupported.schemaVersion = 99
        let unsupportedData = try JSONEncoder().encode(unsupported)
        try unsupportedData.write(to: stateURL)
        do {
            _ = try XCrossMobileStore(directory: root)
            fatalError("FAILED: unknown schema was silently reset")
        } catch XCrossMobileError.storageVersion { checks += 1 }
        let remainingBytes = try Data(contentsOf: stateURL)
        expect(remainingBytes == unsupportedData, "Unknown schema data remains untouched for recovery")
        print("PASS: \(checks) mobile persistence and installation-evidence checks")
    }
}
