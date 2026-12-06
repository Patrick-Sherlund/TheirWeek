import Foundation
import UIKit
import UserNotifications

struct CalendarAlert: Equatable {
    let family: String
    let proposal: String
    init?(payload: [AnyHashable: Any]) {
        guard let family = payload["family"] as? String, let record = payload["proposal"] as? String,
              let familyID = UUID(uuidString: family), let proposalID = UUID(uuidString: record) else { return nil }
        self.family = familyID.uuidString.lowercased()
        self.proposal = proposalID.uuidString.lowercased()
    }
}

@MainActor
final class PhoneDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var pendingAlert: CalendarAlert?
    var token: String?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        token = deviceToken.map { String(format:"%02x",$0) }.joined()
        NotificationCenter.default.post(name:.weekDeviceToken,object:token)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        Self.pendingAlert = CalendarAlert(payload:response.notification.request.content.userInfo)
        NotificationCenter.default.post(name:.weekAlert,object:nil)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        NotificationCenter.default.post(name:.weekChanged,object:nil)
        return [.banner,.sound]
    }
}
extension Notification.Name {
    static let weekDeviceToken = Notification.Name("weekDeviceToken")
    static let weekChanged = Notification.Name("weekChanged")
    static let weekAlert = Notification.Name("weekAlert")
}

extension AppStore {
    static var installation: String {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey:"installationID") { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id,forKey:"installationID")
        return id
    }
    func linkInstallationIfNeeded() async throws {
        guard let token = notificationToken, signedIn, UserDefaults.standard.bool(forKey:"alerts."+accountID) else { return }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        _ = try await rpc("register_installation",["p_installation":Self.installation,"p_token":token,"p_environment":environment,"p_enabled":true])
    }
    func unlinkInstallation() async throws {
        guard signedIn else { return }
        _ = try await rpc("unregister_installation",["p_installation":Self.installation])
    }
}
