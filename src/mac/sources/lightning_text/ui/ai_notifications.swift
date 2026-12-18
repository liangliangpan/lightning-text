import AppKit
import UserNotifications

/// Optional and editor-owned. Never put a prompt, title, command or path on
/// the lock screen. Only an explicit change in Settings requests permission.
final class AINotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AINotifications()
    static let key = "aihub.taskNotifications"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }
    private var delivered: [String: Date] = [:]

    func configure(_ enabled: Bool, reply: @escaping AIWorkspace.Reply) {
        if !enabled {
            UserDefaults.standard.set(false, forKey: Self.key)
            delivered.removeAll()
            reply("{}", nil)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { allowed, _ in
            DispatchQueue.main.async {
                UserDefaults.standard.set(allowed, forKey: Self.key)
                if allowed { reply("{}", nil) } else { reply(nil, "AI_NOTIFICATIONS_DENIED") }
            }
        }
    }

    static func kind(_ event: AIWorkspace.Object) -> String? {
        switch event["type"] as? String {
        case "permission":
            return (event["permission"] as? AIWorkspace.Object)?["kind"] as? String == "question" ? "question" : "approval"
        case "done":
            switch event["status"] as? String {
            case "idle": return "finished"
            case "error": return "failed"
            default: return nil
            }
        case "taskAlert": return event["kind"] as? String
        default: return nil
        }
    }

    func deliver(_ kind: String, host: String, id: String) {
        let content = UNMutableNotificationContent()
        switch kind {
        case "question": content.body = T("A task needs your answer.", "有任务需要你回答。")
        case "approval": content.body = T("A task needs your approval.", "有任务正在等待授权。")
        case "failed": content.body = T("A task failed. Review its progress.", "任务失败，请查看进度。")
        case "finished": content.body = T("A task is ready to review.", "任务已完成，可以查看结果。")
        default: return
        }
        let name = "aihub.\(host).\(id)"
        let now = Date()
        delivered = delivered.filter { now.timeIntervalSince($0.value) < 2 }
        guard delivered[name + kind] == nil else { return }
        delivered[name + kind] = now
        content.title = "AI Hub"
        content.userInfo = ["host": host, "chat": id]
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.add(UNNotificationRequest(identifier: name, content: content, trigger: nil)) { _ in }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let host = info["host"] as? String, let id = info["chat"] as? String {
            DispatchQueue.main.async { AIWorkspace.shared.openNotice(host, id) }
        }
        completionHandler()
    }
}
