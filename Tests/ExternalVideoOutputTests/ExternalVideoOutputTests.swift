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
