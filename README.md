# ExternalVideoOutput

Outputs only the CIImage supplied to render(_:) through Core Image and Metal in a dedicated noninteractive external UIWindowScene. Requires iOS 17+, a scene-based host, and Metal. Color processing and aspectFit/aspectFill calculations are unchanged.

## Host integration (required)

Import ExternalVideoOutput in AppDelegate and add this branch to your existing configuration callback. Preserve your existing main-scene configuration in the other branch; never assign the camera's SceneDelegate or storyboard to the external scene.

```swift
import UIKit
import ExternalVideoOutput

func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
) -> UISceneConfiguration {
    if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
        let configuration = UISceneConfiguration(
            name: "External Video",
            sessionRole: connectingSceneSession.role
        )
        configuration.delegateClass = ExternalVideoOutputSceneDelegate.self
        configuration.storyboard = nil
        return configuration
    }

    // Keep YOUR existing main-scene configuration here.
    let configuration = UISceneConfiguration(
        name: "Main",
        sessionRole: connectingSceneSession.role
    )
    configuration.delegateClass = SceneDelegate.self
    return configuration
}
```

Keep your existing UIApplicationSceneManifest. A programmatically configured host needs a scene manifest; the example uses:

```xml
<key>UIApplicationSceneManifest</key>
<dict>
    <key>UIApplicationSupportsMultipleScenes</key>
    <false/>
    <key>UISceneConfigurations</key>
    <dict/>
</dict>
```

Do not remove existing host scene configurations or storyboards for the main scene. Supporting multiple *application* windows is not required for the noninteractive external scene.

### iOS 27 SDK: register a scene accessory

On iOS 17–26, UIKit supplies the external scene through the role above. On iOS 27, the camera/player view controller must also register an accessory. start() cannot choose a host view controller on your behalf.

Add this to the host camera/player controller. The compiler guard supports the bundled Xcode 27 / Swift 6.4 toolchain while keeping older bundled Xcode SDKs buildable; the runtime availability check preserves iOS 17–26 deployment. If using a custom compiler with an older SDK, exclude this section from that target.

```swift
private var externalAccessoryRegistration: Any?

// Call after ExternalVideoOutput.shared.start(), from viewDidAppear.
private func enableExternalAccessory() {
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
        if let registration = externalAccessoryRegistration as? UISceneAccessoryRegistration {
            registration.isEnabled = true
        } else {
            let configuration = UISceneConfiguration()
            configuration.delegateClass = ExternalVideoOutputSceneDelegate.self
            let accessory = UISceneAccessory.externalNonInteractive(
                sceneConfiguration: configuration
            )
            externalAccessoryRegistration = registerSceneAccessory(accessory)
        }
    }
    #endif
}

// Call alongside stop(), for example from viewDidDisappear.
private func disableExternalAccessory() {
    #if compiler(>=6.4)
    if #available(iOS 27.0, *),
       let registration = externalAccessoryRegistration as? UISceneAccessoryRegistration {
        registration.isEnabled = false
    }
    #endif
}
```

When permanently retiring the registration, call unregisterSceneAccessory(registration) on the registering controller (inside the same compiler/availability guards) and clear the stored reference. UIKit also disconnects the accessory scene when the controller is dismissed. Keep the role branch for devices running iOS 17–26.

Apple reference: [Presenting content on a connected display](https://developer.apple.com/documentation/uikit/presenting-content-on-a-connected-display).

## Output API

```swift
ExternalVideoOutput.shared.start()
ExternalVideoOutput.shared.contentMode = .aspectFit // or .aspectFill
ExternalVideoOutput.shared.layout = .horizontal // or .vertical
// Capture queue, any thread:
ExternalVideoOutput.shared.render(ciImage)          // track 0
ExternalVideoOutput.shared.render(ciImage1, track: 1)
ExternalVideoOutput.shared.render(ciImage2, track: 2)

// String tracks are also supported:
ExternalVideoOutput.shared.render(ciImage, track: "camera")
ExternalVideoOutput.shared.render(sampleBuffer, track: "screen")
// Supported explicit names: "0"/"track0", "1"/"track1", "2"/"track2"

// CMSampleBuffer can be submitted directly:
ExternalVideoOutput.shared.render(sampleBuffer)              // track 0
ExternalVideoOutput.shared.render(sampleBuffer, track: 1)
ExternalVideoOutput.shared.render(sampleBuffer, track: "screen")
// When leaving the camera:
ExternalVideoOutput.shared.stop()
```

start()/stop() are idempotent and remain synchronous methods callable from existing code. On the main thread they apply UIKit changes immediately; calls from other threads enqueue those changes on main. stop() immediately clears the pending image. Concurrent lifecycle requests are reconciled to the newest requested state. `render(_:)` keeps at most one pending image for track 0 under a short lock, while `render(_:track:)` adds independent track 1 and track 2 slots. Track values outside 0...2 are ignored. Never waits for the main thread/GPU, and discards submissions while stopped. `contentMode`, `layout`, and `isConnected` are also synchronized.

Layout `.horizontal` draws track 0 across the top and tracks 1 and 2 across the bottom. Layout `.vertical` draws all three tracks in stacked rows. Each track uses the configured `.aspectFit` or `.aspectFill` mode independently.

isConnected means the library has attached a dedicated external window; it becomes false after stop(), and is not a physical cable detector. A scene arriving before start() is remembered. start() can rediscover an already-connected noninteractive scene after stop() without a new HDMI connection event.

For hosts using their own external scene delegate, forward these callbacks on MainActor:

```swift
ExternalVideoOutput.shared.connect(to: windowScene)
ExternalVideoOutput.shared.updateLayout(for: windowScene) // didUpdate callback
ExternalVideoOutput.shared.disconnect(from: windowScene) // sceneDidDisconnect
```

connect(to:) ignores every other scene role. disconnect(from:) ignores a different scene, so a late disconnect cannot tear down a replacement scene. disconnect() without an argument detaches the current output. No main window is modified.

There is no UIScreen notification fallback. The renderer attaches to a black root view in UIWindow(windowScene:), waits for positive bounds, and updates layer frame/drawable size from view layout and scene coordinate-space callbacks. Scale comes from the scene traits. No UIKit screenshots, view composition, navigation controls, camera controls, or sliders enter the image pipeline.

stop() releases the window, renderer, display link and pending image. Once the app relinquishes external content (or before it starts), UIKit controls what the display shows; this API cannot guarantee a black display or suppress system mirroring outside an active output session.

## Rendering and frame cadence

The main actor owns the window, view layout and display link. Its display-link callback only signals a dedicated serial render queue. Metal device/command queue/CIContext creation, drawable acquisition, image encoding and command submission run on that queue. stop() cancels future work without waiting for a blocked drawable or GPU completion; already-submitted GPU commands may finish against the detached layer.

There is no fixed 30/60 FPS cap and no application semaphore limiting GPU frames in flight. The display link targets the external scene's display with the default native frame-rate range. The existing latest-image policy remains: pending display ticks coalesce while rendering is busy, and newer input replaces unconsumed input. This prevents an ever-growing backlog of stale camera frames; it does not promise to present every submitted frame.

Actual cadence depends on the source, HDMI display/adapter, GPU load and system power/thermal policy. The lightweight display-link callback still runs on the main run loop, so unrelated main-thread stalls can delay its signals. For high refresh rates, configure the host's CADisableMinimumFrameDurationOnPhone Info.plist key as appropriate and measure on the target device. The main preview and HDMI output share the GPU.

## Example and verification

Example/ contains source files to add to an iOS app target (there is no checked-in example .xcodeproj). Set deployment target to iOS 17 and use its Info.plist. The main scene creates CameraViewController; the external scene uses the package delegate exclusively. The sample registers an accessory on iOS 27 and re-enables it on subsequent appearances.

Run these acceptance checks on physical HDMI hardware. Simulator compilation or unit tests do not prove HDMI routing or absence of mirroring.

| Scenario | Procedure | Expected while output is started |
|---|---|---|
| Hot plug | Open camera, then attach HDMI | External scene attaches; only camera CIImage appears |
| Already connected | Attach HDMI before launch/start | start attaches an existing scene, or the later scene callback attaches it |
| Reopen camera | Present/dismiss the host camera 20 times | Each appearance resumes output; no duplicate display links, windows, or timers |
| Resize/rotation | Rotate and change the external display size/resolution | Layer frame and drawable size follow scene/view bounds and display scale |
| Restart | Call stop twice, then start twice without unplugging | Resources release, then one output window/renderer is recreated |
| UI isolation | Show navigation/comment controls and move sliders on main | None of those controls appears on HDMI; the example's status/FPS label is also absent |
| Image provenance | Pause the capture callback and submit a cropped solid-color CIImage | HDMI shows only that color, regardless of main UI |
| Aspect modes | Submit a non-square image in both modes | Fit letterboxes; fill crops; existing color processing remains unchanged |
| Main UI responsiveness | While streaming high-resolution images, interact with main UI and profile using Time Profiler/Metal System Trace | nextDrawable, CIContext creation/render and command encoding execute on ExternalVideoOutput.render; compare main UI frame times against output disabled |\n| Reconnect | Unplug/replug repeatedly during capture | Old resources release and new scene receives frames |
| iOS versions | Repeat on iOS 17–26 and iOS 27 | Role-based path works on older systems; accessory registration supplies the scene on 27 |

For the image-provenance check, pause live submissions before running:

```swift
let image = CIImage(color: .red).cropped(
    to: CGRect(x: 0, y: 0, width: 1920, height: 1080)
)
ExternalVideoOutput.shared.render(image)
```

The Swift Testing suite checks latest-frame replacement, frame release on stop, idempotent lifecycle requests, restart, concurrent frame/mode/lifecycle access, and rejection of obsolete renderer generations after restart. Run tests with an iOS Simulator destination and optionally Thread Sanitizer. Tests require Xcode 16+ for Swift Testing.

## Installation

Add this repository as a Swift Package dependency and link the ExternalVideoOutput product. The package uses Swift tools 5.9 and iOS 17 minimum.

## License

MIT
