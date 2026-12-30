#if os(macOS)
import AppKit
import UserNotifications

/// Notifications on this Mac, while the app is open but not in front. The iPhone's come from Apple, see below and "Notifications" in docs/ARCHITECTURE.md.
enum Tell {
    static var onOpen: (URL) -> Void = { _ in }
    private static let listener = Listener()

    /// Asks the first time you send something, because that's when there will be news.
    static func askOnce() {
        let center = UNUserNotificationCenter.current()
        center.delegate = listener
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    }

    /// The chat or session, and how it ended.
    static func say(_ title: String, _ text: String, link: String) {
        guard !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = listener
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        content.userInfo = ["link": link]
        Task { try? await center.add(UNNotificationRequest(identifier: link, content: content, trigger: nil)) } // the same id replaces the older one
    }

    private final class Listener: NSObject, UNUserNotificationCenterDelegate {
        // Not the async kind: that one reports back on another thread, and iOS stops the app for it.
        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
            defer { done() }
            guard let link = (response.notification.request.content.userInfo["link"] as? String).flatMap(URL.init) else { return }
            NSApp.activate()
            NSWorkspace.shared.open([link], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in } // also brings the window back when it was closed
        }
    }
}
#else
import UIKit
import UserNotifications

/// Notifications on this iPhone. The app can't run while it's away, so they come from home through Apple, see "Notifications" in docs/ARCHITECTURE.md.
enum Tell {
    /// Where Apple delivers them, once they're allowed. The PC is told.
    private(set) static var token: String?
    private(set) static var areBlocked = false
    /// Opens what a notification is about. One that started the app waits here until the screen is ready.
    static var onOpen: ((URL) -> Void)? { didSet { if let link = waiting, let onOpen { waiting = nil; onOpen(link) } } }
    private static var waiting: URL?

    nonisolated struct Phone: Encodable {
        let token: String
        let secret = Sealed.secretOrNew()?.base64EncodedString() ?? ""
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
    }

    /// Asks once, when there will be news: the first time you send something, or turn them on.
    static func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await look()
    }

    static func look() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        areBlocked = status == .denied
        if status == .authorized { UIApplication.shared.registerForRemoteNotifications() }
    }

    static func stop() {
        token = nil
        Sealed.forget()
        UIApplication.shared.unregisterForRemoteNotifications()
    }

    static func clear() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }

    final class Listener: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
        func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
            UNUserNotificationCenter.current().delegate = self
            Task { await Tell.look() }
            return true
        }

        func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
            Tell.token = token.map { String(format: "%02x", $0) }.joined()
        }

        // Not the async kind: that one reports back on another thread, and iOS stops the app for it.
        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
            defer { done() }
            guard let link = (response.notification.request.content.userInfo["link"] as? String).flatMap(URL.init) else { return }
            if let onOpen = Tell.onOpen { onOpen(link) } else { Tell.waiting = link }
        }
    }
}
#endif
