import CoreImage
import CoreMedia
import UIKit

/// Scene-based, image-only external video output.
public final class ExternalVideoOutput: @unchecked Sendable {
    public static let shared = ExternalVideoOutput()

    // All cross-thread state is protected by this lock. No UIKit or GPU work
    // runs while holding it; only the newest pending frame is retained.
    private let lock = NSLock()
    private var requested = false
    private var generation = 0
    private var pendingImages: [CIImage?] = [nil, nil, nil]
    private var trackAssignments: [String: Int] = [:]
    private var mode: ExternalVideoContentMode = .aspectFit
    private var layoutMode: ExternalVideoLayout = .horizontal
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

    /// Arranges active tracks as a full-width top row plus two bottom tracks,
    /// or as three full-width rows.
    public var layout: ExternalVideoLayout {
        get {
            lock.lock()
            defer { lock.unlock() }
            return layoutMode
        }
        set {
            lock.lock()
            layoutMode = newValue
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

    /// Keeps only the latest frame for track 0; never waits for the main thread or GPU.
    public func render(_ image: CIImage) {
        render(image, track: 0)
    }

    /// Keeps the latest frame for a track. Tracks 0, 1 and 2 are supported.
    public func render(_ image: CIImage, track: Int) {
        guard (0...2).contains(track) else { return }
        lock.lock()
        guard requested else {
            lock.unlock()
            return
        }
        pendingImages[track] = image
        lock.unlock()
    }

    /// Keeps the latest frame for a named track.
    /// Supports `"0"`/`"track0"`, `"1"`/`"track1"`, `"2"`/`"track2"`,
    /// and custom names assigned to available track slots.
    public func render(_ image: CIImage, track: String) {
        lock.lock()
        guard requested else {
            lock.unlock()
            return
        }
        guard let trackIndex = resolveTrackIndex(track) else {
            lock.unlock()
            return
        }
        pendingImages[trackIndex] = image
        lock.unlock()
    }

    /// Converts a sample buffer's image buffer to CIImage and renders it to track 0.
    public func render(_ sampleBuffer: CMSampleBuffer) {
        guard isRunning else { return }
        render(sampleBuffer, track: 0)
    }

    /// Converts a sample buffer's image buffer to CIImage and renders it to an integer track.
    public func render(_ sampleBuffer: CMSampleBuffer, track: Int) {
        guard isRunning else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        render(CIImage(cvPixelBuffer: pixelBuffer), track: track)
    }

    /// Converts a sample buffer's image buffer to CIImage and renders it to a named track.
    public func render(_ sampleBuffer: CMSampleBuffer, track: String) {
        guard isRunning else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        render(CIImage(cvPixelBuffer: pixelBuffer), track: track)
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested
    }

    private func resolveTrackIndex(_ track: String) -> Int? {
        let normalized = track.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }

        switch normalized {
        case "0", "track0": return 0
        case "1", "track1": return 1
        case "2", "track2": return 2
        default:
            if let existing = trackAssignments[normalized] { return existing }
            if let available = (0...2).first(where: { !trackAssignments.values.contains($0) }) {
                trackAssignments[normalized] = available
                return available
            }
            return nil
        }
    }

    /// Drops pending frames immediately and releases the external UI on main.
    public func stop() {
        lock.lock()
        if requested {
            requested = false
            generation += 1
        }
        pendingImages = [nil, nil, nil]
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
        let image = pendingImages[0]
        pendingImages[0] = nil
        return (image, mode)
    }

    internal func takeFrames(generation expectedGeneration: Int) -> ([CIImage?], ExternalVideoContentMode, ExternalVideoLayout) {
        lock.lock()
        defer { lock.unlock() }
        guard requested, self.generation == expectedGeneration else {
            return ([nil, nil, nil], mode, layoutMode)
        }
        let images = pendingImages
        pendingImages = [nil, nil, nil]
        return (images, mode, layoutMode)
    }

    internal func isRequested(generation expectedGeneration: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return requested && generation == expectedGeneration
    }

    internal func setConnected(_ value: Bool) {
        lock.lock()
        connected = value
        if !value { pendingImages = [nil, nil, nil] }
        lock.unlock()
    }
}
