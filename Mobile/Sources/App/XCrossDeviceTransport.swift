// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CryptoKit
import Network
import UIKit
import Minimuxer
import SideSign

struct XCrossConnectedDevice: Sendable {
    let udid: String
    let name: String
}

@MainActor
final class XCrossDeviceTransport {
    private let store: XCrossMobileStore
    private let muxer = Minimuxer.shared
    private var startedFingerprint: String?
    private var bootTask: Task<Void, Error>?
    private var connectedUDID: String?

    init(store: XCrossMobileStore) { self.store = store }

    var hasPairing: Bool { FileManager.default.fileExists(atPath: store.pairingURL.path) }

    @discardableResult
    func importPairing(from url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 2 * 1024 * 1024 else {
            throw XCrossMobileError.invalidPairing
        }
        let source = try Data(contentsOf: url)
        guard let content = String(data: source, encoding: .utf8) else {
            throw XCrossMobileError.invalidPairing
        }
        return try importPairing(content: content)
    }

    @discardableResult
    func importPairing(content: String) throws -> String {
        guard let source = content.data(using: .utf8),
              var plist = try PropertyListSerialization.propertyList(from: source, options: [], format: nil) as? [String: Any] else {
            throw XCrossMobileError.invalidPairing
        }
        // pymobiledevice3 remote pair-host uses this spelling; the gateway expects identifier.
        if plist["identifier"] == nil, let host = plist["host_identifier"] as? String {
            plist["identifier"] = host
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        guard let content = String(data: data, encoding: .utf8) else { throw XCrossMobileError.invalidPairing }
        let parsed = try PairingFileParser.parse(content: content)
        if let expected = Bundle.main.object(forInfoDictionaryKey: "ALTDeviceID") as? String,
           !expected.isEmpty, let actual = plist["UDID"] as? String, actual != expected {
            throw XCrossMobileError.deviceMismatch
        }
        try XCrossMobileStore.writePrivate(data, to: store.pairingURL)
        startedFingerprint = nil
        connectedUDID = nil
        return parsed.mode.rawValue
    }

    func startOnDevicePairing(
        hostName: String,
        onReady: @escaping @MainActor () -> Void,
        onAdvertisingFailure: @escaping @MainActor (String) -> Void,
        onPIN: @escaping @MainActor (String) -> Void,
        completion: @escaping @MainActor (Result<Void, Error>) -> Void
    ) throws {
        let directory = store.root.appendingPathComponent("PairingSetup", isDirectory: true)
        try XCrossMobileStore.prepareDirectory(directory)
        let outputURL = directory.appendingPathComponent("pairing.plist")
        try? FileManager.default.removeItem(at: outputURL)

        let pairing = muxer.wirelessPair
        pairing.onReadyToPair = { _, _ in
            Task { @MainActor in onReady() }
        }
        pairing.onAdvertisingError = { message in
            Task { @MainActor in onAdvertisingFailure(message) }
        }
        pairing.onPinReceived = { pin in
            Task { @MainActor in onPIN(pin) }
        }
        pairing.start(
            hostName: hostName,
            hostModel: "Mac17,7",
            outPath: directory.path,
            resolveFileName: { _, _ in "pairing.plist" }
        ) { [weak self] result in
            Task { @MainActor in
                guard let self else {
                    completion(.failure(XCrossMobileError.message("XCross cerró la sesión de emparejamiento.")))
                    return
                }

                pairing.onReadyToPair = nil
                pairing.onAdvertisingError = nil
                pairing.onPinReceived = nil
                switch result {
                case .success(let pairedDevice):
                    do {
                        _ = try self.importPairing(content: pairedDevice.pairingFile.rawContent)
                        try? FileManager.default.removeItem(at: outputURL)
                        completion(.success(()))
                    } catch {
                        completion(.failure(error))
                    }
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    func stopOnDevicePairing() {
        muxer.wirelessPair.stop()
    }

    /// This is the single transfer filename used by xcm mobile setup/repair.
    @discardableResult
    func importBootstrapIfPresent() throws -> Bool {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let source = docs.appendingPathComponent("XCrossBootstrap-pairing.plist")
        guard FileManager.default.fileExists(atPath: source.path) else { return false }
        _ = try importPairing(from: source)
        try FileManager.default.removeItem(at: source)
        return true
    }

    func connect(settings: XCrossMobileSettings) async throws -> XCrossConnectedDevice {
        connectedUDID = nil
        #if targetEnvironment(simulator)
        throw XCrossMobileError.message("La firma e instalación requieren un iPhone físico.")
        #else
        try await ensureStarted(settings: settings)
        await muxer.network.refreshEndpoint()
        try Task.checkCancellation()
        _ = try await muxer.core.isReady(withNetworkCheck: true, withDDIMountCheck: false).get()
        let udid = try await muxer.core.fetchUDID()
        guard !udid.isEmpty else { throw XCrossMobileError.deviceMismatch }
        if let expected = Bundle.main.object(forInfoDictionaryKey: "ALTDeviceID") as? String,
           !expected.isEmpty, expected != udid {
            throw XCrossMobileError.deviceMismatch
        }
        connectedUDID = udid
        return XCrossConnectedDevice(udid: udid, name: UIDevice.current.name)
        #endif
    }

    private func ensureStarted(settings: XCrossMobileSettings) async throws {
        guard hasPairing else { throw XCrossMobileError.pairingRequired }
        let content = try String(contentsOf: store.pairingURL, encoding: .utf8)
        let parsed = try PairingFileParser.parse(content: content)
        let fingerprint = SHA256.hash(data: Data((content + "\(settings.remotePairingPort)").utf8))
            .map { String(format: "%02x", $0) }.joined()
        if let task = bootTask {
            try await task.value
            guard muxer.core.isPairingFileLoaded else { throw XCrossMobileError.invalidPairing }
            return
        }
        if startedFingerprint == fingerprint, muxer.core.isPairingFileLoaded { return }
        let task = Task { @MainActor [self] in
            let diagnostics = ProcessInfo.processInfo.arguments.contains("--xcross-network-diagnostics")
            muxer.core.setLogging(diagnostics)
            muxer.gateway.setLogging(diagnostics)
            let port: UInt16
            if settings.remotePairingPort > 0 {
                port = settings.remotePairingPort
            } else if parsed.mode == .rppairing {
                port = await XCrossPairingPortDiscovery.resolve() ?? PairingProtocol.rppairing.defaultPort
            } else {
                port = PairingProtocol.rppairing.defaultPort
            }
            muxer.set(MinimuxerParams(backend: .idevice, remotePairingPort: port, deviceProbeTimeout: 750))
            await muxer.core.bindConnectionConfig(ConnectionConfigBinding(
                setTunnelIfaceIp: { _ in }, setTunnelPeerIp: { _ in }, setTunnelPeerSubnetMask: { _ in },
                setTunnelPeerReachable: { _ in }, setTunnelIfaceSubnetMask: { _ in },
                getRemoteServerIp: { "" }, setRemoteReachable: { _ in },
                getOverrideTunnelPeerIp: { "" }, setOverrideTunnelPeerReachable: { _ in },
                getConnectionMode: { .localVPN },
                resolveServicePort: { failed in
                    guard settings.remotePairingPort == 0, failed.protocolType == .rppairing,
                          let discovered = await XCrossPairingPortDiscovery.resolve() else { return failed }
                    return ServicePort(protocolType: .rppairing, port: discovered)
                }
            ))
            // LocalDevVPN owns the tunnel. Older saved WireGuard preferences
            // must not start the separate, unconfigured EMProxy server.
            try? await muxer.emproxy.stop()
            let mounts = store.root.appendingPathComponent("DeviceSupport", isDirectory: true)
            try XCrossMobileStore.prepareDirectory(mounts)
            try await muxer.core.start(pairingFile: content, mountPath: mounts.path, preferred: parsed.mode)
            guard muxer.core.isPairingFileLoaded else { throw XCrossMobileError.invalidPairing }
        }
        bootTask = task
        do {
            try await task.value
            startedFingerprint = fingerprint
            bootTask = nil
        } catch {
            bootTask = nil
            throw error
        }
    }

    func install(_ signed: XCrossSignedIPA, willInstall: @MainActor () -> Void = {}) async throws {
        try Task.checkCancellation()
        let bytes = try Data(contentsOf: signed.ipaURL, options: .mappedIfSafe)
        try await muxer.core.sendIpaAfc(bundleId: signed.descriptor.installedBundleIdentifier, ipaBytes: bytes)
        try Task.checkCancellation()
        willInstall()
        try await muxer.core.installIpa(bundleId: signed.descriptor.installedBundleIdentifier)
        try Task.checkCancellation()
    }

    func installProfiles(_ components: [XCrossSignedComponent]) async throws {
        guard !components.isEmpty else { throw XCrossMobileError.profileUnverified }
        for component in components {
            try Task.checkCancellation()
            try await muxer.core.installProvisioningProfile(profile: component.profileData)
        }
    }

    func uninstallApplication(bundleIdentifier: String) async throws {
        try Task.checkCancellation()
        try await muxer.core.removeApp(bundleId: bundleIdentifier)
        try Task.checkCancellation()
    }

    func verify(_ expected: XCrossAppDescriptor, laterThan oldDate: Date?) async throws {
        guard let udid = connectedUDID else { throw XCrossMobileError.deviceMismatch }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("XCross-Profiles-\(UUID())", isDirectory: true)
        try XCrossMobileStore.prepareDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = try await muxer.core.dumpProfiles(docsPath: root.path, mode: .raw)
        try Task.checkCancellation()
        let profiles = try XCrossProfileDumpReader.read(output, allowedDirectory: root)
            .compactMap { try? ProvisioningProfile(data: $0) }
        guard !expected.components.isEmpty else { throw XCrossMobileError.profileUnverified }
        for component in expected.components {
            let serial = Self.normalizeSerial(component.certificateSerialNumber)
            guard profiles.contains(where: { profile in
                profile.bundleIdentifier == component.bundleIdentifier &&
                profile.teamIdentifier == component.teamIdentifier &&
                profile.uuid.uuidString.caseInsensitiveCompare(component.profileUUID) == .orderedSame &&
                profile.deviceIDs.contains { $0.caseInsensitiveCompare(udid) == .orderedSame } &&
                profile.expirationDate >= component.expirationDate &&
                profile.expirationDate > Date() &&
                (oldDate.map { profile.expirationDate > $0 } ?? true) &&
                profile.certificates.contains { certificate in
                    Self.normalizeSerial(certificate.serialNumber) == serial && certificate.expiryDate >= component.expirationDate &&
                    certificate.expiryDate > Date() && (oldDate.map { certificate.expiryDate > $0 } ?? true)
                }
            }) else { throw XCrossMobileError.profileUnverified }
        }
    }

    nonisolated static func normalizeSerial(_ value: String) -> String {
        let result = value.uppercased().filter(\.isHexDigit).drop(while: { $0 == "0" })
        return result.isEmpty ? "0" : String(result)
    }
}

/// Discover only the service port. The connection itself still uses the paired
/// device through the local VPN, and fetchUDID checks the install-time device ID.
@MainActor
private final class XCrossPairingPortDiscovery {
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<UInt16?, Never>?
    private var timeout: Task<Void, Never>?

    static func resolve() async -> UInt16? {
        let discovery = XCrossPairingPortDiscovery()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in discovery.start(continuation) }
        }, onCancel: { Task { @MainActor in discovery.finish(nil) } })
    }

    private func start(_ continuation: CheckedContinuation<UInt16?, Never>) {
        self.continuation = continuation
        guard !Task.isCancelled else { finish(nil); return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self, self.connection == nil, self.continuation != nil else { return }
                let selected = results.first { $0.interfaces.contains { $0.name.hasPrefix("lo") } } ?? results.first
                guard let selected else { return }
                let connection = NWConnection(to: selected.endpoint, using: parameters)
                self.connection = connection
                connection.pathUpdateHandler = { [weak self] path in
                    guard let endpoint = path.remoteEndpoint,
                          case .hostPort(_, let port) = endpoint, port.rawValue > 0 else { return }
                    Task { @MainActor in self?.finish(port.rawValue) }
                }
                connection.stateUpdateHandler = { [weak self, weak connection] state in
                    Task { @MainActor in
                        if case .failed = state { self?.finish(nil); return }
                        if let endpoint = connection?.currentPath?.remoteEndpoint,
                           case .hostPort(_, let port) = endpoint, port.rawValue > 0 {
                            self?.finish(port.rawValue)
                        }
                    }
                }
                connection.start(queue: .main)
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.finish(nil) } }
        }
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            self?.finish(nil)
        }
        browser.start(queue: .main)
    }

    private func finish(_ port: UInt16?) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        browser?.cancel()
        browser = nil
        connection?.cancel()
        connection = nil
        continuation.resume(returning: port)
    }
}
