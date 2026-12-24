import Foundation

/// Runs async work one piece at a time, in the order it was asked for.
@MainActor
final class SerialGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ work: @MainActor () async throws -> T) async rethrows -> T {
        if isBusy {
            // The finishing holder hands the gate over, so it stays busy.
            await withCheckedContinuation { waiters.append($0) }
        } else {
            isBusy = true
        }
        defer {
            if waiters.isEmpty {
                isBusy = false
            } else {
                waiters.removeFirst().resume()
            }
        }
        return try await work()
    }
}
