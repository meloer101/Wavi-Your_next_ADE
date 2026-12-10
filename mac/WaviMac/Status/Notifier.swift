// Posts a session's notification through the system, only when the user has already allowed Wavi's notifications.
// It never asks for that permission: when to ask is not decided yet.
import UserNotifications

enum Notifier {
  static func post(_ notice: StatusNotification) {
    let (title, body, tag) = (notice.title, notice.body, notice.tag)
    Task {
      let center = UNUserNotificationCenter.current()
      let status = await center.notificationSettings().authorizationStatus
      guard status == .authorized || status == .provisional else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      // One notification per session: a newer one about the same session replaces the older.
      content.threadIdentifier = tag
      try? await center.add(UNNotificationRequest(identifier: tag, content: content, trigger: nil))
    }
  }
}
