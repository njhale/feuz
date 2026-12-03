import Foundation

// Timers holds the board changes shared by the CLI and the app: the overlay's buttons and hot keys,
// the menu bar, and the New Timer panel.
// Changes to an existing bar take its id rather than its name, since the app acts on the exact bar
// it showed even if names changed in the meantime.
enum Timers {
    // start adds a bar, or restarts the bar with the same name in place, and reports which happened.
    // A restart keeps the original name's casing and its color unless one was given.
    // A nil color picks the next unused palette color.
    // The start goes in the history before the board is saved, so an overlay woken by the save finds it
    // there.
    @discardableResult
    static func start(
        name: String, duration: TimeInterval, color: String?, sound: String?,
        top: Bool = false, now: Date = Date()
    ) throws -> (bar: Bar, restarted: Bool) {
        try Store.update { board -> (Bar, Bool) in
            var bar = Bar(id: newID(), name: name, color: color ?? "", start: now, duration: duration, sound: sound)
            if let i = board.bars.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                // A bar by this name already exists, restart it in place.
                bar.name = board.bars[i].name
                if color == nil { bar.color = board.bars[i].color }
                board.bars[i] = bar
                if top { board.move(i, to: .top) }
                History.record(bar)
                return (bar, true)
            }
            if color == nil {
                let pick = Palette.autoPick(cursor: board.colorCursor, used: Set(board.bars.map(\.color)))
                bar.color = pick.color
                board.colorCursor = pick.cursor
            }
            if top {
                board.bars.insert(bar, at: 0)
            } else {
                board.bars.append(bar)
            }
            History.record(bar)
            return (bar, false)
        }
    }

    // restart starts the bar with this id over from full, under a new id so the overlay treats it as
    // a fresh bar. It also unpauses it. Like start, it records the history before saving.
    static func restart(id: String, now: Date = Date()) throws {
        try Store.update { board in
            guard let i = board.bars.firstIndex(where: { $0.id == id }) else { return }
            board.bars[i].id = newID()
            board.bars[i].start = now
            board.bars[i].pausedAt = nil
            board.bars[i].silenced = false
            History.record(board.bars[i])
        }
    }

    // pause pauses or resumes the bar with this id; a nil pause flips it. Finished bars can't be paused.
    // It returns whether the bar ends up paused, or nil if there was nothing to do.
    @discardableResult
    static func pause(id: String, _ pause: Bool? = nil, now: Date = Date()) throws -> Bool? {
        try Store.update { board -> Bool? in
            guard let i = board.bars.firstIndex(where: { $0.id == id }), !board.bars[i].isDone(at: now) else {
                return nil
            }
            let bar = board.bars[i]
            let paused = pause ?? !bar.isPaused
            if paused, !bar.isPaused {
                board.bars[i].pausedAt = now
            } else if !paused, let pausedAt = bar.pausedAt {
                // Push the start forward by the time spent paused so the bar picks up where it left off.
                board.bars[i].start = bar.start.addingTimeInterval(now.timeIntervalSince(pausedAt))
                board.bars[i].pausedAt = nil
            }
            return paused
        }
    }

    // silence stops a finished bar ringing. It stays on screen until it's removed.
    static func silence(id: String) throws {
        try Store.update { board in
            guard let i = board.bars.firstIndex(where: { $0.id == id }) else { return }
            board.bars[i].silenced = true
        }
    }

    // resize grows or shrinks every bar by step, within Settings.scaleRange. Rounding keeps repeated
    // steps from drifting off the tenths.
    static func resize(by step: Double) throws {
        try Store.update { board in
            let scale = ((board.settings.scale + step) * 10).rounded() / 10
            board.settings.scale = min(Settings.scaleRange.upperBound, max(Settings.scaleRange.lowerBound, scale))
        }
    }

    static func remove(id: String) throws {
        try Store.update { board in board.bars.removeAll { $0.id == id } }
    }

    static func move(id: String, to destination: Destination) throws {
        try Store.update { board in
            guard let i = board.bars.firstIndex(where: { $0.id == id }) else { return }
            board.move(i, to: destination)
        }
    }

    // clear removes every bar, or only the finished ones, and returns how many it removed.
    @discardableResult
    static func clear(onlyDone: Bool, now: Date = Date()) throws -> Int {
        try Store.update { board -> Int in
            let before = board.bars.count
            board.bars.removeAll { !onlyDone || $0.isDone(at: now) }
            return before - board.bars.count
        }
    }

    // defaultSound returns what a bar started without --sound should play.
    // A configured sound that no longer resolves falls back to the built-in default.
    static func defaultSound() -> String? {
        do {
            return try Sounds.resolve(Store.read().settings.sound)
        } catch {
            return Sounds.defaultName
        }
    }

    static func newID() -> String {
        String(UUID().uuidString.prefix(8)).lowercased()
    }
}
