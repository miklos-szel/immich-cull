import XCTest

final class InflectedStringTests: XCTestCase {
    func testPluralMarkupIsApplied() {
        XCTAssertEqual(String(inflected: "^[\(1) item](inflect: true)"), "1 item")
        XCTAssertEqual(String(inflected: "^[\(3) item](inflect: true)"), "3 items")
    }

    func testAlbumErrorsReadAsText() {
        let message = AlbumChange(failed: ["a": "some_odd_code", "b": "some_odd_code"]).failureMessage
        XCTAssertEqual(message, "Immich refused the album change for 2 items (some_odd_code).")
    }

    /// `String(localized:)` shows the markup to the user as is.
    func testNoSourceStringLeavesTheMarkupIn() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        for folder in ["ImmichCull", "ImmichCullMac"] {
            let files = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift" else { continue }
                for (index, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where line.contains("inflect: true") && !line.contains("Text(\"") && !line.contains("Text(") && !line.contains("String(inflected:") && !line.contains("///") {
                    offenders.append("\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertEqual(offenders, [])
    }
}
