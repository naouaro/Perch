import Foundation
import UserNotifications

/// Thin wrapper over `UNUserNotificationCenter` that keeps each task's scheduled
/// local notification in sync with the task's state. Works on iOS, iPadOS, and
/// macOS — no special entitlement or paid account required for local notifications.
final class ReminderCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderCenter()

    private let center = UNUserNotificationCenter.current()

    private override init() {
        super.init()
        center.delegate = self
    }

    /// Ask for permission the first time it's needed. Safe to call repeatedly.
    func requestAuthorizationIfNeeded() {
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            self.center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    /// Fires a notification immediately. Used when Perch acts on your behalf
    /// and you need to know without opening the app.
    func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        center.add(UNNotificationRequest(
            identifier: "perch.event.\(UUID().uuidString)",
            content: content,
            trigger: nil
        ))
    }

    /// Ensure the pending notification for `task` matches its current state:
    /// schedules one if eligible, cancels any existing one otherwise.
    func refresh(for task: TaskItem) {
        guard task.reminderIsEligible, let dueDate = task.dueDate else {
            cancel(for: task)
            return
        }

        let identifier = task.reminderID ?? UUID().uuidString
        task.reminderID = identifier

        let content = UNMutableNotificationContent()
        content.title = task.title.isEmpty ? "Task reminder" : task.title
        if let name = task.project?.name {
            content.body = "In \(name)"
        } else {
            content.body = "My Task Board"
        }
        content.sound = .default

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: dueDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

        // Adding with an existing identifier replaces the previous request.
        center.add(request)
    }

    /// Cancel any pending notification for the task.
    func cancel(for task: TaskItem) {
        guard let identifier = task.reminderID else { return }
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show reminders as a banner even while the app is in the foreground.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}
