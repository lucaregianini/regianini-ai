import UserNotifications

/// Opens a locked notification just before the iPhone shows it. If it can't, the general words that came along are shown.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest, withContentHandler show: @escaping (UNNotificationContent) -> Void) {
        guard let text = request.content.userInfo["sealed"] as? String, let secret = Sealed.secret(), let words = Sealed.open(text, with: secret),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return show(request.content) }
        content.title = words.title
        content.body = words.body
        show(content)
    }
}
