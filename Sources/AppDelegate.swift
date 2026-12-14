import AVFoundation
import UIKit
import UserNotifications

/// Smile Media Streamer for iPhone and iPad: app start-up, background work and notification taps.
/// The window and everything on it is MainViewController (SceneDelegate creates it).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Prefs.firstRunCleanup()
        // Videos keep their sound with the silent switch on and go on playing in the background. Only the category is
        // set here: playback switches the session on, so opening the app doesn't stop other apps' music.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        UNUserNotificationCenter.current().delegate = self
        Alerts.register() // must happen before launch finishes
        Downloads.shared.wake() // picks up downloads that went on while the app was closed
        WakeOnLan.startWatching()
        return true
    }

    /// A download in the background session finished while the app wasn't running.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        Downloads.shared.backgroundCompletion = completionHandler
        Downloads.shared.wake()
    }

    /// Notifications that arrive while the app is open are shown too (e.g. "Continue … on this phone?").
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    /// A tapped notification opens that video, page (📣 announcements) or the downloads in the Files app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if info["openFiles"] != nil { MainViewController.openFiles() }
        MainViewController.open(video: info["openVideo"] as? String, view: info["openView"] as? String)
        completionHandler()
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let main = MainViewController()
        window.rootViewController = main
        window.makeKeyAndVisible()
        self.window = window
        if let url = connectionOptions.urlContexts.first?.url { main.handleLink(url) }
    }

    /// svv://connect?server=… while the app is running
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url else { return }
        (window?.rootViewController as? MainViewController)?.handleLink(url)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        Alerts.schedule()
    }
}
