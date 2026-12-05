import Foundation

func providerResponse<Value: Sendable>(
    within timeout: Duration,
    operation: @escaping @Sendable () async throws -> Value
) async -> Value? {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    let (responses, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingOldest(1))

    // A task group would wait for an adapter that ignores cancellation.
    let request = Task {
        if let response = try? await operation(), clock.now < deadline {
            continuation.yield(response)
        }
        continuation.finish()
    }
    let timer = Task {
        do {
            try await clock.sleep(until: deadline)
            continuation.finish()
        } catch {}
    }
    defer {
        request.cancel()
        timer.cancel()
    }

    var iterator = responses.makeAsyncIterator()
    return await iterator.next()
}
