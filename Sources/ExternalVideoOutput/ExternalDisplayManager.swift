import UIKit

@MainActor
final class ExternalDisplayManager {
    private unowned let output: ExternalVideoOutput
    private weak var scene: UIWindowScene?
    private(set) var externalWindow: UIWindow?
    private var renderer: MetalRenderer?
    private var appliedGeneration = -1

    init(output: ExternalVideoOutput) {
        self.output = output
    }

    func connect(to scene: UIWindowScene) {
        guard scene.session.role == .windowExternalDisplayNonInteractive else { return }
        if self.scene !== scene {
            tearDown()
            self.scene = scene
        }
        reconcile()
    }

    func disconnect(from scene: UIWindowScene?) {
        if let scene, self.scene !== scene { return }
        tearDown()
        self.scene = nil
    }

    func reconcile() {
        let state = output.state()
        if appliedGeneration != state.generation {
            tearDown()
            appliedGeneration = state.generation
        }
        guard state.requested else { return }

        // Reattach after stop/start even if UIKit never disconnected the scene.
        if scene == nil {
            scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first { $0.session.role == .windowExternalDisplayNonInteractive }
        }
        guard let scene else { return }
        if externalWindow == nil {
            let controller = ExternalOutputViewController()
            controller.onLayout = { [weak self] in self?.layoutRenderer() }
            let window = UIWindow(windowScene: scene)
            window.backgroundColor = .black
            window.rootViewController = controller
            externalWindow = window
            // Noninteractive output must not steal key status from the main UI.
            window.isHidden = false
            window.layoutIfNeeded()
            output.setConnected(true)
        }
        layoutRenderer()
    }

    func updateLayout(for scene: UIWindowScene) {
        guard self.scene === scene else { return }
        externalWindow?.setNeedsLayout()
        externalWindow?.layoutIfNeeded()
        layoutRenderer()
    }

    private func layoutRenderer() {
        guard output.state().requested,
              let window = externalWindow,
              let view = window.rootViewController?.view,
              view.bounds.width > 0, view.bounds.height > 0 else { return }
        if renderer == nil {
            renderer = MetalRenderer(view: view, output: output)
            renderer?.start()
        }
        renderer?.updateLayout(for: view)
    }

    private func tearDown() {
        renderer?.stop()
        renderer = nil
        (externalWindow?.rootViewController as? ExternalOutputViewController)?.onLayout = nil
        externalWindow?.isHidden = true
        externalWindow?.rootViewController = nil
        externalWindow = nil
        output.setConnected(false)
    }
}

@MainActor
private final class ExternalOutputViewController: UIViewController {
    var onLayout: (() -> Void)?

    override func loadView() {
        view = UIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?()
    }
}
