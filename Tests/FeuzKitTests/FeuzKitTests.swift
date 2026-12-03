import AppKit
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
    }

    // Boards and history lines saved before sticky was dropped still load.
    func testDecodeIgnoresRetiredFields() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let board = try decoder.decode(Board.self, from: Data(#"{"bars":[{"id":"x","name":"Tea","start":0,"duration":60,"sticky":true}]}"#.utf8))
        XCTAssertEqual(board.bars.map(\.name), ["Tea"])
        let line = #"{"color":"blue","duration":60,"id":"x","name":"Tea","startedAt":0,"sticky":true}"#
        let entry = try decoder.decode(HistoryEntry.self, from: Data(line.utf8))
        XCTAssertEqual(entry.name, "Tea")
    }

    func testSettingsDefaults() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"opacity": 5}"#.utf8))
        XCTAssertEqual(settings.opacity, 1, "out-of-range opacity is clamped")
        XCTAssertEqual(Settings().opacity, 0.5)
        XCTAssertEqual(settings.scale, 1)
        let big = try JSONDecoder().decode(Settings.self, from: Data(#"{"scale": 9}"#.utf8))
        XCTAssertEqual(big.scale, Settings.scaleRange.upperBound, "out-of-range scale is clamped")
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

final class TimersTests: XCTestCase {
    override func setUpWithError() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("feuz-tests-\(UUID().uuidString)")
        setenv("FEUZ_HOME", dir.path, 1)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: Store.dir)
        unsetenv("FEUZ_HOME")
    }

    func testStartAndRestart() throws {
        let first = try Timers.start(name: "Tea", duration: 60, color: nil, sound: nil)
        XCTAssertFalse(first.restarted)
        try Timers.start(name: "Build", duration: 60, color: "red", sound: nil)
        XCTAssertNotEqual(Store.read().bars[0].color, Store.read().bars[1].color)

        let again = try Timers.start(name: "tea", duration: 120, color: nil, sound: "Glass", top: false)
        XCTAssertTrue(again.restarted)
        let bars = Store.read().bars
        XCTAssertEqual(bars.map(\.name), ["Tea", "Build"])
        XCTAssertEqual(bars[0].color, first.bar.color)
        XCTAssertEqual(bars[0].duration, 120)
        XCTAssertNotEqual(bars[0].id, first.bar.id)
    }

    func testDefaultSound() throws {
        XCTAssertEqual(Timers.defaultSound(), Sounds.defaultName)
        try Store.update { $0.settings.sound = "none" }
        XCTAssertNil(Timers.defaultSound())
        try Store.update { $0.settings.sound = "no-such-sound" }
        XCTAssertEqual(Timers.defaultSound(), Sounds.defaultName)
    }

    func testRestartAndClear() throws {
        let past = Date().addingTimeInterval(-120)
        try Timers.start(name: "Done", duration: 60, color: nil, sound: nil, now: past)
        try Timers.start(name: "Running", duration: 600, color: nil, sound: nil)
        XCTAssertEqual(try Timers.clear(onlyDone: true), 1)
        XCTAssertEqual(Store.read().bars.map(\.name), ["Running"])

        let running = Store.read().bars[0]
        try Timers.restart(id: running.id)
        XCTAssertNotEqual(Store.read().bars[0].id, running.id)
    }

    func testPauseAndResume() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let bar = try Timers.start(name: "Tea", duration: 100, color: nil, sound: nil, now: start).bar

        XCTAssertEqual(try Timers.pause(id: bar.id, now: start.addingTimeInterval(30)), true)
        var paused = Store.read().bars[0]
        XCTAssertEqual(paused.remaining(at: start.addingTimeInterval(500)), 70, "time stands still while paused")
        XCTAssertFalse(paused.isDone(at: start.addingTimeInterval(500)))

        XCTAssertEqual(try Timers.pause(id: bar.id, now: start.addingTimeInterval(90)), false)
        paused = Store.read().bars[0]
        XCTAssertNil(paused.pausedAt)
        XCTAssertEqual(paused.start, start.addingTimeInterval(60))
        XCTAssertEqual(paused.remaining(at: start.addingTimeInterval(90)), 70)

        XCTAssertNil(try Timers.pause(id: bar.id, now: start.addingTimeInterval(1000)), "finished bars can't pause")
    }

    func testResize() throws {
        try Timers.resize(by: 0.1)
        try Timers.resize(by: 0.1)
        XCTAssertEqual(Store.read().settings.scale, 1.2)
        for _ in 0..<20 {
            try Timers.resize(by: -0.1)
        }
        XCTAssertEqual(Store.read().settings.scale, Settings.scaleRange.lowerBound, "stops at the smallest size")
    }

    func testSilence() throws {
        let start = Date(timeIntervalSince1970: 1000)
        let bar = try Timers.start(name: "Oven", duration: 60, color: nil, sound: "Glass", now: start).bar
        try Timers.silence(id: bar.id)
        XCTAssertEqual(Store.read().bars.count, 1, "silencing doesn't dismiss")
        XCTAssertTrue(Store.read().bars[0].silenced)

        try Timers.restart(id: bar.id, now: start.addingTimeInterval(90))
        XCTAssertFalse(Store.read().bars[0].silenced, "a restarted bar rings again")
    }

    func testHistory() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try Timers.start(name: "Tea", duration: 60, color: "green", sound: nil, now: start)
        try Timers.start(name: "Build", duration: 600, color: nil, sound: "Glass", now: start.addingTimeInterval(10))
        try Timers.start(name: "Tea", duration: 120, color: nil, sound: nil, now: start.addingTimeInterval(86_400))
        try Timers.restart(id: Store.read().bars[1].id, now: start.addingTimeInterval(86_500))

        let entries = History.read()
        XCTAssertEqual(entries.map(\.name), ["Build", "Tea", "Build", "Tea"], "newest first")
        XCTAssertEqual(entries[1].duration, 120)
        XCTAssertEqual(entries.last?.color, "green")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = History.days(entries, calendar: calendar)
        XCTAssertEqual(days.map { $0.entries.count }, [2, 2])
        XCTAssertGreaterThan(days[0].day, days[1].day)
    }
}

final class BurnDownTests: XCTestCase {
    func testStages() {
        let start = Date(timeIntervalSince1970: 0)
        let bar = Bar(id: "x", name: "x", color: "blue", start: start, duration: 100, sound: nil)
        func burn(at seconds: Double) -> Double {
            BarPhase(bar: bar, now: start.addingTimeInterval(seconds)).burn
        }
        XCTAssertEqual(burn(at: 10), 0)
        XCTAssertEqual(burn(at: 27), 0.3)
        XCTAssertEqual(burn(at: 52), 0.55)
        XCTAssertEqual(burn(at: 77), 0.8)
        XCTAssertEqual(burn(at: 102), BarPhase.doneBurn)

        var paused = bar
        paused.pausedAt = start.addingTimeInterval(50.2)
        XCTAssertEqual(BarPhase(bar: paused, now: start.addingTimeInterval(80)).burn, 0.55, "paused bars hold still")
    }

    func testBurnedColorHeadsForEmber() {
        let blue = NSColor(srgbRed: 0.3, green: 0.55, blue: 1, alpha: 1)
        XCTAssertEqual(BarLook.burned(blue, 0), blue)
        XCTAssertEqual(BarLook.burned(blue, 1).hueComponent, 0.02, accuracy: 0.001)
        XCTAssertGreaterThan(BarLook.burned(blue, 0.5).hueComponent, blue.hueComponent, "blue turns through purple")
    }

    func testEveryColorVisiblyBurns() {
        for (name, _) in Palette.colors where name != "gray" {
            let (r, g, b) = Palette.rgb(name)
            let color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            var previous = color.hueComponent
            for burn in BarPhase.burns.dropFirst() {
                let hue = BarLook.burned(color, burn).hueComponent
                let step = abs(hue - previous)
                XCTAssertGreaterThan(min(step, 1 - step), 0.03, "\(name) shifts at burn \(burn)")
                previous = hue
            }
        }
    }

    func testCheckpointsAndFinalStretch() {
        let start = Date(timeIntervalSince1970: 0)
        let bar = Bar(id: "x", name: "x", color: "blue", start: start, duration: 100, sound: nil)
        XCTAssertEqual([10, 25, 60, 74, 75, 99].map { BarPhase.passed(bar, at: start.addingTimeInterval($0)) }, [0, 1, 2, 2, 3, 3])
        XCTAssertFalse(BarPhase(bar: bar, now: start.addingTimeInterval(70)).finalStretch)
        XCTAssertTrue(BarPhase(bar: bar, now: start.addingTimeInterval(80)).finalStretch)
        XCTAssertFalse(BarPhase(bar: bar, now: start.addingTimeInterval(101)).finalStretch, "finished bars are past it")
    }

    func testLabels() {
        let start = Date(timeIntervalSince1970: 0)
        let bar = Bar(id: "x", name: "x", color: "blue", start: start, duration: 400, sound: nil)
        func phase(at seconds: Double) -> BarPhase {
            BarPhase(bar: bar, now: start.addingTimeInterval(seconds))
        }
        let due = bar.end.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(BarLabels.time(bar, phase(at: 100), hovered: false), due, "shows when it goes off")
        XCTAssertEqual(BarLabels.time(bar, phase(at: 100), hovered: true), "5:00", "hovering shows what's left")
        XCTAssertEqual(BarLabels.time(bar, phase(at: 310), hovered: false), "1:30", "counts down in the last quarter")
        XCTAssertEqual(BarLabels.time(bar, phase(at: 430), hovered: false), "+0:30")

        XCTAssertEqual(BarLabels.percent(phase(at: 0)), "0%")
        XCTAssertEqual(BarLabels.percent(phase(at: 101)), "25%", "time used")
        XCTAssertEqual(BarLabels.percent(phase(at: 399)), "99%", "only 100% once finished")
    }
}

final class HistoryTests: XCTestCase {
    func testTimelineLanes() {
        let start = Date(timeIntervalSince1970: 0)
        func entry(_ name: String, at minutes: Double, for length: Double) -> HistoryEntry {
            HistoryEntry(Bar(id: name, name: name, color: "blue", start: start.addingTimeInterval(minutes * 60), duration: length * 60, sound: nil))
        }
        let lanes = DayTimeline.lanes([
            entry("a", at: 0, for: 30), entry("b", at: 10, for: 5), entry("c", at: 30, for: 10), entry("d", at: 16, for: 30), entry("e", at: 20, for: 5),
        ])
        XCTAssertEqual(lanes.map { $0.map(\.name) }, [["a", "c"], ["b", "d"], ["e"]])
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

    func testHueColors() {
        for step in 0...20 {
            let hex = Palette.hex(hue: Double(step) / 20)
            XCTAssertEqual(Palette.normalize(hex), hex)
        }
        XCTAssertEqual(Palette.hex(hue: 0), Palette.hex(hue: 1), "the slider wraps around the color wheel")
        XCTAssertNotEqual(Palette.hex(hue: 0), Palette.hex(hue: 0.5))
    }

    func testAutoPickSkipsUsedColors() {
        let first = Palette.autoPick(cursor: 0, used: ["blue"])
        XCTAssertEqual(first.color, "pink")
        let wrapped = Palette.autoPick(cursor: 99, used: [])
        XCTAssertNotEqual(wrapped.color, "gray")
    }

    func testArgs() throws {
        let args = try Args(
            ["5m", "-c", "red", "Deep", "--silent", "work", "--sound=Hero", "--", "--top"],
            values: ["color", "sound"], flags: ["silent", "top"], short: ["c": "color"]
        )
        XCTAssertEqual(args.positional, ["5m", "Deep", "work", "--top"])
        XCTAssertEqual(args.values, ["color": "red", "sound": "Hero"])
        XCTAssertEqual(args.flags, ["silent"])
        XCTAssertThrowsError(try Args(["--nope"]))
        XCTAssertThrowsError(try Args(["--color"], values: ["color"]))
    }

    func testAnchorAliases() {
        XCTAssertEqual(Anchor(loose: "BR"), .bottomRight)
        XCTAssertEqual(Anchor(loose: "top center"), .top)
        XCTAssertNil(Anchor(loose: "middle"))
    }
}
