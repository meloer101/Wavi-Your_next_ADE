// Posts a session's notification through the system, only when the user has already allowed Wavi's notifications.
// It never asks for that permission: when to ask is not decided yet. A click shows the notification's session, or the
// overview for a merged one, in the main window (the Electron app's handleNotificationClick).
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

/// The notification centre's delegate: a click hands the notification's tag (its request identifier) to `Overlays`.
/// Set at launch, so a click that launches the app is seen too.
@MainActor
final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate {
  static let shared = NotificationClicks()
  weak var overlays: Overlays?

  static func install(_ overlays: Overlays) {
    shared.overlays = overlays
    UNUserNotificationCenter.current().delegate = shared
  }

  func open(_ tag: String) { overlays?.notice = tag }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let tag = response.notification.request.identifier
    await open(tag)
  }
}
