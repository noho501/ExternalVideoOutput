import CoreImage
import Dispatch
import Testing
@testable import ExternalVideoOutput

@Suite(.serialized)
struct ExternalVideoOutputTests {
    @Test @MainActor
    func repeatedStartStopAndPendingFrameLifetime() {
        let output = ExternalVideoOutput.shared
        output.stop()
        output.start()
        let generation = output.state().generation
        output.start()
        #expect(output.state().generation == generation)

        let first = CIImage(color: .red)
        let latest = CIImage(color: .blue)
        output.render(first)
        output.render(latest)
        #expect(output.takeFrame().0 === latest)
        #expect(output.takeFrame().0 == nil)

        output.render(first)
        output.stop()
        let stoppedGeneration = output.state().generation
        output.stop()
        #expect(output.state().generation == stoppedGeneration)
        #expect(output.takeFrame().0 == nil)
        #expect(!output.isConnected)
        output.render(latest)
        output.render(latest, track: 1)
        output.render(latest, track: "camera")
        #expect(output.takeFrame().0 == nil)

        output.start()
        output.render(latest)
        #expect(output.takeFrame().0 === latest)
        output.stop()
    }

    @Test @MainActor
    func obsoleteWorkerCannotConsumeRestartedSession() {
        let output = ExternalVideoOutput.shared
        output.stop()
        output.start()
        let oldGeneration = output.state().generation
        output.stop()
        #expect(!output.isRequested(generation: oldGeneration))
        output.start()
        defer { output.stop() }
        let newGeneration = output.state().generation
        let image = CIImage(color: .green)
        output.render(image)

        #expect(output.takeFrame(generation: oldGeneration).0 == nil)
        #expect(!output.isRequested(generation: oldGeneration))
        #expect(output.isRequested(generation: newGeneration))
        #expect(output.takeFrame(generation: newGeneration).0 === image)
    }

    @Test @MainActor
    func threeTrackSubmissionAndLayout() {
        let output = ExternalVideoOutput.shared
        output.stop()
        output.start()
        defer { output.stop() }

        let track0 = CIImage(color: .red)
        let track1 = CIImage(color: .green)
        let track2 = CIImage(color: .blue)
        output.layout = .vertical
        output.render(track0)
        output.render(track1, track: 1)
        output.render(track2, track: 2)
        output.render(CIImage(color: .white), track: 3)

        let generation = output.state().generation
        let result = output.takeFrames(generation: generation)
        #expect(result.0[0] === track0)
        #expect(result.0[1] === track1)
        #expect(result.0[2] === track2)
        #expect(result.1 == .aspectFit)
        #expect(result.2 == .vertical)
        #expect(output.takeFrames(generation: generation).0.allSatisfy { $0 == nil })
    }

    @Test @MainActor
    func namedTrackSubmission() {
        let output = ExternalVideoOutput.shared
        output.stop()
        output.start()
        defer { output.stop() }

        let camera = CIImage(color: .red)
        let screen = CIImage(color: .green)
        output.render(camera, track: "camera")
        output.render(screen, track: "screen")
        output.render(CIImage(color: .blue), track: "track2")

        let generation = output.state().generation
        let result = output.takeFrames(generation: generation)
        #expect(result.0[0] === camera)
        #expect(result.0[1] === screen)
        #expect(result.0[2] != nil)

        output.render(camera, track: "camera")
        #expect(output.takeFrames(generation: generation).0[0] === camera)
    }

    @Test @MainActor
    func concurrentFrameSubmissionAndLifecycle() {
        let output = ExternalVideoOutput.shared
        output.stop()
        // Exercise callers racing on capture queues without accessing UIKit.
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            if index.isMultiple(of: 11) { output.stop() }
            output.start()
            output.contentMode = index.isMultiple(of: 2) ? .aspectFit : .aspectFill
            output.render(CIImage(color: .black))
            _ = output.isConnected
        }
        output.stop()
        #expect(!output.state().requested)
        #expect(output.takeFrame().0 == nil)
        output.contentMode = .aspectFit
    }
}
