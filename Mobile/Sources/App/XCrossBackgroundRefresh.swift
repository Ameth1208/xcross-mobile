// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import UIKit
import BackgroundTasks
import UserNotifications

@MainActor
final class XCrossSelfInstallAssertion {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func start(onExpiration: @escaping @MainActor () -> Void) {
        guard identifier == .invalid else { return }
        identifier = UIApplication.shared.beginBackgroundTask(withName: "XCross self install") { [weak self] in
            Task { @MainActor in
                // Return iOS's assertion immediately, even if the install RPC cannot cancel.
                self?.end()
                onExpiration()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}

@MainActor
enum XCrossBackgroundRefresh {
    static var identifier: String {
        "\(Bundle.main.bundleIdentifier ?? "com.xcross.mobile").refresh"
    }

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in XCrossBackgroundRun(task: task).start() }
        }
    }

    static func schedule() {
        let model = XCrossMobileModel.shared
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        guard model.state.settings.automaticRefresh else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        let nextRetry = model.state.applications.compactMap(\.nextRetryAt).min()
        let normal = Date().addingTimeInterval(12 * 60 * 60)
        request.earliestBeginDate = max(Date().addingTimeInterval(15 * 60), min(nextRetry ?? normal, normal))
        // iOS decides whether and when to launch. Foreground renewal remains available.
        try? BGTaskScheduler.shared.submit(request)
    }
}

@MainActor
enum XCrossPairingBackground {
    // Continued-processing identifiers require a per-process suffix. The
    // matching wildcard is listed in Info.plist and rebased when xtool signs.
    static let identifier: String = {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.xcross.mobile"
        return "\(bundleIdentifier).pairing.\(UUID().uuidString)"
    }()
    private(set) static var isRegistered = false

    static func register() {
        guard #available(iOS 26.0, *) else { return }
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                XCrossMobileModel.shared.attachPairingBackgroundTask(task)
            }
        }
    }

    @available(iOS 26.0, *)
    static func submit() throws {
        guard isRegistered else {
            throw XCrossMobileError.message("iOS no registró la tarea de emparejamiento. Cierra y vuelve a abrir XCross Mobile; si sigue igual, deja la app abierta al enlazar.")
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: "Enlazar XCross Mobile",
            subtitle: "Esperando autorización en Ajustes"
        )
        request.strategy = .fail
        try BGTaskScheduler.shared.submit(request)
    }
}

/// Completion has a separate deadline: a native gateway call can outlive Swift
/// cancellation. Keep the model locked until that call really exits, but always
/// return the allotted background task promptly and leave its journal pending.
@MainActor
private final class XCrossBackgroundRun {
    private let task: BGAppRefreshTask
    private var finished = false
    private var work: Task<Void, Never>?
    private var deadline: Task<Void, Never>?

    init(task: BGAppRefreshTask) { self.task = task }

    func start() {
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expire() }
        }
        work = Task { @MainActor [self] in
            let success = await XCrossMobileModel.shared.refresh(manual: false)
            complete(success: success)
        }
        deadline = Task { @MainActor [self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) } catch { return }
            expire()
        }
    }

    private func expire() {
        work?.cancel()
        complete(success: false)
    }

    private func complete(success: Bool) {
        guard !finished else { return }
        finished = true
        deadline?.cancel()
        deadline = nil
        task.expirationHandler = nil
        task.setTaskCompleted(success: success)
        XCrossBackgroundRefresh.schedule()
        // work holds self while an uncancellable install finishes; do not reset the app lock.
    }
}

@MainActor
final class XCrossMobileAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        XCrossBackgroundRefresh.register()
        XCrossPairingBackground.register()
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        XCrossBackgroundRefresh.schedule()
    }
}
