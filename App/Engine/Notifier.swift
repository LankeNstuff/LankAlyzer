import Foundation
import LankCore
import UserNotifications

/// Local notifications about unfamiliar devices.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter { .current() }

    func start() { center.delegate = self }

    /// Asks once. Later calls report the earlier answer. Calls back on the main thread.
    func askPermission(_ done: @escaping (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { done(granted) }
        }
    }

    /// Reports only a clear refusal, for example one made later in Settings.
    func ifDenied(_ done: @escaping () -> Void) {
        center.getNotificationSettings { s in
            guard s.authorizationStatus == .denied else { return }
            DispatchQueue.main.async { done() }
        }
    }

    /// Devices carrying a nickname go by that.
    func announce(_ devices: [NetDevice], on network: String) {
        guard !devices.isEmpty else { return }
        let c = UNMutableNotificationContent()
        let place = network == AppModel.unnamedNetwork ? "this network" : network
        c.title = devices.count == 1 ? "New device on \(place)" : "\(devices.count) new devices on \(place)"
        let names = devices.prefix(3).map { d in
            let name = d.nickname ?? d.displayName
            return d.ip.map { "\(name) (\($0))" } ?? name
        }
        c.body = names.joined(separator: ", ") + (devices.count > 3 ? " and \(devices.count - 3) more" : "")
        c.sound = .default
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil), withCompletionHandler: nil)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
