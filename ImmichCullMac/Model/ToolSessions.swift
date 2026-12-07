import Foundation

/// One `SimilarPhotosSession` per tool, created on first use and kept for the
/// main window's lifetime. A plain cache, deliberately not `@Observable`:
/// creating a session while the view body runs must not invalidate it.
@MainActor
final class ToolSessions {
    private var sessions: [SimilarGroupingMode: SimilarPhotosSession] = [:]
    private var badPhotos: BadPhotosSession?

    func session(for mode: SimilarGroupingMode, client: ImmichClient) -> SimilarPhotosSession {
        if let session = sessions[mode] { return session }
        let session = SimilarPhotosSession(client: client)
        sessions[mode] = session
        return session
    }

    func badPhotosSession(client: ImmichClient) -> BadPhotosSession {
        if let badPhotos { return badPhotos }
        let session = BadPhotosSession(client: client)
        badPhotos = session
        return session
    }
}
