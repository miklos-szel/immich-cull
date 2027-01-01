import Foundation

/// One session per cleanup/review tool, created on first use and kept for the
/// window/screen's lifetime so scan results and pending marks survive switching
/// between views. A plain cache, deliberately not `@Observable`: creating a
/// session while a view body runs must not invalidate it.
@MainActor
final class ToolSessions {
    private var sessions: [SimilarGroupingMode: SimilarPhotosSession] = [:]
    private var badPhotos: BadPhotosSession?
    private var bills: BillsSession?

    /// Photos marked for deletion in any tool and not yet sent.
    var unsentMarkCount: Int {
        let ids = sessions.values.flatMap(\.marked) + (badPhotos?.marked ?? []) + (bills?.marked ?? [])
        return Set(ids.map(\.id)).count
    }

    /// Tag and album writes still on their way to the server.
    func waitForPendingWrites() async {
        for session in sessions.values { await session.waitForTagging() }
        await badPhotos?.waitForTagging()
        await bills?.waitForTagging()
    }

    func session(for mode: SimilarGroupingMode, client: ImmichClient,
                 initialOrder: CullOrder = .newestFirst) -> SimilarPhotosSession {
        if let session = sessions[mode] { return session }
        let session = SimilarPhotosSession(client: client, initialSortOrder: initialOrder)
        sessions[mode] = session
        return session
    }

    func badPhotosSession(client: ImmichClient,
                          initialOrder: CullOrder = .newestFirst) -> BadPhotosSession {
        if let badPhotos { return badPhotos }
        let session = BadPhotosSession(client: client, initialSortOrder: .from(initialOrder))
        badPhotos = session
        return session
    }

    func billsSession(client: ImmichClient,
                      initialOrder: CullOrder = .newestFirst) -> BillsSession {
        if let bills { return bills }
        let session = BillsSession(client: client, initialSortOrder: .from(initialOrder))
        bills = session
        return session
    }
}
