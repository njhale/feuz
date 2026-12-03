import Foundation

// HistoryEntry records one timer start, for the history panel and `feuz history`.
struct HistoryEntry: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var color: String
    var duration: TimeInterval
    var startedAt: Date
    var sound: String?

    init(_ bar: Bar) {
        id = bar.id
        name = bar.name
        color = bar.color
        duration = bar.duration
        startedAt = bar.start
        sound = bar.sound
    }

    var end: Date { startedAt.addingTimeInterval(duration) }
}

// HistoryDay is one day's starts, newest first.
struct HistoryDay: Identifiable, Equatable {
    var day: Date
    var entries: [HistoryEntry]

    var id: Date { day }
}

// History is an append-only log of every timer started, one JSON object per line in history.jsonl.
// The CLI and the app both append to it; O_APPEND keeps their lines from interleaving.
enum History {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    // record appends a start to the log. It's best effort: losing a history line isn't worth failing
    // the timer over.
    static func record(_ bar: Bar) {
        guard var line = try? encoder.encode(HistoryEntry(bar)) else { return }
        line.append(UInt8(ascii: "\n"))
        let fd = open(Store.historyURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    // read returns every recorded start, newest first. Lines that don't parse are skipped.
    static func read() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: Store.historyURL) else { return [] }
        return data.split(separator: UInt8(ascii: "\n"))
            .compactMap { try? decoder.decode(HistoryEntry.self, from: Data($0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    // days groups entries by the calendar day they started on, newest day first.
    static func days(_ entries: [HistoryEntry], calendar: Calendar = .current) -> [HistoryDay] {
        let groups = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.startedAt) }
        return groups.keys.sorted(by: >).map { day in
            HistoryDay(day: day, entries: groups[day]!.sorted { $0.startedAt > $1.startedAt })
        }
    }

    // dayTitle names a day the way the history panel shows it: Today, Yesterday, or a date.
    static func dayTitle(_ day: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return sameYear
            ? day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
            : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
    }
}
