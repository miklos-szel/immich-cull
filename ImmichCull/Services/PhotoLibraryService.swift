import Photos

/// Matches Immich assets to local photos and deletes them.
///
/// A wrong match deletes a photo the user never chose, so matching errs toward
/// missing: an asset matches either exactly (its `deviceAssetId` is this
/// library's local identifier and the filename agrees) or by filename *and* a
/// capture time that lines up. An asset with no usable capture time never
/// matches on filename alone — `IMG_0001.JPG` recurs across devices and years.
enum PhotoLibraryService {
    /// Timestamps are compared as instants, but Immich's can be off by a whole
    /// timezone offset when EXIF carried no zone. Offsets come in 15-minute
    /// steps up to ±14h, so a difference within `slack` of such a step still
    /// matches — far tighter than the old blanket ±24h window.
    private static let slack: TimeInterval = 120
    private static let offsetStep: TimeInterval = 15 * 60
    private static let maxOffset: TimeInterval = 14 * 3600

    /// True once we have (or are granted) read-write access to the photo library.
    static func ensureAccess() async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            return granted == .authorized || granted == .limited
        default:
            return false
        }
    }

    /// Local identifiers of the photos matching `assets`, for later deletion.
    ///
    /// Speed matters too: this runs before the system delete confirmation
    /// appears. The fuzzy pass fetches only the capture-date window the wanted
    /// assets span, and checks the cheap date before the per-asset I/O of
    /// `PHAssetResource.assetResources`.
    static func localIdentifiers(matching assets: [ImmichAsset]) async -> [String] {
        guard !assets.isEmpty else { return [] }

        var identifiers: [String] = []
        var remaining: [ImmichAsset] = []

        // Exact pass: photos uploaded from this device carry its identifier.
        let candidates = assets.compactMap(\.deviceAssetId)
        var exact: [String: PHAsset] = [:]
        if !candidates.isEmpty {
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: candidates, options: nil)
            fetch.enumerateObjects { phAsset, _, _ in exact[phAsset.localIdentifier] = phAsset }
        }
        for asset in assets {
            if let id = asset.deviceAssetId, let phAsset = exact[id],
               filenames(of: phAsset).contains(asset.originalFileName.lowercased()) {
                identifiers.append(id)
            } else {
                remaining.append(asset)
            }
        }

        // Fuzzy pass: filename plus capture time, for the rest that have one.
        // Pre-parse every target's capture date once and cluster into merged
        // date intervals so trashing a 2018 photo and a 2026 photo never scans
        // the entire 8-year local library (or re-parses ISO 8601 inside the loop).
        let dated: [(asset: ImmichAsset, date: Date)] = remaining.compactMap { asset in
            guard let date = captureDate(of: asset) else { return nil }
            return (asset, date)
        }
        let intervals = mergedDateWindows(for: dated.map(\.date))
        guard !intervals.isEmpty else { return identifiers }

        let sortedDates = dated.map(\.date).sorted()
        let wantedByName: [String: [Date]] = dated.reduce(into: [:]) { map, entry in
            map[entry.asset.originalFileName.lowercased(), default: []].append(entry.date)
        }
        let alreadyMatched = Set(identifiers)

        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        let subpredicates = intervals.map { window in
            NSPredicate(format: "creationDate >= %@ AND creationDate <= %@",
                        window.start as NSDate, window.end as NSDate)
        }
        options.predicate = subpredicates.count == 1
            ? subpredicates[0]
            : NSCompoundPredicate(orPredicateWithSubpredicates: subpredicates)

        PHAsset.fetchAssets(with: options).enumerateObjects { phAsset, _, _ in
            guard !alreadyMatched.contains(phAsset.localIdentifier),
                  let creation = phAsset.creationDate,
                  hasMatchingDate(creation, inSorted: sortedDates) else { return }
            for name in filenames(of: phAsset) {
                guard let candidateDates = wantedByName[name] else { continue }
                if candidateDates.contains(where: { datesMatch(creation, $0) }) {
                    identifiers.append(phAsset.localIdentifier)
                    break
                }
            }
        }
        return identifiers
    }

    /// Deletes the given local photos. The system shows a confirmation.
    /// Returns true if the user confirmed and the deletion went through.
    @discardableResult
    static func deleteAssets(localIdentifiers: [String]) async -> Bool {
        guard !localIdentifiers.isEmpty else { return false }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: localIdentifiers, options: nil)
        guard fetch.count > 0 else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(fetch)
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: Matching helpers

    private static func filenames(of phAsset: PHAsset) -> [String] {
        PHAssetResource.assetResources(for: phAsset).map { $0.originalFilename.lowercased() }
    }

    /// The instant to compare against `PHAsset.creationDate`: `fileCreatedAt`,
    /// else the wall-clock `localDateTime` (whose offset error the timezone
    /// tolerance in `datesMatch` absorbs).
    private static func captureDate(of asset: ImmichAsset) -> Date? {
        asset.createdAt ?? asset.takenAt
    }

    /// Merges `[date ± (maxOffset + slack)]` windows into sorted non-overlapping
    /// ranges so Photos fetches only around the relevant capture times.
    private static func mergedDateWindows(for dates: [Date]) -> [(start: Date, end: Date)] {
        guard !dates.isEmpty else { return [] }
        let pad = maxOffset + slack
        let sorted = dates.sorted()
        var windows: [(start: Date, end: Date)] = []
        for date in sorted {
            let start = date.addingTimeInterval(-pad)
            let end = date.addingTimeInterval(pad)
            if let last = windows.last, start <= last.end {
                windows[windows.count - 1].end = max(last.end, end)
            } else {
                windows.append((start, end))
            }
        }
        return windows
    }

    /// Binary-searches `sorted` for any target within `±(maxOffset + slack)` of
    /// `candidate`, then runs the exact timezone-step match on that narrow slice.
    private static func hasMatchingDate(_ candidate: Date, inSorted sorted: [Date]) -> Bool {
        let pad = maxOffset + slack
        let lowBound = candidate.addingTimeInterval(-pad)
        let highBound = candidate.addingTimeInterval(pad)
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < lowBound {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var idx = lo
        while idx < sorted.count && sorted[idx] <= highBound {
            if datesMatch(candidate, sorted[idx]) { return true }
            idx += 1
        }
        return false
    }

    /// Same instant, or the same instant shifted by a plausible timezone
    /// offset. A missing date on either side is *not* a match.
    static func datesMatch(_ lhs: Date?, _ rhs: Date?) -> Bool {
        guard let lhs, let rhs else { return false }
        let difference = abs(lhs.timeIntervalSince(rhs))
        guard difference <= maxOffset + slack else { return false }
        let remainder = difference.truncatingRemainder(dividingBy: offsetStep)
        return remainder <= slack || remainder >= offsetStep - slack
    }
}
