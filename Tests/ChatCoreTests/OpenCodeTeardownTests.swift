import Foundation
import Testing
@testable import ChatCore

private actor DeliveryGate {
    var started = false
    var finished = false
    var interrupted = false
    private var release: CheckedContinuation<Void, Never>?

    func deliver() async -> Bool {
        if finished { return true }
        started = true
        await withCheckedContinuation { release = $0 }
        finished = true
        return true
    }

    func resume() { release?.resume(); release = nil }

    func interrupt() {
        #expect(finished)
        interrupted = true
    }
}

@Test func openCodeStopsSteeringBeforeInterruptingTheOldSession() async {
    let steering = Steering()
    let gate = DeliveryGate()
    steering.open { _ in await gate.deliver() }
    let first = steering.steer([.text("first")])
    while !(await gate.started) { await Task.yield() }
    let cleanup = Task { await OpenCodeClient.stopTurn(steering: steering) { await gate.interrupt() } }
    // Give teardown a chance to start while the prompt POST is still in flight.
    try? await Task.sleep(for: .milliseconds(30))
    #expect(await gate.interrupted == false)
    await gate.resume()
    #expect(await first.value)
    await cleanup.value
    #expect(await gate.interrupted)
    let late = steering.steer([.text("late")])
    #expect(await late.value == false)
}

@Test func openCodeCleanupStillInterruptsAfterCancellation() async {
    let steering = Steering()
    steering.open { _ in true }
    let cleanup = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        await OpenCodeClient.stopTurn(steering: steering) {
            #expect(!Task.isCancelled)
        }
    }
    await cleanup.value
    #expect(await steering.steer([.text("late")]).value == false)
}
