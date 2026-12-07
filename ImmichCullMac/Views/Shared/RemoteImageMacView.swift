import SwiftUI

/// Loads an authenticated Immich image and shows a placeholder while in flight.
///
/// Mirrors the iOS `RemoteImageView` invariants: a cancelled fetch (scroll or
/// dismissal) returns nil exactly like a 404, so the `Task.isCancelled` guards
/// keep it from falling through to the fallback or firing `onUnavailable` — a
/// cancelled load must not make a caller drop a healthy asset.
struct RemoteImageMacView: View {
    let url: URL
    let apiKey: String
    var contentMode: ContentMode = .fit
    /// Optional lower-res URL (e.g. `size=thumbnail`) shown immediately if
    /// already cached while `url` loads, and used as a last-resort fallback if
    /// both `url` and `fallbackURL` fail.
    var placeholderURL: URL?
    var fallbackURL: URL?
    var showSpinner = true
    var releaseOnDisappear = false
    var onUnavailable: (() -> Void)?

    @State private var image: PlatformImage?
    @State private var didFail = false

    init(url: URL, apiKey: String, contentMode: ContentMode = .fit,
         placeholderURL: URL? = nil, fallbackURL: URL? = nil, showSpinner: Bool = true,
         releaseOnDisappear: Bool = false, onUnavailable: (() -> Void)? = nil) {
        self.url = url
        self.apiKey = apiKey
        self.contentMode = contentMode
        self.placeholderURL = placeholderURL
        self.fallbackURL = fallbackURL
        self.showSpinner = showSpinner
        self.releaseOnDisappear = releaseOnDisappear
        self.onUnavailable = onUnavailable
        let initial = ImageLoader.shared.cachedImage(for: url)
            ?? placeholderURL.flatMap { ImageLoader.shared.cachedImage(for: $0) }
        _image = State(initialValue: initial)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        if didFail {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Failed to load image")
                        } else if showSpinner {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
            }
        }
        .task(id: url) { await load() }
        .onAppear {
            if image == nil {
                image = ImageLoader.shared.cachedImage(for: url)
                    ?? placeholderURL.flatMap { ImageLoader.shared.cachedImage(for: $0) }
            }
        }
        .onDisappear {
            if releaseOnDisappear {
                image = nil
            }
        }
    }

    private func load() async {
        didFail = false
        if let cached = ImageLoader.shared.cachedImage(for: url) {
            image = cached
            return
        }
        if let placeholderURL, let cached = ImageLoader.shared.cachedImage(for: placeholderURL) {
            image = cached
        } else {
            image = nil
        }

        if let loaded = await fetch(url, retries: 2) {
            image = loaded
            return
        }
        if Task.isCancelled { return }
        if let fallbackURL, let loaded = await fetch(fallbackURL, retries: 1) {
            image = loaded
            return
        }
        if Task.isCancelled { return }
        if image == nil, let placeholderURL, let loaded = await fetch(placeholderURL, retries: 1) {
            image = loaded
            return
        }
        if Task.isCancelled { return }
        if image == nil {
            didFail = true
            onUnavailable?()
        }
    }

    private func fetch(_ url: URL, retries: Int) async -> PlatformImage? {
        var attempt = 0
        while true {
            do {
                return try await ImageLoader.shared.image(at: url, apiKey: apiKey)
            } catch ImmichError.notFound {
                return nil
            } catch is CancellationError {
                guard !Task.isCancelled, attempt < retries else { return nil }
                attempt += 1
            } catch {
                guard attempt < retries, !Task.isCancelled else { return nil }
                attempt += 1
                try? await Task.sleep(for: .milliseconds(300 * attempt))
            }
        }
    }
}
