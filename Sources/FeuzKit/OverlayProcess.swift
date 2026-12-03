import Foundation

enum OverlayProcess {
    // ensureRunning starts the overlay if it isn't running and waits up to 3s for it to take its lock.
    // The overlay only takes the lock after connecting to the window server, so a timeout here usually
    // means it couldn't open a window (e.g. a sandboxed shell). FEUZ_NO_OVERLAY skips this for tests.
    static func ensureRunning() throws {
        if ProcessInfo.processInfo.environment["FEUZ_NO_OVERLAY"] != nil || Store.overlayRunning() {
            return
        }
        try spawn()
        for _ in 0..<60 {
            usleep(50_000)
            if Store.overlayRunning() {
                return
            }
        }
        throw FeuzError("""
        the bar was saved but the overlay did not start (log: \(Store.logURL.path)).
        If this shell is sandboxed, run feuz outside the sandbox.
        """)
    }

    // stop sends SIGTERM to the overlay and waits up to 2s for its lock to be released.
    static func stop() -> Bool {
        guard signal(SIGTERM) else { return false }
        for _ in 0..<40 where Store.overlayRunning() {
            usleep(50_000)
        }
        return !Store.overlayRunning()
    }

    // spawn launches `feuz overlay` from this same binary as a detached background process.
    // It gets its own session so closing the terminal doesn't hang it up, and its output goes to
    // overlay.log (truncated on each launch).
    private static func spawn() throws {
        guard let exe = executablePath() else { throw FeuzError("cannot locate the feuz executable") }
        try Store.ensureDir()

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        // Detach stdin and send stdout and stderr to the log.
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, Store.logURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(exe), strdup("overlay"), nil]
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, exe, &actions, &attr, argv, environ)
        guard rc == 0 else { throw FeuzError("cannot start the overlay: \(String(cString: strerror(rc)))") }
    }

    // isBundled reports whether this binary lives inside Feuz.app, even when run through the CLI symlink.
    static var isBundled: Bool {
        executablePath()?.contains(".app/Contents/MacOS/") ?? false
    }

    // signal sends sig to the running overlay. It only trusts the pid file while the overlay holds its
    // lock, so it never signals a reused pid.
    @discardableResult
    static func signal(_ sig: Int32) -> Bool {
        guard Store.overlayRunning(),
              let text = try? String(contentsOf: Store.pidURL, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return kill(pid, sig) == 0
    }

    // executablePath returns the resolved path of the running binary.
    // argv[0] isn't enough since it's just "feuz" when run from PATH.
    private static func executablePath() -> String? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }
}
