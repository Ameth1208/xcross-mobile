// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum XCrossRefreshEventState: String, Codable, Sendable {
    case started, verified, failed, pending, interrupted
}

struct XCrossRefreshEvent: Identifiable, Codable, Sendable {
    let id: UUID
    let date: Date
    let appName: String
    let bundleIdentifier: String
    let state: XCrossRefreshEventState
    let message: String
    let previousExpiration: Date?
    let newExpiration: Date?
}

struct XCrossRefreshProfileSnapshot: Codable, Sendable {
    let originalBundleIdentifier: String
    let bundleIdentifier: String
    let expirationDate: Date
}

struct XCrossRefreshAppSnapshot: Codable, Sendable {
    let bundleIdentifier: String
    let installedBundleIdentifier: String
    let name: String
    let expirationDate: Date
    let refreshedDate: Date
    let isHost: Bool
    let signingCertificateSerial: String?
    let profiles: [XCrossRefreshProfileSnapshot]
}

struct XCrossPendingRefresh: Codable, Sendable {
    let attemptID: UUID
    let startedAt: Date
    let app: XCrossRefreshAppSnapshot
}

struct XCrossRetryState: Codable, Sendable {
    var failureCount: Int
    var nextRetryDate: Date
}

struct XCrossRefreshStoredState: Codable, Sendable {
    var version = 1
    var events: [XCrossRefreshEvent] = []
    var retries: [String: XCrossRetryState] = [:]
    var pending: [String: XCrossPendingRefresh] = [:]
}

/// Stores only app identifiers, dates and fixed diagnostic messages. Never credentials,
/// profile data, certificates, device identifiers or raw engine error descriptions.
@MainActor
final class XCrossRefreshJournalStore {
    private let fileURL: URL
    private(set) var state: XCrossRefreshStoredState

    init(directory: URL? = nil) throws {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("XCross", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var privateRoot = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try privateRoot.setResourceValues(values)
        fileURL = root.appendingPathComponent("refresh-journal.json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let loaded = try JSONDecoder().decode(XCrossRefreshStoredState.self, from: Data(contentsOf: fileURL))
            guard loaded.version == 1 else { throw XCrossRefreshJournalError.unsupportedVersion }
            state = loaded
        } else {
            state = XCrossRefreshStoredState()
        }
    }

    func update(_ body: (inout XCrossRefreshStoredState) -> Void) throws {
        var next = state
        body(&next)
        next.events = Array(next.events.suffix(100))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(next)
        #if os(iOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        state = next
    }
}

enum XCrossRefreshJournalError: Error {
    case unsupportedVersion
}
