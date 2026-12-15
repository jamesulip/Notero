import XCTest
@testable import TranscriberStore

final class PathsTests: XCTestCase {
    func testRecordingNameIsFiledByYearAndMonth() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 8; parts.day = 30
        let date = Calendar.current.date(from: parts)!
        let id = UUID()
        let name = Paths.newRecordingName(id: id, ext: "m4a", on: date)
        XCTAssertEqual(name, "2026/08/\(id.uuidString).m4a")
    }
}

extension PathsTests {
    func testRemovalAcceptsOldAndNewNamesButNeverEscapesTheLibrary() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: scratch) }
        let root = scratch.appendingPathComponent("Recordings")
        let sibling = scratch.appendingPathComponent("Recordings-old")
        try fm.createDirectory(at: root.appendingPathComponent("2026/04"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: sibling)
        let outside = sibling.appendingPathComponent("other.m4a")
        try Data([1]).write(to: outside)
        for name in ["legacy.m4a", "2026/04/\(UUID().uuidString).mp3", "2026/04/talákayan 1.wav"] {
            let file = root.appendingPathComponent(name)
            try Data([1]).write(to: file)
            for invalid in ["", ".", "2026", "../Recordings-old/other.m4a", "alias/other.m4a",
                            "/" + name, name + "\0ignored"] {
                Paths.removeRecording(invalid, under: root)
                XCTAssertTrue(fm.fileExists(atPath: outside.path))
                XCTAssertTrue(fm.fileExists(atPath: file.path))
            }
            Paths.removeRecording(name, under: root)
            XCTAssertFalse(fm.fileExists(atPath: file.path))
        }
    }
}
