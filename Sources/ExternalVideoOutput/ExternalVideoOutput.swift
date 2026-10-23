import CoreImage
import UIKit

/// Scene-based, image-only external video output.
public final class ExternalVideoOutput: @unchecked Sendable {
    public static let shared = ExternalVideoOutput()

    // All cross-thread state is protected by this lock. No UIKit or GPU work
    // runs while holding it; only the newest pending frame is retained.
    private let lock = NSLock()
    private var requested = false
    private var generation = 0
    private var pendingImage: CIImage?
    private var mode: ExternalVideoContentMode = .aspectFit
    private var connected = false

    @MainActor private lazy var displayManager = ExternalDisplayManager(output: self)

    private init() {}

    /// True while a dedicated external window is attached (false after stop).
    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }

    public var contentMode: ExternalVideoContentMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return mode
        }
        set {
            lock.lock()
            mode = newValue
            lock.unlock()
        }
    }

    /// Requests output. UIKit work is immediate on main, queued otherwise.
    public func start() {
        lock.lock()
        if !requested {
            requested = true
            generation += 1
        }
        lock.unlock()
        reconcileOnMain()
    }

    /// Keeps only the latest frame; never waits for the main thread or GPU.
    public func render(_ image: CIImage) {
        lock.lock()
        if requested { pendingImage = image }
        lock.unlock()
    }

    /// Drops pending frames immediately and releases the external UI on main.
    public func stop() {
        lock.lock()
        if requested {
            requested = false
            generation += 1
        }
        pendingImage = nil
        lock.unlock()
        reconcileOnMain()
    }

    @MainActor
    public func connect(to windowScene: UIWindowScene) {
        guard windowScene.session.role == .windowExternalDisplayNonInteractive else { return }
        displayManager.connect(to: windowScene)
    }

    @MainActor
    public func disconnect(from windowScene: UIWindowScene? = nil) {
        displayManager.disconnect(from: windowScene)
    }

    /// Also available to hosts that forward callbacks from their own delegate.
    @MainActor
    public func updateLayout(for windowScene: UIWindowScene) {
        displayManager.updateLayout(for: windowScene)
    }

    private func reconcileOnMain() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { displayManager.reconcile() }
        } else {
            DispatchQueue.main.async { self.displayManager.reconcile() }
        }
    }

    internal func state() -> (requested: Bool, generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (requested, generation)
    }

    internal func takeFrame(generation expectedGeneration: Int? = nil) -> (CIImage?, ExternalVideoContentMode) {
        lock.lock()
        defer { lock.unlock() }
        if let expectedGeneration, (!requested || generation != expectedGeneration) {
            return (nil, mode)
        }
        let image = pendingImage
        pendingImage = nil
        return (image, mode)
    }

    internal func isRequested(generation expectedGeneration: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested && generation == expectedGeneration
    }

    internal func setConnected(_ value: Bool) {
        lock.lock()
        connected = value
        if !value { pendingImage = nil }
        lock.unlock()
    }
}
