import AppKit
import Carbon.HIToolbox
import SwiftUI

// NewTimerForm is the New Timer wizard's state: a name, then a duration, then a color.
final class NewTimerForm: ObservableObject {
    enum Step { case name, duration, color }

    @Published var step = Step.name
    @Published var name = ""
    @Published var duration = ""
    @Published var hue = 0.0
    // Bumped to shake the bar when Return can't move on.
    @Published var shakes = 0

    var color: String { Palette.hex(hue: hue) }
    var parsedDuration: TimeInterval? { parseDuration(duration) }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canAdvance: Bool {
        switch step {
        case .name: return !trimmedName.isEmpty
        case .duration: return parsedDuration != nil
        case .color: return true
        }
    }

    func reset() {
        step = .name
        name = ""
        duration = ""
        hue = .random(in: 0..<1)
    }
}

// NewTimerWindow shows the New Timer wizard: just the bar being made, floating near the top of the
// screen under the mouse, like Spotlight. It closes when it loses focus, on Escape from the first step,
// or after starting a timer.
@MainActor
final class NewTimerWindow: NSObject, NSWindowDelegate {
    private let form = NewTimerForm()
    private var panel: KeyPanel?

    func show() {
        let panel = panel ?? makePanel()
        self.panel = panel
        form.reset()
        // A fresh hosting view each time so the name field takes focus again.
        let host = NSHostingView(rootView: NewTimerView(form: form))
        panel.contentView = host
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        // Put the top edge a bit above center, where Spotlight sits.
        if let visible = screen?.visibleFrame {
            panel.setFrame(NSRect(
                x: visible.midX - size.width / 2, y: visible.maxY - visible.height * 0.28 - size.height,
                width: size.width, height: size.height
            ), display: true)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    // next moves on once the current step has a usable answer, and starts the timer from the last step.
    // Otherwise the bar shakes.
    private func next() {
        guard form.canAdvance else {
            form.shakes += 1
            return
        }
        switch form.step {
        case .name: form.step = .duration
        case .duration: form.step = .color
        case .color: start()
        }
    }

    // back returns to the previous step, or closes the panel from the first one.
    private func back() {
        switch form.step {
        case .name: close()
        case .duration: form.step = .name
        case .color: form.step = .duration
        }
    }

    // handle takes the wizard's keys before the text fields see them, so each key does one thing on
    // every step:
    // - Return (and Tab, except on the last step) goes to the next step
    // - Escape and Shift-Tab go back
    // - the arrow keys nudge the color, holding Shift for bigger steps
    private func handle(_ event: NSEvent) -> Bool {
        // Leave keys alone while an input method is composing text; Return commits the composition.
        if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return false
        }
        // Shortcuts like ⌘V and ⌘A belong to the text fields.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let shift = event.modifierFlags.contains(.shift)
        let key = Int(event.keyCode)
        switch key {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            next()
        case kVK_Tab:
            if shift {
                back()
            } else if form.step != .color {
                next()
            }
        case kVK_Escape:
            back()
        case kVK_LeftArrow, kVK_DownArrow, kVK_RightArrow, kVK_UpArrow:
            guard form.step == .color else { return false }
            let lower = key == kVK_LeftArrow || key == kVK_DownArrow
            let delta = (shift ? 0.1 : 0.02) * (lower ? -1 : 1)
            form.hue = min(1, max(0, form.hue + delta))
        default:
            return false
        }
        return true
    }

    // makePanel builds a transparent, borderless panel that can take keyboard focus without activating
    // feuz, so the app you were in stays frontmost.
    // The view draws its own shadows, and the panel isn't movable by its background since that would
    // steal drags from the color slider.
    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onKeyDown = { [weak self] event in self?.handle(event) ?? false }
        return panel
    }

    // start adds the timer with the user's default alert sound and closes the panel. If that fails the
    // bar shakes and stays open.
    private func start() {
        guard let duration = form.parsedDuration, !form.trimmedName.isEmpty else { return }
        do {
            try Timers.start(
                name: form.trimmedName, duration: duration, color: form.color, sound: Timers.defaultSound()
            )
            close()
        } catch {
            form.shakes += 1
            log("cannot start the timer: \(error)")
        }
    }
}

// KeyPanel is a borderless panel that can become key, which borderless windows can't by default.
// onKeyDown sees every key press first and returns true for the ones it handled.
final class KeyPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

// NewTimerView is the wizard: a big version of the bar being made, which is also the input.
// - Name: type into the bar where its name goes.
// - Duration: type where its time goes.
// - Color: a slider appears under the bar, set to the random color the bar started with.
// The slider's row is always there, just hidden, so the panel never changes size.
struct NewTimerView: View {
    @ObservedObject var form: NewTimerForm

    @FocusState private var focus: NewTimerForm.Step?

    static let size = CGSize(width: 400, height: 48)

    var body: some View {
        VStack(spacing: 12) {
            bar
                .modifier(Shake(amount: CGFloat(form.shakes)))
                .animation(.linear(duration: 0.3), value: form.shakes)
            HueSlider(hue: $form.hue)
                .frame(width: Self.size.width - 40, height: 22)
                .opacity(form.step == .color ? 1 : 0)
                .allowsHitTesting(form.step == .color)
                .animation(.easeOut(duration: 0.15), value: form.step)
        }
        // Room for the shadows.
        .padding(28)
        .onAppear { focusStep() }
        .onChange(of: form.step) { _ in focusStep() }
    }

    private var bar: some View {
        let look = BarLook(form.color)
        return ZStack {
            Capsule().fill(LinearGradient(colors: [look.bright, look.tint], startPoint: .leading, endPoint: .trailing))
            Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0)], startPoint: .top, endPoint: .center))
            HStack(spacing: 12) {
                if form.step == .name {
                    field("Name", text: $form.name, step: .name)
                } else {
                    Text(form.trimmedName).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                switch form.step {
                case .name:
                    EmptyView()
                case .duration:
                    field("25m, 1h30m, @3pm", text: $form.duration, step: .duration)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 170)
                case .color:
                    Text(formatClock(form.parsedDuration ?? 0)).monospacedDigit()
                }
            }
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.white)
            .shadow(color: Color.black.opacity(0.4), radius: 1, x: 0, y: 0.5)
            .padding(.horizontal, 20)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        .shadow(color: look.tint.opacity(0.45), radius: 16)
        .shadow(color: Color.black.opacity(0.3), radius: 8, y: 4)
        .animation(.easeOut(duration: 0.15), value: form.hue)
    }

    // field is a borderless text field drawn in the bar's own type, with a placeholder that reads on
    // any bar color (the system one is gray).
    private func field(_ placeholder: String, text: Binding<String>, step: NewTimerForm.Step) -> some View {
        ZStack(alignment: step == .duration ? .trailing : .leading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder).foregroundStyle(Color.white.opacity(0.6))
            }
            TextField("", text: text)
                .textFieldStyle(.plain)
                .focused($focus, equals: step)
        }
    }

    // focusStep puts the cursor in the current step's field. The field was just swapped in, so wait a
    // turn for it to join the window.
    private func focusStep() {
        let step = form.step
        DispatchQueue.main.async { focus = step == .color ? nil : step }
    }
}

// Shake wiggles a view side to side once each time amount goes up by one.
struct Shake: GeometryEffect {
    var amount: CGFloat

    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 7 * sin(amount * .pi * 3), y: 0))
    }
}

// HueSlider picks a bar color by dragging along a rainbow track. The track shows exactly the colors a
// bar can get, since both come from Palette.hex(hue:).
struct HueSlider: View {
    @Binding var hue: Double

    private let thumb: CGFloat = 22
    private static let stops = (0...24).map { BarLook(Palette.hex(hue: Double($0) / 24)).tint }

    var body: some View {
        GeometryReader { geo in
            let span = geo.size.width - thumb
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: Self.stops, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.25), radius: 3, y: 1)
                    .frame(height: 10)
                    .padding(.horizontal, thumb / 2)
                Circle()
                    .fill(BarLook(Palette.hex(hue: hue)).tint)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2.5))
                    .shadow(color: Color.black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: thumb, height: thumb)
                    .offset(x: span * hue)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                hue = min(1, max(0, (drag.location.x - thumb / 2) / span))
            })
        }
    }
}
