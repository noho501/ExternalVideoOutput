import UIKit
import Metal
import CoreImage

/// Main-actor owner of the external view's layer and display-link lifecycle.
@MainActor
final class MetalRenderer {
    private let metalLayer: CAMetalLayer
    private let worker: MetalRenderWorker
    private weak var windowScene: UIWindowScene?
    private weak var linkedScreen: UIScreen?
    private var displayLink: CADisplayLink?

    init(view: UIView, output: ExternalVideoOutput) {
        let layer = CAMetalLayer()
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        metalLayer = layer
        worker = MetalRenderWorker(layer: layer, output: output)
        windowScene = view.window?.windowScene
        view.layer.addSublayer(layer)
        updateLayout(for: view)
    }

    func start() {
        guard displayLink == nil, let scene = windowScene else { return }
        let link: CADisplayLink?
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            link = scene.displayLink(target: self, selector: #selector(displayLinkFired))
        } else {
            link = scene.screen.displayLink(withTarget: self, selector: #selector(displayLinkFired))
        }
        #else
        link = scene.screen.displayLink(withTarget: self, selector: #selector(displayLinkFired))
        #endif
        // Follow the external display's native cadence; no fixed 30/60 FPS cap.
        link?.preferredFrameRateRange = .default
        link?.add(to: .main, forMode: .common)
        displayLink = link
        linkedScreen = scene.screen
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        worker.stop()
        metalLayer.removeFromSuperlayer()
    }

    @objc private func displayLinkFired() {
        // Signal only. Drawable acquisition and all Core Image/Metal work are off main.
        worker.requestFrame()
    }

    func updateLayout(for view: UIView) {
        windowScene = view.window?.windowScene
        let scale = windowScene?.traitCollection.displayScale ?? view.traitCollection.displayScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = view.bounds
        metalLayer.contentsScale = scale
        CATransaction.commit()
        // The worker alone changes drawableSize, serialized with nextDrawable().
        worker.updateDrawableSize(CGSize(
            width: view.bounds.width * scale,
            height: view.bounds.height * scale
        ))
        if displayLink != nil, linkedScreen !== windowScene?.screen {
            displayLink?.invalidate()
            displayLink = nil
            start()
        }
    }
}

/// The lock protects cancellation and the latest requested size. Metal resources
/// and drawableSize belong exclusively to queue. Main owns layer geometry and
/// attachment; the worker never accesses a UIView, UIWindow or scene.
private final class MetalRenderWorker: @unchecked Sendable {
    private struct Resources {
        let commandQueue: MTLCommandQueue
        let ciContext: CIContext
    }

    private let queue = DispatchQueue(label: "ExternalVideoOutput.render", qos: .userInteractive)
    private let signal: DispatchSourceUserDataAdd
    private let layer: CAMetalLayer
    private let output: ExternalVideoOutput
    private let generation: Int
    private let lock = NSLock()
    private var stopped = false
    private var requestedSize: CGSize = .zero
    private var resources: Resources?

    init(layer: CAMetalLayer, output: ExternalVideoOutput) {
        self.layer = layer
        self.output = output
        generation = output.state().generation
        signal = DispatchSource.makeUserDataAddSource(queue: queue)
        signal.setEventHandler { [weak self] in
            autoreleasepool { self?.drawLatestFrame() }
        }
        signal.activate()
    }

    func requestFrame() {
        // Dispatch coalesces ticks while the worker is busy instead of building
        // a FIFO of stale frames. There is no app-imposed GPU in-flight limit.
        signal.add(data: 1)
    }

    func updateDrawableSize(_ size: CGSize) {
        lock.lock()
        requestedSize = size
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        signal.cancel()
        // Never wait for nextDrawable() or GPU completion on the calling thread.
        queue.async { self.resources = nil }
    }

    private func snapshot() -> (stopped: Bool, size: CGSize) {
        lock.lock()
        defer { lock.unlock() }
        return (stopped, requestedSize)
    }

    private func takeFramesUnlessStopped() -> ([CIImage?], ExternalVideoContentMode, ExternalVideoLayout) {
        // Serialize cancellation with consumption, including HDMI reconnects
        // that do not change the output's start/stop generation.
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return ([nil, nil, nil], .aspectFit, .horizontal) }
        return output.takeFrames(generation: generation)
    }

    private func drawLatestFrame() {
        dispatchPrecondition(condition: .onQueue(queue))
        let state = snapshot()
        guard !state.stopped, state.size.width > 0, state.size.height > 0 else { return }
        let (images, mode, layout) = takeFramesUnlessStopped()
        guard images.contains(where: { $0 != nil }) else { return }

        if resources == nil {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let commandQueue = device.makeCommandQueue() else { return }
            layer.device = device
            resources = Resources(
                commandQueue: commandQueue,
                ciContext: CIContext(mtlDevice: device, options: [
                    .workingColorSpace: NSNull(),
                    .outputColorSpace: NSNull()
                ])
            )
        }
        guard let resources else { return }
        if layer.drawableSize != state.size {
            layer.drawableSize = state.size
        }
        guard let drawable = layer.nextDrawable() else { return }
        // stop/start can happen while nextDrawable() waits. Never submit that
        // obsolete session's work to its detached layer.
        guard !snapshot().stopped, output.isRequested(generation: generation) else { return }
        // A resize can race presentation; use the actual acquired texture size.
        let drawableSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let drawableRect = CGRect(origin: .zero, size: drawableSize)
        let trackRects = destinationRects(for: drawableSize, layout: layout)

        guard let commandBuffer = resources.commandQueue.makeCommandBuffer() else { return }

        let clearPass = MTLRenderPassDescriptor()
        clearPass.colorAttachments[0].texture = drawable.texture
        clearPass.colorAttachments[0].loadAction = .clear
        clearPass.colorAttachments[0].storeAction = .store
        clearPass.colorAttachments[0].clearColor = MTLClearColor(
            red: 0,
            green: 0,
            blue: 0,
            alpha: 1
        )
        guard let clearEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) else {
            return
        }
        clearEncoder.endEncoding()

        for (index, image) in images.enumerated() {
            guard let image,
                  image.extent.width > 0,
                  image.extent.height > 0 else { continue }

            let destRect = destinationRect(
                for: image.extent,
                in: trackRects[index],
                contentMode: mode
            )
            let scaleX = destRect.width / image.extent.width
            let scaleY = destRect.height / image.extent.height
            let renderImage = image.transformed(by: CGAffineTransform(
                a: scaleX,
                b: 0,
                c: 0,
                d: scaleY,
                tx: destRect.minX - image.extent.minX * scaleX,
                ty: destRect.minY - image.extent.minY * scaleY
            ))

            resources.ciContext.render(
                renderImage,
                to: drawable.texture,
                commandBuffer: commandBuffer,
                bounds: drawableRect,
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Layout helpers

    private func destinationRects(for drawableSize: CGSize, layout: ExternalVideoLayout) -> [CGRect] {
        switch layout {
        case .horizontal:
            let topHeight = drawableSize.height / 2
            let bottomHeight = drawableSize.height - topHeight
            let bottomWidth = drawableSize.width / 2
            return [
                CGRect(x: 0, y: topHeight, width: drawableSize.width, height: topHeight),
                CGRect(x: 0, y: 0, width: bottomWidth, height: bottomHeight),
                CGRect(x: bottomWidth, y: 0, width: drawableSize.width - bottomWidth, height: bottomHeight)
            ]
        case .vertical:
            let rowHeight = drawableSize.height / 3
            return [
                CGRect(x: 0, y: rowHeight * 2, width: drawableSize.width, height: drawableSize.height - rowHeight * 2),
                CGRect(x: 0, y: rowHeight, width: drawableSize.width, height: rowHeight),
                CGRect(x: 0, y: 0, width: drawableSize.width, height: rowHeight)
            ]
        }
    }

    private func destinationRect(for imageExtent: CGRect, in trackRect: CGRect, contentMode: ExternalVideoContentMode) -> CGRect {
        guard imageExtent.width > 0, imageExtent.height > 0 else { return trackRect }

        let scaleX = trackRect.width / imageExtent.width
        let scaleY = trackRect.height / imageExtent.height

        let scale: CGFloat
        switch contentMode {
        case .aspectFit:
            scale = min(scaleX, scaleY)
        case .aspectFill:
            scale = max(scaleX, scaleY)
        }

        let scaledWidth = imageExtent.width * scale
        let scaledHeight = imageExtent.height * scale
        let x = trackRect.minX + (trackRect.width - scaledWidth) / 2
        let y = trackRect.minY + (trackRect.height - scaledHeight) / 2
        return CGRect(x: x, y: y, width: scaledWidth, height: scaledHeight)
    }

}
