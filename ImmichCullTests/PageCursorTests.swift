import XCTest

final class PageCursorTests: XCTestCase {
    func testReadsStraightThroughAListThatDoesNotChange() {
        var cursor = PageCursor(size: 10)
        XCTAssertEqual(cursor.nextPage, 1)
        cursor.finish(page: 1, serverHasMore: true)
        XCTAssertEqual(cursor.nextPage, 2)
        cursor.finish(page: 2, serverHasMore: false)
        XCTAssertNil(cursor.nextPage)
    }

    /// Whatever is removed between reads, every surviving item is read.
    func testNothingIsSkippedWhenReadItemsAreRemovedBetweenPages() {
        for removedPerPage in [1, 7, 10, 13, 25] {
            var server = Array(0..<200)
            var seen: Set<Int> = []
            var cursor = PageCursor(size: 10)
            var reads = 0
            while let page = cursor.nextPage {
                reads += 1
                guard reads < 1000 else { return XCTFail("never finishes (\(removedPerPage) per page)") }
                let start = min((page - 1) * 10, server.count)
                let end = min(start + 10, server.count)
                seen.formUnion(server[start..<end])
                cursor.finish(page: page, serverHasMore: end < server.count)
                // Removals stop at some point, as a person's do.
                guard reads < 12 else { continue }
                let removed = server.filter(seen.contains).prefix(removedPerPage)
                server.removeAll { removed.contains($0) }
                cursor.itemsRemoved(removed.count)
            }
            XCTAssertEqual(seen, Set(0..<200), "removing \(removedPerPage) per page")
        }
    }

    @MainActor
    func testGateRunsWorkOneAtATimeInOrder() async {
        let gate = SerialGate()
        var log: [String] = []
        let tasks = (0..<4).map { index in
            Task { @MainActor in
                await gate.run {
                    log.append("start\(index)")
                    await Task.yield()
                    log.append("end\(index)")
                }
            }
        }
        for task in tasks { await task.value }
        XCTAssertEqual(log, (0..<4).flatMap { ["start\($0)", "end\($0)"] })
    }
}
