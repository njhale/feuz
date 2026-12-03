import AppKit
import ServiceManagement

// MenuBarController owns the feuz menu bar item: the dynamite icon, the time left on the next bar to
// finish, and a menu for starting, managing, and configuring timers.
// The menu is rebuilt each time it opens, straight from the board, so it never goes stale.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let newTimer: () -> Void
    private let toggleHistory: () -> Void
    private var title = ""
    private var opacityTask: DispatchWorkItem?
    // Whether the history is showing, for the History item's checkmark.
    var historyOpen = false

    init(newTimer: @escaping () -> Void, toggleHistory: @escaping () -> Void) {
        self.newTimer = newTimer
        self.toggleHistory = toggleHistory
        super.init()
        if let button = item.button {
            button.image = Icons.menuBarImage()
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
    }

    // update refreshes the countdown beside the icon, or says "done" while a finished bar is ringing.
    // Once it's silenced, the next countdown shows again. It's cheap to call often; the button only
    // changes when the text does.
    func update(bars: [Bar], showTime: Bool, now: Date) {
        var text = ""
        if bars.contains(where: { $0.isDone(at: now) && !$0.silenced }) {
            text = "done"
        } else if showTime, let next = bars.filter({ !$0.isDone(at: now) && !$0.isPaused }).min(by: { $0.end < $1.end }) {
            text = formatClock(next.remaining(at: now))
        }
        guard text != title else { return }
        title = text
        item.button?.title = text
    }

    // menuNeedsUpdate rebuilds the whole menu from the board just before it opens:
    // - New Timer…
    // - a row per bar, top to bottom, with Restart, Pause or Resume, Move to Top, and Remove
    // - Clear Finished and Clear All, when they'd do something
    // - History
    // - Opacity, Position, Alert Sound, Show Time in Menu Bar, and Open at Login
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let board = Store.read()
        let now = Date()

        let start = ActionItem("New Timer…") { [weak self] in self?.newTimer() }
        // Shows the global shortcut; pressing it while the menu is open picks this item too.
        start.keyEquivalent = "t"
        start.keyEquivalentModifierMask = [.control, .shift, .command]
        menu.addItem(start)
        menu.addItem(.separator())

        if board.bars.isEmpty {
            menu.addItem(disabled("No timers"))
        }
        for (i, bar) in board.bars.enumerated() {
            menu.addItem(row(for: bar, isFirst: i == 0, now: now))
        }
        if board.bars.contains(where: { $0.isDone(at: now) }) {
            menu.addItem(ActionItem("Clear Finished") { FeuzKit.perform { try Timers.clear(onlyDone: true) } })
        }
        if !board.bars.isEmpty {
            menu.addItem(ActionItem("Clear All") { FeuzKit.perform { try Timers.clear(onlyDone: false) } })
        }

        menu.addItem(.separator())
        let history = ActionItem("History") { [weak self] in self?.toggleHistory() }
        history.state = historyOpen ? .on : .off
        history.keyEquivalent = "h"
        history.keyEquivalentModifierMask = [.control, .shift, .command]
        menu.addItem(history)

        menu.addItem(.separator())
        menu.addItem(opacityItem(board.settings.opacity))
        menu.addItem(submenu("Position", positionMenu(board)))
        menu.addItem(submenu("Alert Sound", soundMenu(board.settings.sound)))
        let showTime = ActionItem("Show Time in Menu Bar") {
            FeuzKit.perform { try Store.update { $0.settings.menuBarTime.toggle() } }
        }
        showTime.state = board.settings.menuBarTime ? .on : .off
        menu.addItem(showTime)
        // Login items need the app bundle, so this only appears in the installed Feuz.app.
        if OverlayProcess.isBundled {
            let login = ActionItem("Open at Login") { Self.toggleLoginItem() }
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
            menu.addItem(login)
        }

        menu.addItem(.separator())
        let quit = ActionItem("Quit Feuz") { NSApp.terminate(nil) }
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    // row shows a bar's name, color, and time left, with a submenu of things to do to it.
    private func row(for bar: Bar, isFirst: Bool, now: Date) -> NSMenuItem {
        let time = bar.isDone(at: now) ? "done" : bar.isPaused ? "paused" : formatClock(bar.remaining(at: now))
        // A right-aligned tab stop lines the times up in a column after the names.
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 220)]
        let title = NSMutableAttributedString(string: bar.name, attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: style])
        title.append(NSAttributedString(string: "\t" + time, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ]))

        let row = NSMenuItem(title: bar.name, action: nil, keyEquivalent: "")
        row.attributedTitle = title
        row.image = Icons.dot(bar.color)
        let actions = NSMenu()
        actions.autoenablesItems = false
        actions.addItem(ActionItem("Restart") { FeuzKit.perform { try Timers.restart(id: bar.id) } })
        if !bar.isDone(at: now) {
            actions.addItem(ActionItem(bar.isPaused ? "Resume" : "Pause") { FeuzKit.perform { try Timers.pause(id: bar.id) } })
        }
        let top = ActionItem("Move to Top") { FeuzKit.perform { try Timers.move(id: bar.id, to: .top) } }
        top.isEnabled = !isFirst
        actions.addItem(top)
        actions.addItem(ActionItem("Remove") { FeuzKit.perform { try Timers.remove(id: bar.id) } })
        row.submenu = actions
        return row
    }

    // opacityItem is a slider for how see-through bars are when the mouse isn't over them. The overlay
    // follows along while dragging, since each change is saved shortly after it's made.
    private func opacityItem(_ opacity: Double) -> NSMenuItem {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 28))
        let label = NSTextField(labelWithString: "Opacity")
        label.font = NSFont.menuFont(ofSize: 0)
        label.frame = NSRect(x: 14, y: 5, width: 64, height: 18)
        let slider = NSSlider(
            value: opacity, minValue: Settings.opacityRange.lowerBound, maxValue: Settings.opacityRange.upperBound,
            target: self, action: #selector(opacityChanged(_:))
        )
        slider.controlSize = .small
        slider.frame = NSRect(x: 78, y: 4, width: 156, height: 20)
        view.addSubview(label)
        view.addSubview(slider)
        let item = NSMenuItem()
        item.view = view
        return item
    }

    @objc private func opacityChanged(_ slider: NSSlider) {
        let value = (slider.doubleValue * 20).rounded() / 20
        opacityTask?.cancel()
        let task = DispatchWorkItem {
            FeuzKit.perform { try Store.update { $0.settings.opacity = value } }
        }
        opacityTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: task)
    }

    // positionMenu lists the corners, checking the current one. After a drag, "Custom" is checked instead.
    private func positionMenu(_ board: Board) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if board.placement != nil {
            let custom = disabled("Custom (dragged)")
            custom.state = .on
            menu.addItem(custom)
            menu.addItem(.separator())
        }
        let names: [Anchor: String] = [
            .topLeft: "Top Left", .top: "Top", .topRight: "Top Right",
            .bottomLeft: "Bottom Left", .bottom: "Bottom", .bottomRight: "Bottom Right",
        ]
        for anchor in Anchor.allCases {
            let item = ActionItem(names[anchor] ?? anchor.rawValue) {
                FeuzKit.perform {
                    try Store.update { board in
                        board.anchor = anchor
                        board.placement = nil
                    }
                }
            }
            item.state = board.placement == nil && board.anchor == anchor ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // soundMenu picks the alert for new timers. Choosing a sound plays it as a preview.
    private func soundMenu(_ current: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let none = ActionItem("None") { FeuzKit.perform { try Store.update { $0.settings.sound = "none" } } }
        none.state = current == "none" ? .on : .off
        menu.addItem(none)
        menu.addItem(.separator())
        for name in Sounds.available() {
            let item = ActionItem(name) {
                SoundPlayer.shared.play(name)
                FeuzKit.perform { try Store.update { $0.settings.sound = name } }
            }
            item.state = current == name ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // toggleLoginItem registers or unregisters Feuz.app as a login item. macOS may ask the user to
    // approve it in System Settings › General › Login Items.
    private static func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
            log("cannot change the login item: \(error)")
        }
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

// ActionItem is a menu item that runs a closure, so menus don't need an @objc target per action.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func fire() {
        handler()
    }
}
