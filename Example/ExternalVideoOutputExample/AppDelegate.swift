import UIKit
import ExternalVideoOutput

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
            let configuration = UISceneConfiguration(
                name: "External Video", sessionRole: connectingSceneSession.role
            )
            configuration.delegateClass = ExternalVideoOutputSceneDelegate.self
            configuration.storyboard = nil
            return configuration
        }
        let configuration = UISceneConfiguration(
            name: "Main", sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = MainSceneDelegate.self
        return configuration
    }
}

@MainActor
final class MainSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard session.role == .windowApplication,
              let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = CameraViewController()
        self.window = window
        window.makeKeyAndVisible()
    }
}
