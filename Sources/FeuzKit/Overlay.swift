import AppKit
import Carbon.HIToolbox
import SwiftUI

enum Metrics {
    static let barWidth: CGFloat = 300
    static let barHeight: CGFloat = 30
    static let spacing: CGFloat = 8
    // Room around the stack for shadows, ripples, and the finish glow. It's sized for the largest bars
    // rather than scaled, so the burst's glow never clips at the panel's sides.
    static let pad: CGFloat = 56
    // Gap between the bars and the edge of the usable screen area.
    static let inset: CGFloat = 12
    // Gap between the bars and the history, and the history's height limits.
    static let historyGap: CGFloat = 12
    static let historyHeight: ClosedRange<CGFloat> = 180...460

    static func barSize(scale: CGFloat) -> CGSize {
        CGSize(width: barWidth * scale, height: barHeight * scale)
    }

    static func stackHeight(_ count: Int, scale: CGFloat = 1) -> CGFloat {
        count == 0 ? 0 : (CGFloat(count) * barHeight + CGFloat(count - 1) * spacing) * scale
    }
}

// OverlayModel is the state the SwiftUI views render.
// finishedAt maps bar ids to when they finished; the controller times rings from it, and a change
// redraws the labels the moment a bar finishes. hovered is the bar under the mouse. scale sizes the
// bars. targets is where the views say each bar and button is; it isn't published since only clicks
// read it.
final class OverlayModel: ObservableObject {
    @Published var bars: [Bar] = []
    @Published var finishedAt: [String: Date] = [:]
    @Published var top = true
    @Published var hovered: String?
    @Published var opacity = Settings.defaultOpacity
    @Published var scale: CGFloat = 1
    @Published var historyOpen = false
    @Published var history: [HistoryDay] = []
    @Published var historyHeight = Metrics.historyHeight.upperBound
    var targets: [String: CGRect] = [:]
}

// OverlayHostingView reports where the mouse is and lets the user drag the whole stack by any bar.
// A click on a hover button goes to onClick instead of starting a drag.
// Clicks on the transparent areas around the bars fall through to the windows behind.
final class OverlayHostingView: NSHostingView<OverlayRoot> {
    // Gets the mouse position in OverlayRoot's coordinates, or nil when it leaves.
    var onHover: ((CGPoint?) -> Void)?
    // Gets a click's position and returns true if it hit a button.
    var onClick: ((CGPoint) -> Bool)?

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // activeAlways, since feuz is never the active app.
        if hoverArea.map({ !trackingAreas.contains($0) }) ?? true {
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil
            )
            addTrackingArea(area)
            hoverArea = area
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(point(event.locationInWindow))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onHover?(point(event.locationInWindow))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        if onClick?(point(event.locationInWindow)) == true {
            return
        }
        window?.performDrag(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // point converts a window location to OverlayRoot's top-left-origin coordinates.
    func point(_ windowLocation: NSPoint) -> CGPoint {
        let local = convert(windowLocation, from: nil)
        return isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
    }
}

// AppDelegate reopens the New Timer panel when Feuz.app is launched again while it's running
// (from Finder or Spotlight).
final class AppDelegate: NSObject, NSApplicationDelegate {
    var reopen: () -> Void = {}

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopen()
        return false
    }
}

// OverlayController runs the `feuz overlay` process: a floating window that mirrors board.json, with
// the history alongside when it's open, plus the menu bar item, the New Timer panel, and the global
// shortcuts.
// It reloads whenever the state directory changes, rings finished bars until they're dismissed, and
// remembers where the user drags the stack.
// A persistent overlay (the installed app) stays in the menu bar; otherwise it exits once it has
// been idle for a while.
@MainActor
final class OverlayController {
    // How long the overlay waits with no bars before exiting.
    private static let idleExit: TimeInterval = 60
    // How long after the mouse last moved over a bar Space, +, and - still act on it.
    private static let keyWindow: TimeInterval = 8
    // The gap between repeated checkpoint chimes.
    private static let chimeGap: TimeInterval = 0.2

    private let model = OverlayModel()
    private var loaded = false
    private var anchor = Anchor.topRight
    private var placement: Placement?
    private var panel: NSPanel?
    private var host: OverlayHostingView?
    private var lockFD: Int32 = -1
    private var watcher: DispatchSourceFileSystemObject?
    private var ticker: Timer?
    private var ticks = 0
    // Whether the last tick had bars or the history to look after.
    private var busy = false
    private var emptySince: Date?
    private var hideTask: DispatchWorkItem?
    private var resizeTask: DispatchWorkItem?
    private var saveTask: DispatchWorkItem?
    private var movingPanel = false
    private let sounds = SoundPlayer.shared
    private var settings = Settings()
    private let persistent: Bool
    private let interactive: Bool
    private let appDelegate = AppDelegate()
    private let newTimer = NewTimerWindow()
    private var menuBar: MenuBarController?
    private var hotKey: HotKey?
    private var spaceKey: HotKey?
    private var sizeKeys: [HotKey] = []
    private var lastMouse = NSPoint.zero
    private var lastMouseMove = Date.distantPast
    private var historyKey: HotKey?
    // For each finished bar, how many rings have sounded.
    private var rings: [String: Int] = [:]
    // For each running bar, how many checkpoints have chimed.
    private var checkpoints: [String: Int] = [:]
    private var signalSource: DispatchSourceSignal?

    // persistent keeps the process alive with no bars. interactive means the user launched the app
    // directly, so a second launch should bring up the New Timer panel in the running one.
    init(persistent: Bool, interactive: Bool) {
        self.persistent = persistent
        self.interactive = interactive
    }

    func run() -> Never {
        // Connect to the window server before taking the lock; the CLI treats the lock as proof the
        // overlay can actually draw.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let panel = makePanel()
        self.panel = panel
        guard acquireLock() else {
            if interactive {
                // Already running (perhaps started by the CLI); have it open the New Timer panel.
                OverlayProcess.signal(SIGUSR1)
            }
            log("another overlay is already running")
            exit(0)
        }
        // Write the pid in place: an atomic write stages the file outside the state directory, which a
        // narrow sandbox may refuse (see Store.write). Readers only trust it while we hold the lock anyway.
        do {
            try "\(getpid())\n".write(to: Store.pidURL, atomically: false, encoding: .utf8)
        } catch {
            log("cannot write \(Store.pidURL.path): \(error)")
        }
        log("overlay started (pid \(getpid()), \(persistent ? "persistent" : "exits when idle"))")

        appDelegate.reopen = { [weak self] in self?.newTimer.show() }
        app.delegate = appDelegate
        menuBar = MenuBarController(
            newTimer: { [weak self] in self?.newTimer.show() },
            toggleHistory: { [weak self] in self?.toggleHistory() }
        )
        hotKey = HotKey(keyCode: HotKey.newTimer.keyCode, modifiers: HotKey.newTimer.modifiers) { [weak self] in
            self?.newTimer.show()
        }
        historyKey = HotKey(keyCode: HotKey.history.keyCode, modifiers: HotKey.history.modifiers) { [weak self] in
            self?.toggleHistory()
        }
        listenForShowSignal()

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
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        if interactive && model.bars.isEmpty {
            // Launched by hand with nothing running: the user probably wants to start a timer.
            newTimer.show()
        }

        app.run()
        exit(0)
    }

    // listenForShowSignal opens the New Timer panel on SIGUSR1, which a second launch of the app sends.
    private func listenForShowSignal() {
        // Ignore the default action (terminate) so the dispatch source gets the signal instead.
        Darwin.signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.newTimer.show() }
        }
        source.resume()
        signalSource = source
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
        panel.acceptsMouseMovedEvents = true
        let host = OverlayHostingView(rootView: OverlayRoot(model: model))
        // We size the panel ourselves in layout(); don't let SwiftUI resize it to fit its content.
        host.sizingOptions = []
        host.onHover = { [weak self] point in
            self?.lastMouseMove = Date()
            self?.hover(at: point)
        }
        host.onClick = { [weak self] point in self?.click(at: point) ?? false }
        panel.contentView = host
        self.host = host
        return panel
    }

    // hover marks the bar under point, if any, and arms the keys that act on it.
    private func hover(at point: CGPoint?) {
        let id = point.flatMap { point in
            model.bars.first { model.targets["bar:\($0.id)"]?.contains(point) == true }?.id
        }
        if id != model.hovered {
            model.hovered = id
        }
        armKeys(Date())
    }

    // trackHover re-checks the hovered bar from the mouse's screen position. Tracking-area events
    // can be missed, and bars move under a still mouse as others come and go.
    private func trackHover(_ now: Date) {
        let mouse = NSEvent.mouseLocation
        if mouse != lastMouse {
            lastMouse = mouse
            lastMouseMove = now
        }
        guard let panel, let host, panel.isVisible, panel.frame.contains(mouse) else {
            hover(at: nil)
            return
        }
        hover(at: host.point(panel.convertPoint(fromScreen: mouse)))
    }

    // armKeys holds global shortcuts only while the mouse is over a bar and has moved in the last few
    // seconds, so a mouse left resting on the stack doesn't swallow typing:
    // - Space pauses or resumes a running bar
    // - + and - (on the main keys or the keypad) resize every bar
    // A Carbon hot key needs no Accessibility permission, unlike watching all key presses.
    private func armKeys(_ now: Date) {
        let bar = model.hovered.flatMap { id in model.bars.first { $0.id == id } }
        let active = bar != nil && now.timeIntervalSince(lastMouseMove) < Self.keyWindow
        let pausable = active && bar.map { !$0.isDone(at: now) } == true
        if pausable, spaceKey == nil {
            spaceKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: 0) { [weak self] in self?.togglePauseHovered() }
        } else if !pausable, let key = spaceKey {
            key.unregister()
            spaceKey = nil
        }
        if active, sizeKeys.isEmpty {
            let step = Settings.scaleStep
            let keys: [(Int, Int, Double)] = [
                (kVK_ANSI_Equal, 0, step), (kVK_ANSI_Equal, shiftKey, step), (kVK_ANSI_KeypadPlus, 0, step),
                (kVK_ANSI_Minus, 0, -step), (kVK_ANSI_KeypadMinus, 0, -step),
            ]
            sizeKeys = keys.compactMap { key, modifiers, step in
                HotKey(keyCode: UInt32(key), modifiers: UInt32(modifiers)) { [weak self] in self?.resize(by: step) }
            }
        } else if !active, !sizeKeys.isEmpty {
            sizeKeys.forEach { $0.unregister() }
            sizeKeys = []
        }
    }

    private func resize(by step: Double) {
        // Like Space, resizing counts as activity so the keys stay armed for the next press.
        lastMouseMove = Date()
        perform { try Timers.resize(by: step) }
    }

    private func togglePauseHovered() {
        guard let id = model.hovered else { return }
        // Pressing Space counts as activity, so it can resume what it just paused.
        lastMouseMove = Date()
        perform { try Timers.pause(id: id) }
    }

    // click runs the button under point and reports whether there was one. Targets are keyed
    // "<action>:<id>", where the id is a bar's, a history entry's for "again", or "history" for the
    // history's close button. A click anywhere else on a ringing bar silences it; only its Done button
    // dismisses it.
    private func click(at point: CGPoint) -> Bool {
        let rows = model.targets["history-rows"]
        let hit = model.targets.first { key, frame in
            guard frame.contains(point), key.contains(":"), !key.hasPrefix("bar:") else { return false }
            // History rows scrolled out of view still report frames, even under the header's close
            // button, so only count ones inside the scrolling area.
            return !key.hasPrefix("again:") || rows?.contains(point) == true
        }?.key
        let key = hit ?? model.bars.first {
            $0.isDone(at: Date()) && !$0.silenced && model.targets["bar:\($0.id)"]?.contains(point) == true
        }.map { "silence:\($0.id)" }
        guard let key, let colon = key.firstIndex(of: ":") else { return false }
        let id = String(key[key.index(after: colon)...])
        switch key[..<colon] {
        case "restart": perform { try Timers.restart(id: id) }
        case "pause": perform { try Timers.pause(id: id) }
        case "remove", "done": perform { try Timers.remove(id: id) }
        case "silence": perform { try Timers.silence(id: id) }
        case "again": startAgain(id)
        case "close": toggleHistory()
        default: return false
        }
        return true
    }

    // toggleHistory opens or closes the history beside the bars.
    private func toggleHistory() {
        let open = !model.historyOpen
        if open {
            reloadHistory()
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) {
            model.historyOpen = open
        }
        menuBar?.historyOpen = open
        layout()
        updateVisibility()
    }

    private func reloadHistory() {
        let days = History.days(History.read())
        if days != model.history {
            model.history = days
        }
    }

    // startAgain starts a timer like a past one: same name, length, color, and sound. A bar by that
    // name that's still on screen restarts in place.
    private func startAgain(_ id: String) {
        guard let entry = model.history.lazy.flatMap(\.entries).first(where: { $0.id == id }) else { return }
        perform { try Timers.start(name: entry.name, duration: entry.duration, color: entry.color, sound: entry.sound) }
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
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reload()
                if self.model.historyOpen {
                    self.reloadHistory()
                }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    // reload pulls the board from disk, animates any changes to the bars, and repositions the panel
    // if the bars or their position changed.
    private func reload() {
        let board = Store.read()
        let scale = CGFloat(board.settings.scale)
        let moved = board.anchor != anchor || board.placement != placement || scale != model.scale
        anchor = board.anchor
        placement = board.placement
        settings = board.settings
        if model.opacity != settings.opacity {
            withAnimation(.easeOut(duration: 0.2)) { model.opacity = settings.opacity }
        }
        if model.scale != scale {
            model.scale = scale
        }

        let barsChanged = board.bars != model.bars
        if barsChanged {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                model.bars = board.bars
            }
            refresh(Date())
        }
        guard barsChanged || moved || !loaded else { return }
        loaded = true
        layout()
        updateVisibility()
    }

    // tick runs 5 times a second to catch bars finishing and to ring finished ones.
    // With no bars and the history closed it only reloads and checks for idling, after one last full
    // tick that lets go of the hover, the armed keys, and the menu bar's countdown.
    private func tick() {
        ticks += 1
        if ticks % 5 == 0 {
            // Reload once a second in case the directory watcher missed an event.
            reload()
        }
        let now = Date()
        let wasBusy = busy
        busy = !model.bars.isEmpty || model.historyOpen
        // Nothing to look after; skip the rest, except on the first tick since we went idle.
        if busy || wasBusy {
            refresh(now)
            menuBar?.update(bars: model.bars, showTime: settings.menuBarTime, now: now)
            trackHover(now)
        }
        exitIfIdle(now)
    }

    // refresh updates the finish bookkeeping for the current bars. It:
    // - chimes as a running bar passes each checkpoint, once for the first, twice for the second, and
    //   so on, but not for ones already passed when the overlay first saw it
    // - notes when each bar finished, which times its rings
    // - rings each finished bar's sound once per ring period until the bar is dismissed, playing a
    //   sound shared by several bars only once
    // - clears state for bars that were restarted or are gone
    private func refresh(_ now: Date) {
        var finished = model.finishedAt
        var sounds = Set<String>()
        var chimes = 0
        for bar in model.bars {
            guard bar.isDone(at: now) else {
                finished[bar.id] = nil
                rings[bar.id] = nil
                let passed = BarPhase.passed(bar, at: now)
                if let seen = checkpoints[bar.id], passed > seen, bar.sound != nil {
                    chimes = max(chimes, passed)
                }
                checkpoints[bar.id] = passed
                continue
            }
            // Time the rings from the real end time, when the track bursts, so they keep in step with
            // its breathing glow. A bar that finished while the overlay wasn't running bursts when it's
            // first drawn, so its rings count from now instead.
            let finishedAt = finished[bar.id] ?? (now.timeIntervalSince(bar.end) < 1 ? bar.end : now)
            finished[bar.id] = finishedAt
            let ring = Int(now.timeIntervalSince(finishedAt) / BarPhase.ringPeriod)
            if rings[bar.id] != ring, !bar.silenced {
                rings[bar.id] = ring
                if let sound = bar.sound {
                    sounds.insert(sound)
                }
            }
        }
        sounds.forEach { self.sounds.play($0) }
        for i in 0..<chimes {
            self.sounds.play(BarPhase.checkpointSound, after: Double(i) * Self.chimeGap)
        }
        let ids = Set(model.bars.map(\.id))
        finished = finished.filter { ids.contains($0.key) }
        rings = rings.filter { ids.contains($0.key) }
        checkpoints = checkpoints.filter { ids.contains($0.key) }
        if finished != model.finishedAt {
            model.finishedAt = finished
        }
    }

    // layout sizes the panel to fit the stack, and the history when it's open, and pins it to the
    // dragged spot or the anchored corner. The history takes what's left between the stack and the far
    // edge of its screen, within limits.
    // Growing happens right away so new bars have room to animate in. Shrinking waits for the removal
    // animation, keeping the pinned edge in place meanwhile so the remaining bars don't jump.
    private func layout() {
        guard let panel else { return }
        let width = Metrics.barWidth * model.scale
        let stackHeight = Metrics.stackHeight(model.bars.count, scale: model.scale)
        let pin = pin(width: width)
        var contentHeight = max(Metrics.barHeight * model.scale, stackHeight)
        if model.historyOpen {
            let room = pin.room(beyond: stackHeight + Metrics.historyGap)
            let height = min(Metrics.historyHeight.upperBound, max(Metrics.historyHeight.lowerBound, room))
            if height != model.historyHeight {
                model.historyHeight = height
            }
            contentHeight = stackHeight + Metrics.historyGap + height
        }
        let size = NSSize(width: width + 2 * Metrics.pad, height: contentHeight + 2 * Metrics.pad)
        let growsDown = pin.growsDown
        if growsDown != model.top {
            model.top = growsDown
        }
        // Line the bars up with the pin, leaving the padding around them.
        let target = NSRect(
            x: pin.x - Metrics.pad, y: growsDown ? pin.y + Metrics.pad - size.height : pin.y - Metrics.pad,
            width: size.width, height: size.height
        )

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

    // Pin is where the stack sits: the usable area of its screen, the bars' left edge, the edge that
    // stays put as bars come and go (the top when it grows down, the bottom when it grows up), and
    // which way it grows.
    private struct Pin {
        var visible: NSRect
        var x: CGFloat
        var y: CGFloat
        var growsDown: Bool

        // room is how much of the screen is free once height is taken from the pinned edge, keeping the
        // inset at the far edge.
        func room(beyond height: CGFloat) -> CGFloat {
            growsDown ? y - height - (visible.minY + Metrics.inset) : visible.maxY - Metrics.inset - (y + height)
        }
    }

    // pin works out where bars of the given width sit. A dragged placement wins as long as it's still on
    // a connected screen; otherwise the bars sit in the anchored corner of the primary screen's usable
    // area.
    private func pin(width: CGFloat) -> Pin {
        if let placement, let screen = NSScreen.screens.first(where: {
            $0.frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: placement.x, y: placement.y))
        }) {
            // Bars made bigger since the drag grow rightward; keep them from running off the screen.
            let visible = screen.visibleFrame
            return Pin(visible: visible, x: min(placement.x, visible.maxX - width), y: placement.y, growsDown: placement.growsDown)
        }
        guard let screen = NSScreen.screens.first else {
            // No screens connected, so there's nowhere to show the bars; any spot will do.
            return Pin(visible: .zero, x: 0, y: 0, growsDown: true)
        }
        let visible = screen.visibleFrame
        let x: CGFloat
        switch anchor.column {
        case .leading: x = visible.minX + Metrics.inset
        case .center: x = visible.midX - width / 2
        case .trailing: x = visible.maxX - Metrics.inset - width
        }
        return anchor.isTop
            ? Pin(visible: visible, x: x, y: visible.maxY - Metrics.inset, growsDown: true)
            : Pin(visible: visible, x: x, y: visible.minY + Metrics.inset, growsDown: false)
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
        let stackHeight = Metrics.stackHeight(model.bars.count, scale: model.scale)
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

    // updateVisibility shows the panel when there are bars or the history is open, and hides it once
    // neither is. Hiding waits for the removal animation to finish.
    private func updateVisibility() {
        guard let panel else { return }
        hideTask?.cancel()
        hideTask = nil
        guard model.bars.isEmpty && !model.historyOpen else {
            panel.orderFrontRegardless()
            return
        }
        guard panel.isVisible else { return }
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.bars.isEmpty, !self.model.historyOpen else { return }
                self.panel?.orderOut(nil)
            }
        }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: task)
    }

    // exitIfIdle exits a non-persistent overlay after it has had no bars, and the history closed, for
    // idleExit.
    private func exitIfIdle(_ now: Date) {
        guard !persistent, model.bars.isEmpty, !model.historyOpen else {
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
}

// log writes a timestamped line to stderr, which the overlay sends to overlay.log.
func log(_ message: String) {
    FileHandle.standardError.write(Data("\(Date().formatted(.iso8601)) \(message)\n".utf8))
}

// perform runs a board change from the app: a click on the overlay, a hot key, or a menu item. A
// failure beeps and is logged; a success is picked up by the overlay's directory watcher.
// Inside an NSObject, call it as FeuzKit.perform, since NSObject's own perform(_:) hides it.
func perform(_ change: () throws -> Void) {
    do {
        try change()
    } catch {
        NSSound.beep()
        log("\(error)")
    }
}

// SoundPlayer plays system sounds by name, or sound files by absolute path, on a queue of its own, so
// loading a sound never holds up an animation frame.
// Named sounds are shared instances, so we copy them to let several play at once. Players are retained
// until they finish.
final class SoundPlayer: @unchecked Sendable {
    // The one player for the whole app, so the overlay's rings and the menu's previews share a queue.
    static let shared = SoundPlayer()

    private init() {}

    private let queue = DispatchQueue(label: "feuz.sound")
    private var playing: [NSSound] = []

    func play(_ sound: String, after delay: TimeInterval = 0) {
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            let player = sound.hasPrefix("/")
                ? NSSound(contentsOf: URL(fileURLWithPath: sound), byReference: true)
                : NSSound(named: NSSound.Name(sound))?.copy() as? NSSound
            guard let player else {
                log("cannot play sound \(sound)")
                return
            }
            playing.removeAll { !$0.isPlaying }
            playing.append(player)
            player.play()
        }
    }
}
