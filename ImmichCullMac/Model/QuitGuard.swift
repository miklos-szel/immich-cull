import AppKit

/// Keeps quitting from cutting off work the user believes is done: queued
/// server requests, the end-of-run Photos cleanup, and photos marked for
/// deletion but never sent.
@MainActor
final class QuitGuard {
    static let shared = QuitGuard()

    private var running: [UUID: Task<Void, Never>] = [:]
    private var closers: [UUID: @MainActor () async -> Void] = [:]
    /// Photos marked in the tools and not yet deleted. Set by the main window.
    var unsentMarks: @MainActor () -> Int = { 0 }

    var hasWork: Bool { !running.isEmpty || !closers.isEmpty }

    /// Like `Task { }`, for work that quitting must wait for.
    @discardableResult
    func run(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task { @MainActor in
            await work()
            self.running[id] = nil
        }
        running[id] = task
        return task
    }

    /// Registers what must happen before quitting while a screen is open.
    func addCloser(_ closer: @escaping @MainActor () async -> Void) -> UUID {
        let id = UUID()
        closers[id] = closer
        return id
    }

    func removeCloser(_ id: UUID) {
        closers[id] = nil
    }

    func finishWork() async {
        for closer in closers.values { await closer() }
        closers = [:]
        // Work can start more work, so look again until nothing is left.
        while let task = running.values.first { await task.value }
    }
}
