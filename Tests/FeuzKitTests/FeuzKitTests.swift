import XCTest
@testable import FeuzKit

final class DurationTests: XCTestCase {
    func testUnits() {
        XCTAssertEqual(parseDuration("90s"), 90)
        XCTAssertEqual(parseDuration("5m"), 300)
        XCTAssertEqual(parseDuration("1h30m"), 5400)
        XCTAssertEqual(parseDuration("1h 30m 10s"), 5410)
        XCTAssertEqual(parseDuration("1.5h"), 5400)
        XCTAssertEqual(parseDuration("2 min"), 120)
        XCTAssertEqual(parseDuration("10 Minutes"), 600)
        XCTAssertEqual(parseDuration("25"), 1500)
        XCTAssertEqual(parseDuration("0.5"), 30)
    }

    func testColons() {
        XCTAssertEqual(parseDuration("4:30"), 270)
        XCTAssertEqual(parseDuration("1:00:00"), 3600)
        XCTAssertNil(parseDuration("1:75"))
        XCTAssertNil(parseDuration("1::2"))
    }

    func testRejects() {
        for bad in ["", "abc", "0", "0m", "5ms", "1h30", "tea", "inf", "nan", "-5m", "5m tea"] {
            XCTAssertNil(parseDuration(bad), bad)
        }
    }

    func testClockTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 10)))
        XCTAssertEqual(parseDuration("@14:30", now: now, calendar: calendar), 4.5 * 3600)
        XCTAssertEqual(parseDuration("@3pm", now: now, calendar: calendar), 5 * 3600)
        XCTAssertEqual(parseDuration("@9:15am", now: now, calendar: calendar), 23.25 * 3600)
        XCTAssertEqual(parseDuration("@12am", now: now, calendar: calendar), 14 * 3600)
        XCTAssertNil(parseDuration("@25:00", now: now, calendar: calendar))
        XCTAssertNil(parseDuration("@13pm", now: now, calendar: calendar))
        XCTAssertNil(parseDuration("@3:5", now: now, calendar: calendar))
    }

    func testFormatting() {
        XCTAssertEqual(formatClock(0), "0:00")
        XCTAssertEqual(formatClock(59.2), "1:00")
        XCTAssertEqual(formatClock(299.5), "5:00")
        XCTAssertEqual(formatClock(3600), "1:00:00")
        XCTAssertEqual(formatClock(3725), "1:02:05")
        XCTAssertEqual(formatSpan(5400), "1h 30m")
        XCTAssertEqual(formatSpan(45), "45s")
    }
}

final class BoardTests: XCTestCase {
    private func board(_ names: [String]) -> Board {
        var board = Board()
        board.bars = names.enumerated().map {
            Bar(id: "id\($0.offset)", name: $0.element, color: "blue", start: Date(), duration: 60, sound: nil)
        }
        return board
    }

    func testResolve() throws {
        let b = board(["Deep work", "Tea", "Team sync", "2"])
        XCTAssertEqual(try b.index(of: "tea"), 1)
        XCTAssertEqual(try b.index(of: "DEEP"), 0)
        XCTAssertEqual(try b.index(of: "3"), 2)
        XCTAssertEqual(try b.index(of: "2"), 3, "an exact name beats a position")
        XCTAssertEqual(try b.index(of: "id2"), 2)
        XCTAssertThrowsError(try b.index(of: "te"), "ambiguous prefix")
        XCTAssertThrowsError(try b.index(of: "9"))
        XCTAssertThrowsError(try b.index(of: "nope"))
        XCTAssertThrowsError(try Board().index(of: "1"))
    }

    func testMove() {
        var b = board(["a", "b", "c", "d"])
        b.move(3, to: .top)
        XCTAssertEqual(b.bars.map(\.name), ["d", "a", "b", "c"])
        b.move(0, to: .bottom)
        XCTAssertEqual(b.bars.map(\.name), ["a", "b", "c", "d"])
        b.move(0, to: .up)
        XCTAssertEqual(b.bars.map(\.name), ["a", "b", "c", "d"])
        b.move(1, to: .down)
        XCTAssertEqual(b.bars.map(\.name), ["a", "c", "b", "d"])
        b.move(0, to: .position(3))
        XCTAssertEqual(b.bars.map(\.name), ["c", "b", "a", "d"])
        b.move(0, to: .position(99))
        XCTAssertEqual(b.bars.map(\.name), ["b", "a", "d", "c"])
    }

    func testDecodeIsTolerant() throws {
        let json = #"{"bars":[{"id":"x","name":"Tea","start":0,"duration":60}],"anchor":"sideways"}"#
        let board = try JSONDecoder().decode(Board.self, from: Data(json.utf8))
        XCTAssertEqual(board.anchor, .topRight)
        XCTAssertEqual(board.bars.first?.color, "blue")
        XCTAssertEqual(board.bars.first?.sticky, false)
    }

    func testBarProgress() {
        let start = Date(timeIntervalSince1970: 1000)
        let bar = Bar(id: "x", name: "x", color: "blue", start: start, duration: 100, sound: nil)
        XCTAssertEqual(bar.fraction(at: start), 1)
        XCTAssertEqual(bar.fraction(at: start.addingTimeInterval(25)), 0.75)
        XCTAssertEqual(bar.fraction(at: start.addingTimeInterval(500)), 0)
        XCTAssertFalse(bar.isDone(at: start.addingTimeInterval(99.9)))
        XCTAssertTrue(bar.isDone(at: start.addingTimeInterval(100)))
    }
}

final class InputTests: XCTestCase {
    func testColors() {
        XCTAssertEqual(Palette.normalize("Blue"), "blue")
        XCTAssertEqual(Palette.normalize("grey"), "gray")
        XCTAssertEqual(Palette.normalize("#ABC"), "#aabbcc")
        XCTAssertEqual(Palette.normalize("ff0000"), "#ff0000")
        XCTAssertNil(Palette.normalize("fed"))
        XCTAssertNil(Palette.normalize("chartreuse"))
        XCTAssertEqual(Palette.rgb("#ff8000").r, 1)
    }

    func testAutoPickSkipsUsedColors() {
        let first = Palette.autoPick(cursor: 0, used: ["blue"])
        XCTAssertEqual(first.color, "pink")
        let wrapped = Palette.autoPick(cursor: 99, used: [])
        XCTAssertNotEqual(wrapped.color, "gray")
    }

    func testArgs() throws {
        let args = try Args(
            ["5m", "-c", "red", "Deep", "--sticky", "work", "--sound=Hero", "--", "--top"],
            values: ["color", "sound"], flags: ["sticky", "top"], short: ["c": "color"]
        )
        XCTAssertEqual(args.positional, ["5m", "Deep", "work", "--top"])
        XCTAssertEqual(args.values, ["color": "red", "sound": "Hero"])
        XCTAssertEqual(args.flags, ["sticky"])
        XCTAssertThrowsError(try Args(["--nope"]))
        XCTAssertThrowsError(try Args(["--color"], values: ["color"]))
    }

    func testAnchorAliases() {
        XCTAssertEqual(Anchor(loose: "BR"), .bottomRight)
        XCTAssertEqual(Anchor(loose: "top center"), .top)
        XCTAssertNil(Anchor(loose: "middle"))
    }
}
