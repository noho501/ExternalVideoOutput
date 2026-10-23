import UIKit

/// Attach only to a noninteractive external-display scene configuration.
@MainActor
public final class ExternalVideoOutputSceneDelegate: UIResponder, UIWindowSceneDelegate {
    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        ExternalVideoOutput.shared.connect(to: windowScene)
    }

    public func sceneDidDisconnect(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        ExternalVideoOutput.shared.disconnect(from: windowScene)
    }

    public func windowScene(
        _ windowScene: UIWindowScene,
        didUpdate previousCoordinateSpace: UICoordinateSpace,
        interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
        traitCollection previousTraitCollection: UITraitCollection
    ) {
        ExternalVideoOutput.shared.updateLayout(for: windowScene)
    }
}
