import Foundation
import SideSign
import CodeSignKit

/// Serializes Apple authentication, provisioning and signing. No CoreData,
/// storyboard, server-side signing or desktop process is used by this engine.
actor XCrossSigningEngine {
    static let shared = XCrossSigningEngine()
    private static let canonicalHostID = "com.xcross.mobile"
    private static let sessionKey = "apple-session"
    private let portal = DeveloperPortal.shared
    private let anisetteServerURL: URL
    private var anisetteProvider: SideSign.AnisetteDataManager?
    private var identity: StoredIdentity?
    private var didLoadIdentity = false
    private var isBusy = false

    private struct StoredIdentity: Codable {
        let auth: AuthSession
        let teams: [Team]
        var selectedTeamIdentifier: String?
    }

    private struct StoredCertificate: Codable {
        let serialNumber: String
        let p12Data: Data
    }

    private struct BundlePlan {
        let app: AppBundle
        let originalIdentifier: String
        let installedIdentifier: String
        let originalGroups: [String]
        let groups: [String]
    }

    init(anisetteServerURL: URL = URL(string: "https://new.ani.sidestore.io")!) {
        self.anisetteServerURL = anisetteServerURL
    }

    func account() throws -> XCrossSigningAccount? {
        guard let identity = try loadIdentity() else { return nil }
        return try summary(identity)
    }

    func signIn(appleID: String,
                password: String,
                verificationHandler: DeveloperPortal.VerificationHandler?,
                accountRepairHandler: DeveloperPortal.AccountRepairHandler? = nil) async throws -> XCrossSigningAccount {
        try beginOperation()
        defer { isBusy = false }
        // Refresh one-time headers while preserving this provider's ADI identity.
        anisetteProvider?.clearCache()
        let anisette = try await freshAnisette()
        let repair: DeveloperPortal.AccountRepairHandler = accountRepairHandler ?? { _, _ in .cancel }
        let auth = try await portal.authenticate(
            appleID: appleID.trimmingCharacters(in: .whitespacesAndNewlines), password: password,
            anisetteData: anisette, xcodeVersion: "27.1 (27B50)", machinePassword: nil,
            accountRepairHandler: repair, verificationHandler: verificationHandler)
        let teams = try await portal.fetchTeams(for: auth.account, session: auth.session)
        guard !teams.isEmpty else { throw XCrossSigningError.noTeams }

        // Match the team that installed this app from the PC. Selecting a different
        // team would give a different sandbox and keychain group on self-renewal.
        let hostTeam = try? Self.inspectInstalledHost().teamIdentifier
        let old = try loadIdentity()
        let previousTeam = old?.auth.account.identifier == auth.account.identifier ? old?.selectedTeamIdentifier : nil
        let selected = teams.first(where: { $0.identifier == hostTeam })?.identifier
            ?? teams.first(where: { $0.identifier == previousTeam })?.identifier
            ?? (teams.count == 1 ? teams.first?.identifier : nil)
        let record = StoredIdentity(auth: auth, teams: teams, selectedTeamIdentifier: selected)
        try saveIdentity(record)
        // The password is intentionally not persisted. The authenticated token and
        // anisette provisioning material are sufficient until Apple expires them.
        return try summary(record)
    }

    func selectTeam(identifier: String) throws -> XCrossSigningAccount {
        guard !isBusy else { throw XCrossSigningError.busy }
        guard var record = try loadIdentity() else { throw XCrossSigningError.notAuthenticated }
        guard record.teams.contains(where: { $0.identifier == identifier }) else {
            throw XCrossSigningError.unknownTeam
        }
        record.selectedTeamIdentifier = identifier
        try saveIdentity(record)
        return try summary(record)
    }

    func signOut() throws {
        guard !isBusy else { throw XCrossSigningError.busy }
        try XCrossSecureStore.delete(Self.sessionKey)
        identity = nil
        didLoadIdentity = true
        // Certificates are not revoked. Existing installed apps keep their validity.
    }

    func importSigningIdentity(p12Data: Data, password: String?) async throws -> XCrossSigningAccount {
        try beginOperation()
        defer { isBusy = false }
        let (record, team, session) = try await authenticatedContext()
        let key = try KeyStore(p12Data: p12Data, password: password)
        let certificates = try await portal.fetchCertificates(for: team, session: session)
        guard !key.privateKey.isEmpty,
              let certificate = certificates.first(where: { Self.sameSerial($0.serialNumber, key.serialNumber) }),
              certificate.expiryDate > Date() else {
            throw XCrossSigningError.missingSigningCertificate
        }
        try saveCertificate(KeyStore(certificate: certificate, privateKey: key.privateKey), team: team)
        return try summary(record)
    }

    /// Accepts a .ipa or a .app, including Bundle.main.bundleURL for self-repair.
    /// The caller owns the output workspace after success and removes it only
    /// after retaining its IPA and finishing installation.
    func sign(sourceURL: URL,
              deviceUDID: String,
              deviceName: String,
              preferredBundleIdentifier: String? = nil,
              isSelf: Bool = false) async throws -> XCrossSignedIPA {
        try beginOperation()
        defer { isBusy = false }
        let (_, team, session) = try await authenticatedContext()
        try await ensureDevice(udid: deviceUDID, name: deviceName, team: team, session: session)
        let prepared = try XCrossSigningWorkspace.prepare(sourceURL: sourceURL)
        var succeeded = false
        defer { if !succeeded { try? XCrossSigningWorkspace.remove(prepared.directory) } }
        guard let app = AppBundle(fileURL: prepared.appURL) else {
            throw XCrossSigningError.invalidIPA("No se puede leer el paquete de la app.")
        }
        let plans = try makePlans(app: app, team: team, preferred: preferredBundleIdentifier, isSelf: isSelf)
        for plan in plans {
            guard let executable = plan.app.executableURL else {
                throw XCrossSigningError.invalidIPA("Falta el ejecutable de \(plan.app.name).")
            }
            if try MachOParser(url: executable).isEncrypted() { throw XCrossSigningError.encryptedApp }
        }

        let key = try await signingKey(team: team, session: session, deviceName: deviceName)
        var appIDs = try await portal.fetchAppIDs(for: team, session: session)
        var existingGroups: [AppGroup]?
        var profiles: [ProvisioningProfile] = []
        var components: [XCrossSignedComponent] = []

        for plan in plans {
            try Task.checkCancellation()
            var appID: AppID
            if let existing = appIDs.first(where: { $0.bundleIdentifier == plan.installedIdentifier }) {
                appID = existing
            } else {
                appID = try await portal.addAppID(withName: Self.portalName(plan.app.name),
                    bundleIdentifier: plan.installedIdentifier, team: team, session: session)
                appIDs.append(appID)
            }
            appID = try await configureFeatures(appID, app: plan.app, groups: plan.groups,
                                               team: team, session: session)
            if !plan.groups.isEmpty {
                if existingGroups == nil {
                    existingGroups = try await portal.fetchAppGroups(for: team, session: session)
                }
                var assigned: [AppGroup] = []
                for identifier in plan.groups {
                    if let existing = existingGroups?.first(where: { $0.identifier == identifier }) {
                        assigned.append(existing)
                    } else {
                        let group = try await portal.addAppGroup(name: Self.portalName("XCross " + identifier),
                            groupIdentifier: identifier, team: team, session: session)
                        existingGroups?.append(group)
                        assigned.append(group)
                    }
                }
                appID = try await portal.assignAppGroups(assigned, to: appID, team: team, session: session)
            }
            let profile = try await portal.downloadProvisioningProfile(for: appID, team: team, session: session)
            try Self.validate(profile: profile, identifier: plan.installedIdentifier,
                              teamIdentifier: team.identifier, deviceUDID: deviceUDID,
                              certificateSerial: key.serialNumber, requiredGroups: plan.groups)
            profiles.append(profile)
            components.append(Self.component(profile: profile, originalIdentifier: plan.originalIdentifier,
                                             certificateSerial: key.serialNumber))
            var info = plan.app.infoPlist
            info["CFBundleIdentifier"] = plan.installedIdentifier
            info[XCrossSigningWorkspace.originalIdentifierKey] = plan.originalIdentifier
            info[XCrossSigningWorkspace.originalGroupsKey] = plan.originalGroups
            // No signing key is ever embedded in an output IPA. If the desktop
            // bootstrap carried its key, it has already been migrated to Keychain.
            info.removeValue(forKey: "ALTCertificateID")
            try plan.app.writeInfoPlist(info)
            let bootstrapKey = plan.app.fileURL.appendingPathComponent("ALTCertificate.p12")
            if FileManager.default.fileExists(atPath: bootstrapKey.path) {
                try FileManager.default.removeItem(at: bootstrapKey)
            }
        }

        // AppBundleSigner falls back to its first profile for an unmatched ID.
        // Check the complete bundle set ourselves so that fallback is unreachable.
        guard let rewritten = AppBundle(fileURL: prepared.appURL),
              Set(([rewritten] + Array(rewritten.appExtensions)).map(\.bundleIdentifier)) == Set(profiles.map(\.bundleIdentifier)),
              profiles.count == plans.count else {
            throw XCrossSigningError.invalidIPA("La lista de perfiles no coincide con las apps y extensiones.")
        }
        try await AppBundleSigner(team: team, keyStore: key).signApp(at: prepared.appURL,
                                                                   provisioningProfiles: profiles)
        try Self.verifySignedOutput(at: prepared.appURL, components: components, preservingHost: isSelf)
        let ipa = try FileManager.default.zipAppBundle(at: prepared.appURL)
        let iconData = app.iconURL.flatMap { try? Data(contentsOf: $0) }
        let descriptor = XCrossAppDescriptor(name: app.name, version: app.version,
            originalBundleIdentifier: plans[0].originalIdentifier,
            installedBundleIdentifier: plans[0].installedIdentifier,
            teamIdentifier: team.identifier, components: components)
        succeeded = true
        return XCrossSignedIPA(ipaURL: ipa, workspaceURL: prepared.directory, descriptor: descriptor, iconData: iconData)
    }

    /// Refreshes compatible provisioning without changing the existing Mach-O
    /// signature. This also works with the PC's certificate without its private key.
    func renewProfiles(components: [XCrossSignedComponent],
                       deviceUDID: String,
                       deviceName: String) async throws -> [XCrossSignedComponent] {
        try beginOperation()
        defer { isBusy = false }
        guard !components.isEmpty else { throw XCrossSigningError.requiresResigning }
        let (_, team, session) = try await authenticatedContext()
        guard components.allSatisfy({ $0.teamIdentifier == team.identifier }) else {
            throw XCrossSigningError.differentHostTeam
        }
        try await ensureDevice(udid: deviceUDID, name: deviceName, team: team, session: session)
        let certificates = try await portal.fetchCertificates(for: team, session: session)
        for component in components {
            guard certificates.contains(where: {
                Self.sameSerial($0.serialNumber, component.certificateSerialNumber) && $0.expiryDate > Date()
            }) else { throw XCrossSigningError.requiresResigning }
        }
        let appIDs = try await portal.fetchAppIDs(for: team, session: session)
        var renewed: [XCrossSignedComponent] = []
        for component in components {
            try Task.checkCancellation()
            guard let appID = appIDs.first(where: { $0.bundleIdentifier == component.bundleIdentifier }) else {
                throw XCrossSigningError.requiresResigning
            }
            let previous = try ProvisioningProfile(data: component.profileData)
            guard previous.bundleIdentifier == component.bundleIdentifier,
                  previous.teamIdentifier == component.teamIdentifier,
                  previous.certificates.contains(where: { Self.sameSerial($0.serialNumber, component.certificateSerialNumber) }) else {
                throw XCrossSigningError.requiresResigning
            }
            let groups = (previous.entitlements[Entitlement.appGroups.rawValue] as? [String]) ?? []
            let profile = try await portal.downloadProvisioningProfile(for: appID, team: team, session: session)
            // An active portal certificate may no longer be included in the
            // automatically generated profile. That needs a full re-sign.
            if profile.bundleIdentifier == component.bundleIdentifier,
               profile.teamIdentifier == component.teamIdentifier,
               !profile.certificates.contains(where: { Self.sameSerial($0.serialNumber, component.certificateSerialNumber) }) {
                throw XCrossSigningError.requiresResigning
            }
            try Self.validate(profile: profile, identifier: component.bundleIdentifier,
                teamIdentifier: component.teamIdentifier, deviceUDID: deviceUDID,
                certificateSerial: component.certificateSerialNumber, requiredGroups: groups)
            let refreshed = Self.component(profile: profile, originalIdentifier: component.originalBundleIdentifier,
                                           certificateSerial: component.certificateSerialNumber)
            guard refreshed.expirationDate > component.expirationDate else {
                if profile.expirationDate > component.expirationDate { throw XCrossSigningError.requiresResigning }
                throw XCrossSigningError.profileNotExtended(component.bundleIdentifier)
            }
            renewed.append(refreshed)
        }
        return renewed
    }

    func iconData(sourceURL: URL) throws -> Data? {
        let prepared = try XCrossSigningWorkspace.prepare(sourceURL: sourceURL)
        defer { try? XCrossSigningWorkspace.remove(prepared.directory) }
        guard let app = AppBundle(fileURL: prepared.appURL), let iconURL = app.iconURL else { return nil }
        return try Data(contentsOf: iconURL)
    }

    nonisolated func discardWorkspace(for result: XCrossSignedIPA) throws {
        try XCrossSigningWorkspace.remove(result.workspaceURL)
    }

    /// Embedded profiles are a baseline, not proof of a later profile-only refresh.
    /// The caller reconciles with profiles read back from the actual device.
    nonisolated static func inspectInstalledHost() throws -> XCrossAppDescriptor {
        guard let app = AppBundle(fileURL: Bundle.main.bundleURL), let profile = app.provisioningProfile,
              hostIdentifiers(team: profile.teamIdentifier).contains(app.bundleIdentifier),
              profile.bundleIdentifier == app.bundleIdentifier,
              app.entitlements[Entitlement.teamIdentifier.rawValue] as? String == profile.teamIdentifier,
              app.entitlements[Entitlement.applicationIdentifier.rawValue] as? String == profile.teamIdentifier + "." + app.bundleIdentifier else {
            throw XCrossSigningError.invalidHostIdentity
        }
        let apps = [app] + app.appExtensions.sorted { $0.bundleIdentifier < $1.bundleIdentifier }
        let components = try apps.map { item -> XCrossSignedComponent in
            guard let itemProfile = item.provisioningProfile, itemProfile.bundleIdentifier == item.bundleIdentifier,
                  itemProfile.teamIdentifier == profile.teamIdentifier,
                  item.bundleIdentifier == app.bundleIdentifier || item.bundleIdentifier.hasPrefix(app.bundleIdentifier + ".") else {
                throw XCrossSigningError.invalidHostIdentity
            }
            let certificate = try signingCertificate(in: item, profile: itemProfile)
            let suffix = item.bundleIdentifier == app.bundleIdentifier ? "" : String(item.bundleIdentifier.dropFirst(app.bundleIdentifier.count))
            return component(profile: itemProfile, originalIdentifier: canonicalHostID + suffix,
                             certificateSerial: certificate.serialNumber)
        }
        return XCrossAppDescriptor(name: app.name, version: app.version,
            originalBundleIdentifier: canonicalHostID, installedBundleIdentifier: app.bundleIdentifier,
            teamIdentifier: profile.teamIdentifier, components: components)
    }
}

private extension XCrossSigningEngine {
    func beginOperation() throws {
        guard !isBusy else { throw XCrossSigningError.busy }
        isBusy = true
    }

    private func loadIdentity() throws -> StoredIdentity? {
        if !didLoadIdentity {
            if let data = try XCrossSecureStore.read(Self.sessionKey) {
                identity = try JSONDecoder().decode(StoredIdentity.self, from: data)
            }
            didLoadIdentity = true
        }
        return identity
    }

    private func saveIdentity(_ record: StoredIdentity) throws {
        try XCrossSecureStore.write(JSONEncoder().encode(record), name: Self.sessionKey)
        identity = record
        didLoadIdentity = true
    }

    private func summary(_ record: StoredIdentity) throws -> XCrossSigningAccount {
        var serial: String?
        if let team = record.selectedTeamIdentifier,
           let data = try XCrossSecureStore.read("certificate." + team) {
            serial = try JSONDecoder().decode(StoredCertificate.self, from: data).serialNumber
        }
        return XCrossSigningAccount(appleID: record.auth.account.appleID,
            teams: record.teams.map { XCrossSigningTeam(identifier: $0.identifier, name: $0.name, isFree: $0.type == .free) },
            selectedTeamIdentifier: record.selectedTeamIdentifier, certificateSerialNumber: serial)
    }

    private func authenticatedContext() async throws -> (StoredIdentity, Team, Session) {
        guard let record = try loadIdentity() else { throw XCrossSigningError.notAuthenticated }
        guard record.auth.session.isValid else { throw XCrossSigningError.sessionExpired }
        guard let selected = record.selectedTeamIdentifier else { throw XCrossSigningError.selectTeam }
        guard let team = record.teams.first(where: { $0.identifier == selected }) else {
            throw XCrossSigningError.unknownTeam
        }
        guard team.type != .unknown else { throw XCrossSigningError.unsupportedTeam }
        var session = record.auth.session
        session.anisetteData = try await freshAnisette()
        return (record, team, session)
    }

    func freshAnisette() async throws -> SideSign.AnisetteData {
        let identifier: UUID
        // Keep remote provisioning separate from the previous local ODA identity.
        let providerKey = "anisette-remote-v1." + anisetteServerURL.absoluteString
        if let data = try XCrossSecureStore.read(providerKey + ".identifier"),
           let text = String(data: data, encoding: .utf8), let saved = UUID(uuidString: text) {
            identifier = saved
        } else {
            identifier = UUID()
            try XCrossSecureStore.write(Data(identifier.uuidString.utf8), name: providerKey + ".identifier")
        }
        if anisetteProvider == nil {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            anisetteProvider = SideSign.AnisetteDataManager(baseDirectory: support.appendingPathComponent("Anisette", isDirectory: true))
        }
        guard let provider = anisetteProvider else { throw XCrossSigningError.notAuthenticated }
        // Provisioning and login must use the same client identity as the server.
        var request = URLRequest(url: anisetteServerURL.appendingPathComponent("v3/client_info"))
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw XCrossSigningError.anisetteUnavailable
        }
        let client = try JSONDecoder().decode(AnisetteClientInfo.self, from: data)
        guard !client.clientInfo.isEmpty, !client.userAgent.isEmpty else {
            throw XCrossSigningError.anisetteUnavailable
        }
        let previousBlob = try XCrossSecureStore.read(providerKey + ".blob")
        let generated = try await provider.fetchAnisetteData(
            mode: .remote(server: anisetteServerURL),
            identifier: identifier, existingAdiBlob: previousBlob,
            headers: .init(rawHeaders: ["X-Mme-Client-Info": client.clientInfo, "User-Agent": client.userAgent]))
        if let blob = generated.newAdiBlob {
            try XCrossSecureStore.write(blob, name: providerKey + ".blob")
        }
        return generated.data
    }

    private struct AnisetteClientInfo: Decodable {
        let clientInfo: String
        let userAgent: String

        enum CodingKeys: String, CodingKey {
            case clientInfo = "client_info"
            case userAgent = "user_agent"
        }
    }

    func ensureDevice(udid: String, name: String, team: Team, session: Session) async throws {
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
        guard (20...64).contains(udid.utf8.count), udid.unicodeScalars.allSatisfy(allowed.contains) else {
            throw XCrossSigningError.invalidDevice
        }
        let devices = try await portal.fetchDevices(for: team, types: [.iPhone, .iPad], session: session)
        if devices.contains(where: { $0.identifier.caseInsensitiveCompare(udid) == .orderedSame }) { return }
        _ = try await portal.registerDevice(name: name.isEmpty ? "XCross iPhone" : name,
            identifier: udid, type: .iPhone, team: team, session: session)
    }

    func signingKey(team: Team, session: Session, deviceName: String) async throws -> KeyStore {
        let certificates = try await portal.fetchCertificates(for: team, session: session)
        if let data = try XCrossSecureStore.read("certificate." + team.identifier) {
            let stored = try JSONDecoder().decode(StoredCertificate.self, from: data)
            if let current = certificates.first(where: {
                Self.sameSerial($0.serialNumber, stored.serialNumber) && $0.expiryDate > Date().addingTimeInterval(48 * 3_600)
            }) {
                let key = try KeyStore(p12Data: stored.p12Data)
                guard !key.privateKey.isEmpty, Self.sameSerial(key.serialNumber, current.serialNumber) else {
                    throw XCrossSigningError.missingSigningCertificate
                }
                return KeyStore(certificate: current, privateKey: key.privateKey)
            }
        }
        if let imported = try importEmbeddedKey(certificates: certificates, team: team) { return imported }
        do {
            let key = try await portal.addCertificate(machineName: Self.portalName("XCross " + deviceName),
                type: .development, to: team, session: session)
            guard !key.privateKey.isEmpty, key.expiryDate > Date() else {
                throw XCrossSigningError.missingSigningCertificate
            }
            // Persist immediately. A later network/profile failure must not orphan
            // the private key and consume another certificate on the next retry.
            try saveCertificate(key, team: team)
            return key
        } catch DeveloperPortalError.tooManyCertificates {
            throw XCrossSigningError.certificateLimit
        }
    }

    func saveCertificate(_ key: KeyStore, team: Team) throws {
        let stored = StoredCertificate(serialNumber: key.serialNumber, p12Data: try key.exportP12())
        try XCrossSecureStore.write(JSONEncoder().encode(stored), name: "certificate." + team.identifier)
    }

    func importEmbeddedKey(certificates: [X509Certificate], team: Team) throws -> KeyStore? {
        guard let host = try? Self.inspectInstalledHost(), host.teamIdentifier == team.identifier,
              let serial = host.components.first?.certificateSerialNumber,
              let certificate = certificates.first(where: {
                  Self.sameSerial($0.serialNumber, serial) && $0.expiryDate > Date().addingTimeInterval(48 * 3_600)
              }) else {
            return nil
        }
        let url = Bundle.main.bundleURL.appendingPathComponent("ALTCertificate.p12")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let passwords: [String?] = [serial, serial.lowercased(), serial.uppercased(), certificate.machineIdentifier, nil, ""]
        for password in passwords {
            if let key = try? KeyStore(p12Data: data, password: password),
               !key.privateKey.isEmpty, Self.sameSerial(key.serialNumber, serial) {
                let imported = KeyStore(certificate: certificate, privateKey: key.privateKey)
                try saveCertificate(imported, team: team)
                return imported
            }
        }
        return nil
    }

    private func makePlans(app: AppBundle, team: Team, preferred: String?, isSelf: Bool) throws -> [BundlePlan] {
        let original = isSelf ? Self.canonicalHostID :
            ((app.infoPlist[XCrossSigningWorkspace.originalIdentifierKey] as? String) ?? app.bundleIdentifier)
        let target: String
        if isSelf {
            let host = try Self.inspectInstalledHost()
            guard host.teamIdentifier == team.identifier else { throw XCrossSigningError.differentHostTeam }
            guard preferred == nil || preferred == host.installedBundleIdentifier,
                  Self.hostIdentifiers(team: team.identifier).contains(app.bundleIdentifier),
                  let live = AppBundle(fileURL: Bundle.main.bundleURL),
                  (live.entitlements[Entitlement.keychainAccessGroups.rawValue] as? [String] ?? []) ==
                    (app.entitlements[Entitlement.keychainAccessGroups.rawValue] as? [String] ?? []),
                  (live.entitlements[Entitlement.appGroups.rawValue] as? [String] ?? []) ==
                    (app.entitlements[Entitlement.appGroups.rawValue] as? [String] ?? []) else {
                throw XCrossSigningError.invalidHostIdentity
            }
            target = host.installedBundleIdentifier
        } else if let preferred {
            target = preferred
        } else if app.provisioningProfile?.teamIdentifier == team.identifier {
            target = app.bundleIdentifier
        } else {
            target = original + "." + team.identifier
        }
        try Self.validateBundleIdentifier(target)
        let apps = [app] + app.appExtensions.sorted { $0.bundleIdentifier < $1.bundleIdentifier }
        var plans: [BundlePlan] = []
        for item in apps {
            let suffix: String
            if item.bundleIdentifier == app.bundleIdentifier {
                suffix = ""
            } else {
                guard item.bundleIdentifier.hasPrefix(app.bundleIdentifier + ".") else {
                    throw XCrossSigningError.invalidIPA("Una extensión no pertenece al identificador de la app.")
                }
                suffix = String(item.bundleIdentifier.dropFirst(app.bundleIdentifier.count))
            }
            let itemOriginal = (item.infoPlist[XCrossSigningWorkspace.originalIdentifierKey] as? String) ?? original + suffix
            let itemTarget = target + suffix
            try Self.validateBundleIdentifier(itemTarget)
            let originalGroups = (item.infoPlist[XCrossSigningWorkspace.originalGroupsKey] as? [String])
                ?? (item.entitlements[Entitlement.appGroups.rawValue] as? [String]) ?? []
            let groups: [String]
            if isSelf || item.provisioningProfile?.teamIdentifier == team.identifier {
                groups = (item.entitlements[Entitlement.appGroups.rawValue] as? [String]) ?? []
            } else {
                groups = originalGroups.map { group in
                    if group.hasSuffix("." + team.identifier) || group.hasPrefix("group.XCR-" + team.identifier + ".") ||
                        group.hasPrefix("group.XTL-" + team.identifier + ".") { return group }
                    return group + "." + team.identifier
                }
            }
            plans.append(BundlePlan(app: item, originalIdentifier: itemOriginal, installedIdentifier: itemTarget,
                                    originalGroups: originalGroups, groups: Array(Set(groups)).sorted()))
        }
        guard Set(plans.map(\.installedIdentifier)).count == plans.count else {
            throw XCrossSigningError.invalidIPA("Dos componentes tienen el mismo identificador.")
        }
        return plans
    }

    func configureFeatures(_ appID: AppID, app: AppBundle, groups: [String],
                           team: Team, session: Session) async throws -> AppID {
        guard let allowed = team.type.allowedFeatures else { throw XCrossSigningError.unsupportedTeam }
        var updated = appID
        for (key, value) in app.entitlements {
            guard let feature = Feature(entitlement: Entitlement(rawValue: key)), allowed.contains(feature) else { continue }
            let enabled: Bool
            if let values = value as? [String] { enabled = !values.isEmpty }
            else if let boolean = value as? Bool { enabled = boolean }
            else { enabled = true }
            updated.features[feature] = enabled ? "true" : "false"
        }
        if !groups.isEmpty { updated.features[.appGroups] = "true" }
        if updated.features != appID.features {
            return try await portal.updateAppID(updated, team: team, session: session)
        }
        return appID
    }

    nonisolated static func component(profile: ProvisioningProfile, originalIdentifier: String,
                                     certificateSerial: String) -> XCrossSignedComponent {
        let certificateExpiry = profile.certificates.first(where: { sameSerial($0.serialNumber, certificateSerial) })?.expiryDate ?? .distantPast
        return XCrossSignedComponent(originalBundleIdentifier: originalIdentifier,
            bundleIdentifier: profile.bundleIdentifier, teamIdentifier: profile.teamIdentifier,
            certificateSerialNumber: certificateSerial, profileData: profile.data,
            profileUUID: profile.uuid.uuidString, expirationDate: min(profile.expirationDate, certificateExpiry))
    }

    nonisolated static func validate(profile: ProvisioningProfile, identifier: String,
                                    teamIdentifier: String, deviceUDID: String,
                                    certificateSerial: String, requiredGroups: [String]) throws {
        guard profile.bundleIdentifier == identifier, profile.teamIdentifier == teamIdentifier,
              profile.deviceIDs.contains(where: { $0.caseInsensitiveCompare(deviceUDID) == .orderedSame }),
              profile.expirationDate > Date(),
              profile.certificates.contains(where: { sameSerial($0.serialNumber, certificateSerial) && $0.expiryDate > Date() }) else {
            throw XCrossSigningError.invalidProfile(identifier)
        }
        let groups = Set((profile.entitlements[Entitlement.appGroups.rawValue] as? [String]) ?? [])
        guard Set(requiredGroups).isSubset(of: groups) else { throw XCrossSigningError.missingAppGroups(identifier) }
    }

    nonisolated static func signingCertificate(in app: AppBundle, profile: ProvisioningProfile) throws -> X509Certificate {
        guard let executable = app.executableURL else { throw XCrossSigningError.invalidHostIdentity }
        let parser = try MachOParser(url: executable)
        let signingCertificates = parser.certificates().compactMap { X509Certificate(data: $0) }
        let matches = signingCertificates.filter { candidate in
            profile.certificates.contains { sameSerial($0.serialNumber, candidate.serialNumber) }
        }
        guard matches.count == 1, let certificate = matches.first else {
            throw XCrossSigningError.missingSigningCertificate
        }
        return certificate
    }

    nonisolated static func verifySignedOutput(at url: URL, components: [XCrossSignedComponent], preservingHost: Bool) throws {
        guard let main = AppBundle(fileURL: url) else { throw XCrossSigningError.invalidIPA("La app firmada no se puede leer.") }
        if preservingHost {
            guard let live = AppBundle(fileURL: Bundle.main.bundleURL),
                  main.bundleIdentifier == live.bundleIdentifier else { throw XCrossSigningError.invalidHostIdentity }
            for entitlement in [Entitlement.keychainAccessGroups, .appGroups] {
                let before = Set(live.entitlements[entitlement.rawValue] as? [String] ?? [])
                let after = Set(main.entitlements[entitlement.rawValue] as? [String] ?? [])
                guard before == after else { throw XCrossSigningError.invalidHostIdentity }
            }
        }
        for app in [main] + Array(main.appExtensions) {
            guard let expected = components.first(where: { $0.bundleIdentifier == app.bundleIdentifier }),
                  let profile = app.provisioningProfile, profile.uuid.uuidString == expected.profileUUID,
                  profile.teamIdentifier == expected.teamIdentifier,
                  app.entitlements[Entitlement.applicationIdentifier.rawValue] as? String == expected.teamIdentifier + "." + expected.bundleIdentifier,
                  sameSerial(try signingCertificate(in: app, profile: profile).serialNumber, expected.certificateSerialNumber) else {
                throw XCrossSigningError.invalidProfile(app.bundleIdentifier)
            }
        }
    }

    nonisolated static func sameSerial(_ lhs: String, _ rhs: String) -> Bool {
        func normalized(_ value: String) -> String? {
            let hex = value.uppercased().filter { !$0.isWhitespace && $0 != ":" }
            guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit) else { return nil }
            let withoutZeros = hex.drop(while: { $0 == "0" })
            return withoutZeros.isEmpty ? "0" : String(withoutZeros)
        }
        guard let first = normalized(lhs), let second = normalized(rhs) else { return false }
        return first == second
    }

    nonisolated static func hostIdentifiers(team: String) -> Set<String> {
        guard team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return [] }
        return [canonicalHostID, canonicalHostID + "." + team,
                "XCR-" + team + "." + canonicalHostID, "XTL-" + team + "." + canonicalHostID]
    }

    nonisolated static func validateBundleIdentifier(_ identifier: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !identifier.isEmpty, identifier.utf8.count <= 255,
              identifier.unicodeScalars.allSatisfy(allowed.contains),
              !identifier.split(separator: ".", omittingEmptySubsequences: false).contains("") else {
            throw XCrossSigningError.invalidIPA("El identificador del paquete no es válido.")
        }
    }

    nonisolated static func portalName(_ name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
        let ascii = latin.applyingTransform(StringTransform("Latin-ASCII"), reverse: false) ?? latin
        let cleaned = String(ascii.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " " || $0 == "-") }.prefix(50))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "XCross App" : cleaned
    }
}
