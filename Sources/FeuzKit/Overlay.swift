import AppKit
import SwiftUI

enum Metrics {
    static let barWidth: CGFloat = 300
    static let barHeight: CGFloat = 30
    static let spacing: CGFloat = 8
    // Room around the stack for shadows and the finish glow.
    static let pad: CGFloat = 20
    // Gap between the bars and the edge of the usable screen area.
    static let inset: CGFloat = 12

    static func stackHeight(_ count: Int) -> CGFloat {
        count == 0 ? 0 : CGFloat(count) * barHeight + CGFloat(count - 1) * spacing
    }
}

// OverlayModel is the state the SwiftUI views render.
// finishedAt maps bar ids to when they finished and drives the finish effect. frameInterval sets how
// often the bars redraw; nil pauses redrawing when nothing on screen is changing.
final class OverlayModel: ObservableObject {
    @Published var bars: [Bar] = []
    @Published var finishedAt: [String: Date] = [:]
    @Published var frameInterval: Double?
    @Published var top = true
}

// OverlayHostingView lets the user drag the whole stack by any bar.
// Clicks on the transparent areas around the bars fall through to the windows behind.
final class OverlayHostingView: NSHostingView<OverlayRoot> {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// OverlayController runs the `feuz overlay` process: a floating window that mirrors board.json.
// It reloads whenever the state directory changes, plays the sound when a bar finishes, removes
// finished bars after they've lingered, remembers where the user drags the stack, and exits once it
// has been idle for a while.
@MainActor
final class OverlayController {
    // How long a finished, non-sticky bar stays on screen.
    private static let linger: TimeInterval = 8
    // How long the overlay waits with no bars before exiting.
    private static let idleExit: TimeInterval = 60
    // Bars found already finished longer ago than this (e.g. the overlay wasn't running) finish silently.
    private static let soundWindow: TimeInterval = 5
    // How long the finish effect runs; see BarPhase.
    private static let effectWindow: TimeInterval = 1.2

    private let model = OverlayModel()
    private var loaded = false
    private var anchor = Anchor.topRight
    private var placement: Placement?
    private var panel: NSPanel?
    private var lockFD: Int32 = -1
    private var watcher: DispatchSourceFileSystemObject?
    private var ticker: Timer?
    private var ticks = 0
    private var emptySince: Date?
    private var hideTask: DispatchWorkItem?
    private var resizeTask: DispatchWorkItem?
    private var saveTask: DispatchWorkItem?
    private var movingPanel = false
    private var sounds: [NSSound] = []

    func run() -> Never {
        // Connect to the window server before taking the lock; the CLI treats the lock as proof the
        // overlay can actually draw.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = makePanel()
        self.panel = panel
        guard acquireLock() else {
            log("another overlay is already running")
            exit(0)
        }
        try? "\(getpid())\n".write(to: Store.pidURL, atomically: true, encoding: .utf8)
        log("overlay started (pid \(getpid()))")

        watch()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelMoved() }
        }
        reload()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer

        app.run()
        exit(0)
    }

    // makePanel builds a transparent panel that floats above normal windows (including full-screen
    // apps) on every Space and never takes focus, even while it's being dragged.
    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = OverlayHostingView(rootView: OverlayRoot(model: model))
        // We size the panel ourselves in layout(); don't let SwiftUI resize it to fit its content.
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    // acquireLock takes overlay.lock for the life of the process, making this the only overlay.
    // It retries briefly because a CLI's overlayRunning() probe may be holding a shared lock for a moment.
    private func acquireLock() -> Bool {
        do {
            try Store.ensureDir()
        } catch {
            log("\(error)")
            return false
        }
        let fd = open(Store.overlayLockURL.path, O_RDONLY | O_CREAT, 0o644)
        guard fd >= 0 else { return false }
        for _ in 0..<20 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                lockFD = fd
                return true
            }
            usleep(25_000)
        }
        close(fd)
        return false
    }

    // watch reloads the board whenever the state directory changes.
    // We watch the directory rather than board.json because writes replace the file by rename.
    private func watch() {
        let fd = open(Store.dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // reload pulls the board from disk, animates any changes to the bars, and repositions the panel
    // if the bars or their position changed.
    private func reload() {
        let board = Store.read()
        let moved = board.anchor != anchor || board.placement != placement
        anchor = board.anchor
        placement = board.placement

        let barsChanged = board.bars != model.bars
        if barsChanged {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                model.bars = board.bars
            }
            _ = refresh(Date())
        }
        guard barsChanged || moved || !loaded else { return }
        loaded = true
        layout()
        updateVisibility()
    }

    // tick runs 5 times a second to catch bars finishing and lingering bars expiring.
    private func tick() {
        ticks += 1
        if ticks % 5 == 0 {
            // Reload once a second in case the directory watcher missed an event.
            reload()
        }
        let now = Date()
        let expired = refresh(now)
        if !expired.isEmpty {
            // Remove by id so a bar restarted under the same name in the meantime survives.
            do {
                try Store.update { board in board.bars.removeAll { expired.contains($0.id) } }
            } catch {
                log("\(error)")
            }
            reload()
        }
        exitIfIdle(now)
    }

    // refresh updates the finish bookkeeping for the current bars and returns the ids that have
    // lingered long enough to remove. It:
    // - plays the sound the first time it sees a bar finished
    // - clears finish state for bars that were restarted
    // - drops state for bars that are gone
    // - picks how often the bars need to redraw
    private func refresh(_ now: Date) -> Set<String> {
        var finished = model.finishedAt
        var expired = Set<String>()
        for bar in model.bars {
            guard bar.isDone(at: now) else {
                finished[bar.id] = nil
                continue
            }
            if finished[bar.id] == nil {
                // Newly finished. Anchor the effect at the real end time so it isn't late by a tick.
                finished[bar.id] = bar.end
                if now.timeIntervalSince(bar.end) < Self.soundWindow {
                    play(bar.sound)
                }
            }
            if !bar.sticky, now.timeIntervalSince(bar.end) >= Self.linger {
                expired.insert(bar.id)
            }
        }
        let ids = Set(model.bars.map(\.id))
        finished = finished.filter { ids.contains($0.key) }
        if finished != model.finishedAt {
            model.finishedAt = finished
        }
        let interval = frameInterval(now)
        if interval != model.frameInterval {
            model.frameInterval = interval
        }
        return expired
    }

    // frameInterval returns how often the bars need redrawing, or nil when nothing is changing.
    // Finish effects get 30fps. Otherwise we redraw often enough for the fastest bar to move about half
    // a Retina pixel per frame, so long timers redraw a few times a second rather than 30.
    private func frameInterval(_ now: Date) -> Double? {
        if model.bars.contains(where: { $0.isDone(at: now) && now.timeIntervalSince($0.end) < Self.effectWindow }) {
            return 1.0 / 30
        }
        let speeds = model.bars.filter { !$0.isDone(at: now) }.map { Double(Metrics.barWidth) * 2 / $0.duration }
        guard let fastest = speeds.max() else { return nil }
        return min(0.25, max(1.0 / 30, 0.5 / fastest))
    }

    // play plays a system sound by name or a sound file by absolute path.
    // Named sounds are shared instances, so we copy them to let several bars finish at once.
    // Players are retained until they finish.
    private func play(_ sound: String?) {
        guard let sound else { return }
        let player = sound.hasPrefix("/")
            ? NSSound(contentsOf: URL(fileURLWithPath: sound), byReference: true)
            : NSSound(named: NSSound.Name(sound))?.copy() as? NSSound
        guard let player else {
            log("cannot play sound \(sound)")
            return
        }
        sounds.removeAll { !$0.isPlaying }
        sounds.append(player)
        player.play()
    }

    // layout sizes the panel to fit the stack and pins it to the dragged spot or the anchored corner.
    // Growing happens right away so new bars have room to animate in. Shrinking waits for the removal
    // animation, keeping the pinned edge in place meanwhile so the remaining bars don't jump.
    private func layout() {
        guard let panel else { return }
        let size = NSSize(
            width: Metrics.barWidth + 2 * Metrics.pad,
            height: max(Metrics.barHeight, Metrics.stackHeight(model.bars.count)) + 2 * Metrics.pad
        )
        let (origin, growsDown) = origin(for: size)
        if growsDown != model.top {
            model.top = growsDown
        }
        let target = NSRect(origin: origin, size: size)

        resizeTask?.cancel()
        resizeTask = nil
        let current = panel.frame
        guard panel.isVisible, target.height < current.height else {
            setPanelFrame(target)
            return
        }
        let interim = NSRect(
            x: target.minX, y: growsDown ? target.maxY - current.height : target.minY,
            width: target.width, height: current.height
        )
        setPanelFrame(interim)
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.setPanelFrame(target) }
        }
        resizeTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: task)
    }

    // origin returns where a panel of the given size goes and whether the stack grows downward.
    // A dragged placement wins as long as it's still on a connected screen; otherwise the bars sit in
    // the anchored corner of the primary screen's usable area.
    private func origin(for size: NSSize) -> (NSPoint, Bool) {
        if let placement, NSScreen.screens.contains(where: {
            $0.frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: placement.x, y: placement.y))
        }) {
            let x = placement.x - Metrics.pad
            return placement.growsDown
                ? (NSPoint(x: x, y: placement.y + Metrics.pad - size.height), true)
                : (NSPoint(x: x, y: placement.y - Metrics.pad), false)
        }
        guard let screen = NSScreen.screens.first else { return (.zero, true) }
        let visible = screen.visibleFrame
        let barX: CGFloat
        switch anchor.column {
        case .leading: barX = visible.minX + Metrics.inset
        case .center: barX = visible.midX - Metrics.barWidth / 2
        case .trailing: barX = visible.maxX - Metrics.inset - Metrics.barWidth
        }
        let x = barX - Metrics.pad
        return anchor.isTop
            ? (NSPoint(x: x, y: visible.maxY - Metrics.inset + Metrics.pad - size.height), true)
            : (NSPoint(x: x, y: visible.minY + Metrics.inset - Metrics.pad), false)
    }

    // setPanelFrame moves the panel without it counting as a user drag.
    private func setPanelFrame(_ frame: NSRect) {
        movingPanel = true
        panel?.setFrame(frame, display: true)
        movingPanel = false
    }

    // panelMoved saves the stack's position shortly after the user stops dragging it.
    private func panelMoved() {
        guard !movingPanel else { return }
        saveTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.savePlacement() }
        }
        saveTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
    }

    // savePlacement records where the user dropped the stack.
    // A stack dropped in the top half of its screen grows down from its top edge, and one in the bottom
    // half grows up from its bottom edge, so new bars stay on screen. The saved board triggers a reload,
    // which re-lays out the panel for the new growth direction.
    private func savePlacement() {
        guard let panel else { return }
        let frame = panel.frame
        let screenMid = (panel.screen ?? NSScreen.screens.first)?.visibleFrame.midY ?? frame.midY
        let stackHeight = Metrics.stackHeight(model.bars.count)
        // The panel can still be tall from a pending shrink, so measure from the pinned edge.
        let stackTop = model.top ? frame.maxY - Metrics.pad : frame.minY + Metrics.pad + stackHeight
        let growsDown = stackTop - stackHeight / 2 >= screenMid
        let placement = Placement(
            x: frame.minX + Metrics.pad, y: growsDown ? stackTop : stackTop - stackHeight, growsDown: growsDown
        )
        do {
            try Store.update { board in board.placement = placement }
        } catch {
            log("\(error)")
        }
    }

    // updateVisibility shows the panel when there are bars and hides it once the last one is gone.
    // Hiding waits for the removal animation to finish.
    private func updateVisibility() {
        guard let panel else { return }
        hideTask?.cancel()
        hideTask = nil
        guard model.bars.isEmpty else {
            panel.orderFrontRegardless()
            return
        }
        guard panel.isVisible else { return }
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.bars.isEmpty else { return }
                self.panel?.orderOut(nil)
            }
        }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: task)
    }

    // exitIfIdle exits the overlay after it has had no bars for idleExit.
    private func exitIfIdle(_ now: Date) {
        guard model.bars.isEmpty else {
            emptySince = nil
            return
        }
        guard let since = emptySince else {
            emptySince = now
            return
        }
        guard now.timeIntervalSince(since) >= Self.idleExit else { return }
        // Check and give up the overlay lock while holding the board lock. A concurrent `feuz start`
        // either saved its bar before we looked (and we stay) or finds no overlay and spawns a new one.
        try? Store.locked {
            if Store.read().bars.isEmpty {
                close(lockFD)
                log("idle, exiting")
                exit(0)
            }
        }
        // A bar arrived just now; the next reload picks it up.
        emptySince = nil
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("\(Date().formatted(.iso8601)) \(message)\n".utf8))
    }
}
