import Foundation

// Store owns the on-disk state shared by the CLI and the overlay.
// The CLI and overlay are separate processes, so every read-modify-write goes through `update`,
// which serializes writers with an flock on board.lock. Readers don't lock; the board is replaced
// by rename, so a reader always sees a complete file.
enum Store {
    static var dir: URL {
        if let custom = ProcessInfo.processInfo.environment["FEUZ_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/feuz", isDirectory: true)
    }

    static var boardURL: URL { dir.appendingPathComponent("board.json") }
    static var boardLockURL: URL { dir.appendingPathComponent("board.lock") }
    static var overlayLockURL: URL { dir.appendingPathComponent("overlay.lock") }
    static var pidURL: URL { dir.appendingPathComponent("overlay.pid") }
    static var logURL: URL { dir.appendingPathComponent("overlay.log") }
    static var historyURL: URL { dir.appendingPathComponent("history.jsonl") }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    static func ensureDir() throws {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw FeuzError("cannot create \(dir.path): \(error.localizedDescription)")
        }
    }

    // read returns the current board, or an empty one if the file is missing or unreadable.
    static func read() -> Board {
        guard let data = try? Data(contentsOf: boardURL) else { return Board() }
        return (try? decoder.decode(Board.self, from: data)) ?? Board()
    }

    // locked runs body while holding the board lock. The lock is released when the fd closes,
    // including when the process exits inside body.
    static func locked<T>(_ body: () throws -> T) throws -> T {
        try ensureDir()
        let fd = open(boardLockURL.path, O_RDONLY | O_CREAT, 0o644)
        guard fd >= 0 else { throw FeuzError("cannot open \(boardLockURL.path): \(errnoDescription())") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw FeuzError("cannot lock \(boardLockURL.path): \(errnoDescription())") }
        return try body()
    }

    // update applies body to the board under the lock and saves the result.
    // Unchanged boards aren't written, which keeps the overlay's directory watcher quiet.
    @discardableResult
    static func update<T>(_ body: (inout Board) throws -> T) throws -> T {
        try locked {
            var board = read()
            let original = board
            let result = try body(&board)
            if board != original {
                try write(board)
            }
            return result
        }
    }

    // write replaces the board atomically.
    // The temp file lives next to the board rather than in a system temp dir (where Foundation's
    // .atomic option stages it) so that a sandbox granting access to only this directory still works.
    private static func write(_ board: Board) throws {
        let temp = dir.appendingPathComponent(".board.\(getpid()).tmp")
        do {
            try encoder.encode(board).write(to: temp)
            guard rename(temp.path, boardURL.path) == 0 else { throw FeuzError(errnoDescription()) }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw FeuzError("cannot write \(boardURL.path): \(error)")
        }
    }

    // overlayRunning reports whether an overlay holds overlay.lock.
    // The overlay keeps an exclusive lock for its whole life, so a probe that can take the lock means
    // nobody is running. This avoids trusting a pid file that may point at a reused pid.
    static func overlayRunning() -> Bool {
        let fd = open(overlayLockURL.path, O_RDONLY | O_CREAT, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            // Got the lock, so no overlay. Closing the fd drops it again.
            return false
        }
        return errno == EWOULDBLOCK
    }
}

func errnoDescription() -> String {
    String(cString: strerror(errno))
}
