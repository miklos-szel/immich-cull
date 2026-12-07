import XCTest

/// Verifies `AdaptiveGridGeometry` layout and marquee hit-testing math.
final class AdaptiveGridGeometryTests: XCTestCase {
    func testColumnCountAndItemSizeMatchAdaptiveGridFormula() {
        // 988pt inner width, min 140pt, spacing 6pt:
        // (988 + 6) / (140 + 6) = 994 / 146 = 6.80 -> 6 columns.
        // itemSize = (988 - 5*6) / 6 = 958 / 6.
        let geo = AdaptiveGridGeometry(gridWidth: 988, minItemSize: 140, spacing: 6)
        XCTAssertEqual(geo.columnCount, 6)
        XCTAssertEqual(geo.itemSize, 958.0 / 6.0, accuracy: 0.001)
        XCTAssertEqual(CGFloat(geo.columnCount) * geo.itemSize + CGFloat(geo.columnCount - 1) * geo.spacing,
                       988, accuracy: 0.001)
    }

    func testHitIndicesCoversMultiRowMarqueeInRowMajorOrder() {
        // 3 columns of 100pt with 10pt spacing -> width = 320, stride = 110.
        let geo = AdaptiveGridGeometry(gridWidth: 320, minItemSize: 100, spacing: 10)
        XCTAssertEqual(geo.columnCount, 3)
        XCTAssertEqual(geo.itemSize, 100, accuracy: 0.001)

        // Marquee from middle of cell (0,1)=idx 1 to middle of cell (1,2)=idx 5.
        let rect = CGRect(x: 150, y: 50, width: 120, height: 120)
        XCTAssertEqual(geo.hitIndices(in: rect, itemCount: 10), [1, 2, 4, 5])
    }

    func testHitIndicesIgnoresGapBetweenCells() {
        let geo = AdaptiveGridGeometry(gridWidth: 320, minItemSize: 100, spacing: 10)
        // Strictly inside the 10pt gap between column 0 (0...100) and column 1 (110...210).
        let gapRect = CGRect(x: 102, y: 20, width: 6, height: 50)
        XCTAssertEqual(geo.hitIndices(in: gapRect, itemCount: 10), [])
    }

    func testHitIndicesHandlesZeroHeightHorizontalDrag() {
        let geo = AdaptiveGridGeometry(gridWidth: 320, minItemSize: 100, spacing: 10)
        let line = CGRect(x: 50, y: 50, width: 200, height: 0)
        XCTAssertEqual(geo.hitIndices(in: line, itemCount: 10), [0, 1, 2])
    }

    func testHitIndicesClampsToPartialLastRow() {
        let geo = AdaptiveGridGeometry(gridWidth: 320, minItemSize: 100, spacing: 10)
        // 5 items: row 0 = [0,1,2], row 1 = [3,4].
        let rect = CGRect(x: 0, y: 110, width: 320, height: 100)
        XCTAssertEqual(geo.hitIndices(in: rect, itemCount: 5), [3, 4])
    }
}
