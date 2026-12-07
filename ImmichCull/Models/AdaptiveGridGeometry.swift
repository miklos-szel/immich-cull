import CoreGraphics

/// Pure layout math for a uniform square `LazyVGrid` using
/// `GridItem(.adaptive(minimum:), spacing:)`.
///
/// Used by `LibraryGridView` for O(k) marquee hit-testing without mounting a
/// `GeometryReader` and `PreferenceKey` inside every cell (which became O(N²)
/// on macOS scroll ticks once hundreds of cells were materialized).
struct AdaptiveGridGeometry: Sendable, Equatable {
    let gridWidth: CGFloat
    let minItemSize: CGFloat
    let spacing: CGFloat

    var columnCount: Int {
        guard gridWidth > 0, minItemSize > 0 else { return 1 }
        return max(1, Int(floor((gridWidth + spacing) / (minItemSize + spacing))))
    }

    var itemSize: CGFloat {
        let cols = CGFloat(columnCount)
        return max(1, (gridWidth - (cols - 1) * spacing) / cols)
    }

    var stride: CGFloat { itemSize + spacing }

    /// Frame of the cell at `index` in the grid's local coordinate space
    /// (origin at the top-left of cell 0).
    func frame(for index: Int) -> CGRect {
        let cols = columnCount
        let row = index / cols
        let col = index % cols
        return CGRect(
            x: CGFloat(col) * stride,
            y: CGFloat(row) * stride,
            width: itemSize,
            height: itemSize
        )
    }

    /// Indices in `0..<itemCount` (in row-major order) whose cell intersects
    /// `rect` (in the grid's local coordinate space).
    func hitIndices(in rect: CGRect, itemCount: Int) -> [Int] {
        guard itemCount > 0, gridWidth > 0, !rect.isNull else { return [] }
        // A perfectly horizontal or vertical drag produces a 0-height or
        // 0-width CGRect whose `intersects` is always false; give it hairline
        // thickness so straight drags still select every cell they cross.
        let query = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: max(rect.width, 0.5),
            height: max(rect.height, 0.5)
        )
        let cols = columnCount
        let totalRows = (itemCount + cols - 1) / cols
        let step = stride
        guard step > 0 else { return [] }

        let minCol = max(0, Int(floor(query.minX / step)))
        let maxCol = min(cols - 1, Int(floor(query.maxX / step)))
        let minRow = max(0, Int(floor(query.minY / step)))
        let maxRow = min(totalRows - 1, Int(floor(query.maxY / step)))
        guard minCol <= maxCol, minRow <= maxRow else { return [] }

        var hits: [Int] = []
        for row in minRow...maxRow {
            for col in minCol...maxCol {
                let idx = row * cols + col
                guard idx < itemCount else { break }
                if frame(for: idx).intersects(query) {
                    hits.append(idx)
                }
            }
        }
        return hits
    }
}
