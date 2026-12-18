import Foundation
import UserNotifications

enum NotificationService {
    private static let scheduledVersionKey = "notifications_scheduled_v2"

    enum ID {
        static let lunch = "lunch_check"
        static let eod = "eod_summary"
        static let weekly = "weekly_review"
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func ensureRemindersScheduled() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: scheduledVersionKey) else { return }
        scheduleDailyReminders()
        scheduleWeeklyReview()
        defaults.set(true, forKey: scheduledVersionKey)
    }

    static func scheduleDailyReminders() {
        let center = UNUserNotificationCenter.current()

        // Lunch check — 1 PM daily
        let lunchContent = UNMutableNotificationContent()
        lunchContent.title = "Logged lunch yet?"
        lunchContent.body = "Let me know what you had."
        lunchContent.sound = .default
        var lunchTime = DateComponents(); lunchTime.hour = 13; lunchTime.minute = 0
        let lunchTrigger = UNCalendarNotificationTrigger(dateMatching: lunchTime, repeats: true)
        center.add(UNNotificationRequest(identifier: ID.lunch, content: lunchContent, trigger: lunchTrigger))

        // EOD summary — 9 PM daily
        let eodContent = UNMutableNotificationContent()
        eodContent.title = "Daily wrap-up"
        eodContent.body = "Let's review how today went."
        eodContent.sound = .default
        var eodTime = DateComponents(); eodTime.hour = 21; eodTime.minute = 0
        let eodTrigger = UNCalendarNotificationTrigger(dateMatching: eodTime, repeats: true)
        center.add(UNNotificationRequest(identifier: ID.eod, content: eodContent, trigger: eodTrigger))
    }

    static func scheduleWeeklyReview() {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = "Weekly review"
        content.body = "Let's see how the week went."
        content.sound = .default
        var time = DateComponents(); time.weekday = 1; time.hour = 10; time.minute = 0  // Sunday
        let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
        center.add(UNNotificationRequest(identifier: ID.weekly, content: content, trigger: trigger))
    }

    static func cancelAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UserDefaults.standard.removeObject(forKey: scheduledVersionKey)
    }
}
