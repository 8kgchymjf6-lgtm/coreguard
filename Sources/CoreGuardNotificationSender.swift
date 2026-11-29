import Dispatch
import Foundation
@preconcurrency import UserNotifications

@MainActor
protocol CoreGuardNotificationClient: AnyObject {
    func requestAuthorization(completion: @escaping @Sendable (Bool) -> Void)
    func addNotification(
        title: String, body: String, completion: (@Sendable ((any Error)?) -> Void)?
    )
}

@MainActor
protocol CoreGuardUserNotificationCenter: AnyObject {
    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    )
    func add(
        _ request: UNNotificationRequest,
        withCompletionHandler completionHandler: (@Sendable ((any Error)?) -> Void)?
    )
    func setDelegate(_ delegate: UNUserNotificationCenterDelegate?)
}

@MainActor
private final class SystemCoreGuardUserNotificationCenter: CoreGuardUserNotificationCenter {
    private let center = UNUserNotificationCenter.current()

    func requestAuthorization(
        options: UNAuthorizationOptions,
        completionHandler: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        center.requestAuthorization(options: options, completionHandler: completionHandler)
    }

    func add(
        _ request: UNNotificationRequest,
        withCompletionHandler completionHandler: (@Sendable ((any Error)?) -> Void)?
    ) {
        center.add(request, withCompletionHandler: completionHandler)
    }

    func setDelegate(_ delegate: UNUserNotificationCenterDelegate?) {
        center.delegate = delegate
    }
}

@MainActor
final class SystemCoreGuardNotificationClient: NSObject, CoreGuardNotificationClient,
    UNUserNotificationCenterDelegate
{
    private let center: any CoreGuardUserNotificationCenter

    init(center: (any CoreGuardUserNotificationCenter)? = nil) {
        self.center = center ?? SystemCoreGuardUserNotificationCenter()
        super.init()
        self.center.setDelegate(self)
    }

    func requestAuthorization(completion: @escaping @Sendable (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                let details = error as NSError
                NSLog(
                    "CoreGuard notification authorization error: domain=%@ code=%ld description=%@",
                    details.domain, details.code, details.localizedDescription
                )
            }
            completion(granted)
        }
    }

    func addNotification(
        title: String, body: String, completion: (@Sendable ((any Error)?) -> Void)? = nil
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "coreguard-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        center.add(request, withCompletionHandler: completion)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (UNNotificationPresentationOptions)
            -> Void
    ) {
        completionHandler(Self.foregroundPresentationOptions)
    }

    nonisolated static let foregroundPresentationOptions: UNNotificationPresentationOptions = [
        .banner, .sound,
    ]
}

@MainActor
final class CoreGuardNotificationSender {
    private let client: any CoreGuardNotificationClient

    init(client: (any CoreGuardNotificationClient)? = nil) {
        self.client = client ?? SystemCoreGuardNotificationClient()
    }

    enum DeliveryResult: Sendable {
        case accepted, denied, failed
    }

    func send(
        _ message: String, completion: (@MainActor @Sendable (DeliveryResult) -> Void)? = nil
    ) {
        client.requestAuthorization { [weak self] granted in
            Task { @MainActor [weak self] in
                guard granted else {
                    completion?(.denied)
                    return
                }
                self?.client.addNotification(title: "CoreGuard", body: message) { error in
                    guard let completion else { return }
                    let result: DeliveryResult = error == nil ? .accepted : .failed
                    Task { @MainActor in completion(result) }
                }
            }
        }
    }

}

@MainActor
enum CoreGuardNotificationSmokeTest {
    static let commandLineArgument = "--notification-smoke-test"
    private static let skippedStatus: Int32 = 77

    static func run() -> Int32 {
        let client = SystemCoreGuardNotificationClient()
        defer { withExtendedLifetime(client) {} }
        let center = UNUserNotificationCenter.current()
        let state = NotificationSmokeTestState()
        let settingsReady = DispatchSemaphore(value: 0)

        center.getNotificationSettings { settings in
            state.setSettings(settings)
            settingsReady.signal()
        }
        guard settingsReady.wait(timeout: .now() + 5) == .success,
            let settings = state.settings,
            settings.authorizationStatus == .authorized,
            settings.alertSetting == .enabled,
            settings.alertStyle != .none
        else {
            print("Notification smoke test skipped: CoreGuard has no banner authorization.")
            return skippedStatus
        }

        let identifier = "coreguard-notification-smoke-\(UUID().uuidString)"
        let content = UNMutableNotificationContent()
        content.title = "CoreGuard"
        content.body = "macOS notification delivery test"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        let requestAdded = DispatchSemaphore(value: 0)
        center.add(request) { error in
            state.setAddError(error?.localizedDescription)
            requestAdded.signal()
        }
        guard requestAdded.wait(timeout: .now() + 5) == .success else {
            print("Notification smoke test failed: Notification Center did not accept the request.")
            return 1
        }
        if let error = state.addError {
            print("Notification smoke test failed: \(error)")
            return 1
        }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let queryFinished = DispatchSemaphore(value: 0)
            center.getDeliveredNotifications { notifications in
                state.setDelivered(notifications.contains { $0.request.identifier == identifier })
                queryFinished.signal()
            }
            guard queryFinished.wait(timeout: .now() + 2) == .success else {
                print("Notification smoke test failed: delivery status could not be read.")
                return 1
            }
            if state.wasDelivered {
                print("Notification delivered to macOS Notification Center.")
                return 0
            }
            Thread.sleep(forTimeInterval: 0.2)
        }

        print("Notification smoke test failed: the test notification was not delivered.")
        return 1
    }
}

private final class NotificationSmokeTestState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSettings: UNNotificationSettings?
    private var storedAddError: String?
    private var storedWasDelivered = false

    var settings: UNNotificationSettings? {
        lock.lock()
        defer { lock.unlock() }
        return storedSettings
    }

    var addError: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedAddError
    }

    var wasDelivered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedWasDelivered
    }

    func setSettings(_ settings: UNNotificationSettings) {
        lock.lock()
        storedSettings = settings
        lock.unlock()
    }

    func setAddError(_ error: String?) {
        lock.lock()
        storedAddError = error
        lock.unlock()
    }

    func setDelivered(_ delivered: Bool) {
        lock.lock()
        storedWasDelivered = delivered
        lock.unlock()
    }
}
