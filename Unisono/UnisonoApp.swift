import AppKit
import Combine
import SwiftUI

#if !UNISONO_UI_TEST
@main
#endif
final class UnisonoApp: NSObject, NSApplicationDelegate {
    private let microphone: MicrophoneMonitor
    private let preferences: MenuBarPreferences
    private var labelObservation: AnyCancellable?
    private var widgetObservation: AnyCancellable?
    private var modifiedClickHandledOnDown = false
    private(set) var statusItem: NSStatusItem?
    private(set) var panelWindow: NSPanel?
    private(set) var widgetWindow: PitchWidgetWindow?

    static func main() {
        let app = NSApplication.shared
        let microphone = MicrophoneMonitor(startListening: false)
        let delegate = UnisonoApp(microphone: microphone, defaults: .standard)
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    init(microphone: MicrophoneMonitor, defaults: UserDefaults) {
        self.microphone = microphone
        self.preferences = MenuBarPreferences(defaults: defaults)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(statusButtonAction(_:))
            button.sendAction(on: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp])
        }
        labelObservation = preferences.$showNote
            .combineLatest(microphone.$menuBarNote)
            .sink { [weak self] showNote, note in
                self?.updateLabel(note: showNote ? note : nil)
            }
        widgetObservation = preferences.$showWidget.sink { [weak self] visible in
            self?.setWidgetVisible(visible)
        }

        #if !UNISONO_UI_TEST
        microphone.resume()
        if CommandLine.arguments.contains("--show-widget") { preferences.showWidget = true }
        if CommandLine.arguments.contains("--show-panel") { showPanelWindow() }
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanelWindow()
        return false
    }

    private func updateLabel(note: String?) {
        guard let statusItem, let button = statusItem.button else { return }
        if let note {
            statusItem.length = 33
            button.image = nil
            button.imagePosition = .noImage
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.title = note
            button.setAccessibilityLabel("Unisono, \(note)")
        } else {
            statusItem.length = NSStatusItem.squareLength
            button.title = ""
            button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Unisono")
            button.image?.isTemplate = true
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Unisono")
        }
        button.toolTip = "Unisono. Control-click for widget controls."
    }

    private func isControlsClick(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        switch event.type {
        case .rightMouseDown, .rightMouseUp:
            return true
        case .leftMouseDown, .leftMouseUp:
            return event.modifierFlags.contains(.control)
        default:
            return false
        }
    }

    func handleStatusButtonAction(_ sender: NSStatusBarButton, event: NSEvent?) {
        guard let event else {
            togglePanel(sender)
            return
        }
        let isMouseDown = event.type == .leftMouseDown || event.type == .rightMouseDown
        let isMouseUp = event.type == .leftMouseUp || event.type == .rightMouseUp
        if isMouseUp && modifiedClickHandledOnDown {
            modifiedClickHandledOnDown = false
            return
        }
        if isControlsClick(event) {
            if isMouseDown { modifiedClickHandledOnDown = true }
            toggleWidgetControls()
            return
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown { return }
        if event.type == .leftMouseUp { togglePanel(sender) }
    }

    @objc private func statusButtonAction(_ sender: NSStatusBarButton) {
        handleStatusButtonAction(sender, event: NSApplication.shared.currentEvent)
    }

    private func togglePanel(_ sender: NSStatusBarButton) {
        if panelWindow?.isVisible == true {
            panelWindow?.orderOut(nil)
        } else {
            showPanelWindow(near: sender)
        }
    }

    private func showPanelWindow(near button: NSStatusBarButton? = nil) {
        if panelWindow == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 270, height: 340),
                styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false
            )
            panel.title = "Unisono"
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.contentViewController = makePanelContent()
            panel.center()
            panelWindow = panel
        }
        guard let panel = panelWindow else { return }
        // Use the button only for placement. macOS may hide it as recording starts.
        if let button, let buttonWindow = button.window, let screen = buttonWindow.screen {
            let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let visible = screen.visibleFrame
            let x = max(visible.minX, min(anchor.midX - panel.frame.width / 2, visible.maxX - panel.frame.width))
            panel.setFrameTopLeftPoint(NSPoint(x: x, y: min(anchor.minY, visible.maxY) - 4))
        }
        panel.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    private func makePanelContent() -> NSHostingController<PitchPanel> {
        let hosting = NSHostingController(rootView: PitchPanel(microphone: microphone, preferences: preferences))
        hosting.sizingOptions = [.preferredContentSize, .minSize]
        return hosting
    }

    func setWidgetVisible(_ visible: Bool) {
        guard visible else {
            widgetWindow?.orderOut(nil)
            return
        }
        if widgetWindow == nil {
            widgetWindow = PitchWidgetWindow(microphone: microphone)
        }
        widgetWindow?.orderFrontRegardless()
    }

    private func toggleWidgetControls() {
        guard let widgetWindow else {
            setWidgetVisible(true)
            widgetWindow?.setExpanded(true)
            return
        }
        if !widgetWindow.isVisible {
            setWidgetVisible(true)
            widgetWindow.setExpanded(true)
        } else {
            widgetWindow.toggleExpanded()
        }
    }

    #if UNISONO_UI_TEST
    func setShowNoteForTesting(_ enabled: Bool) { preferences.showNote = enabled }

    @MainActor
    func renderPanelForTesting() -> CGImage? {
        let view = makePanelContent().rootView
            .background(Color.white)
            .environment(\.colorScheme, .light)
            .environment(\.locale, Locale(identifier: "en_US"))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage
    }
    #endif
}

private final class MenuBarPreferences: ObservableObject {
    @Published var showWidget = false

    @Published var showNote: Bool {
        didSet { defaults.set(showNote, forKey: Self.key) }
    }

    private static let key = "showNoteInMenuBar"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.showNote = defaults.bool(forKey: Self.key)
    }
}

private struct PitchPanel: View {
    @ObservedObject var microphone: MicrophoneMonitor
    @ObservedObject var preferences: MenuBarPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                readout("Note", value: microphone.noteName)
                readout("Frequency", value: microphone.frequencyText)
            }

            Divider()

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Mic level")
                    Spacer()
                    Text(levelText).monospacedDigit()
                }
                .font(.subheadline)
                ProgressView(value: meterValue)
                    .tint(levelColor)
                    .accessibilityHidden(true)
                if let level = microphone.inputLevel {
                    Text(rangeText(level.range))
                        .font(.caption)
                        .foregroundStyle(levelColor)
                }
            }

            Text(microphone.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            InputGainControls(gain: microphone.inputGain, isListening: microphone.isListening)

            DisplayPreferences(preferences: preferences)
                .font(.caption)

            Divider()

            HStack {
                Button(microphone.isListening ? "Pause mic" : "Resume mic") {
                    microphone.toggleListening()
                }
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 270)
    }

    private func readout(_ title: String, value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.title2.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var levelText: String {
        guard let level = microphone.inputLevel else { return "— dBFS" }
        return String(format: "%.0f dBFS", level.rmsDBFS)
    }

    private var meterValue: Double {
        guard let level = microphone.inputLevel else { return 0 }
        return (level.rmsDBFS - InputLevel.floorDBFS) / -InputLevel.floorDBFS
    }

    private var levelColor: Color {
        switch microphone.inputLevel?.range {
        case .quiet: return .secondary
        case .good: return .green
        case .high: return .orange
        case .nearClipping: return .red
        case nil: return .secondary
        }
    }

    private func rangeText(_ range: InputLevel.Range) -> String {
        switch range {
        case .quiet: return "Too quiet"
        case .good: return "Good level"
        case .high: return "Too loud"
        case .nearClipping: return "Near clipping"
        }
    }
}

private struct DisplayPreferences: View {
    @ObservedObject var preferences: MenuBarPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Show note in menu bar", isOn: $preferences.showNote)
            Toggle("Show floating widget", isOn: $preferences.showWidget)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

final class PitchWidgetWindow: NSPanel {
    private static let compactSize = NSSize(width: 144, height: 89)
    private static let expandedSize = NSSize(width: 144, height: 137)
    private let microphone: MicrophoneMonitor
    private var dragOffset: NSPoint?
    private(set) var isExpanded = false

    init(microphone: MicrophoneMonitor) {
        self.microphone = microphone
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.compactSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        title = "Unisono Widget"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        contentView = NSHostingView(rootView: PitchWidget(
            microphone: microphone, gain: microphone.inputGain, isExpanded: false
        ))
        contentMinSize = Self.compactSize
        contentMaxSize = Self.compactSize
        setPinned(true)
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            setFrameTopLeftPoint(NSPoint(x: frame.maxX - Self.compactSize.width - 18, y: frame.maxY - 18))
        }
    }

    func toggleExpanded() { setExpanded(!isExpanded) }

    func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        let size = expanded ? Self.expandedSize : Self.compactSize
        let oldFrame = frame
        let newFrame = NSRect(x: oldFrame.minX, y: oldFrame.maxY - size.height,
                              width: size.width, height: size.height)
        contentMinSize = size
        contentMaxSize = size
        contentView = NSHostingView(rootView: PitchWidget(
            microphone: microphone, gain: microphone.inputGain, isExpanded: expanded
        ))
        setFrame(newFrame, display: true, animate: true)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.modifierFlags.contains(.option) {
                setPinned(level != .floating)
            } else if event.modifierFlags.contains(.control) {
                toggleExpanded()
            } else if isExpanded && event.locationInWindow.y < 48 {
                super.sendEvent(event)
            } else {
                dragOffset = event.locationInWindow
            }
        case .rightMouseDown:
            toggleExpanded()
        case .leftMouseDragged:
            if let dragOffset {
                let pointer = convertPoint(toScreen: event.locationInWindow)
                setFrameOrigin(NSPoint(x: pointer.x - dragOffset.x, y: pointer.y - dragOffset.y))
            } else {
                super.sendEvent(event)
            }
        case .leftMouseUp:
            if dragOffset != nil {
                dragOffset = nil
            } else {
                super.sendEvent(event)
            }
        default:
            super.sendEvent(event)
        }
    }

    private func setPinned(_ pinned: Bool) {
        level = pinned ? .floating : .normal
        collectionBehavior = pinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.ignoresCycle]
        contentView?.toolTip = pinned
            ? "Always on top. Option-click to unpin."
            : "Normal window stacking. Option-click to pin."
    }
}

private struct PitchWidget: View {
    @ObservedObject var microphone: MicrophoneMonitor
    @ObservedObject var gain: InputGainController
    let isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(microphone.noteName ?? "—")
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityLabel("Note \(microphone.noteName ?? "unavailable")")
                Spacer(minLength: 0)
                Text(microphone.frequencyText ?? "— Hz")
                    .font(.system(size: 11, weight: .medium))
            }
            HStack {
                Text(microphone.isListening ? "MIC" : "MIC OFF")
                    .font(.system(size: 9, weight: .semibold))
                Spacer()
                Text(levelText)
                    .font(.system(size: 10))
            }
            .foregroundStyle(.white.opacity(0.75))

            GeometryReader { track in
                Capsule().fill(.white.opacity(0.17))
                    .overlay(alignment: .leading) {
                        Capsule().fill(meterColor)
                            .frame(width: track.size.width * meterFraction)
                    }
            }
            .frame(height: 3)
            .accessibilityHidden(true)

            if isExpanded {
                Divider()
                    .overlay(Color.white.opacity(0.2))
                    .padding(.vertical, 2)

                HStack(spacing: 6) {
                    Button(microphone.isListening ? "Mute" : "Resume") {
                        microphone.toggleListening()
                    }
                    .accessibilityLabel(microphone.isListening ? "Mute microphone" : "Resume microphone")

                    Button {
                        if gain.canRestore {
                            gain.restore()
                        } else {
                            gain.boost()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Boost")
                            if gain.isBoosted {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .disabled(!gain.canRestore && (!microphone.isListening || !gain.canBoost))
                    .accessibilityLabel(gain.isBoosted ? "Boost enabled; restore mic volume" : "Boost mic")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 13)
                .fill(Color(white: 0.17).opacity(0.93))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
    }

    private var levelText: String {
        guard let level = microphone.inputLevel else { return "— dBFS" }
        return String(format: "%.0f dBFS", level.rmsDBFS)
    }

    private var meterFraction: Double {
        guard let level = microphone.inputLevel else { return 0 }
        return (level.rmsDBFS - InputLevel.floorDBFS) / -InputLevel.floorDBFS
    }

    private var meterColor: Color {
        switch microphone.inputLevel?.range {
        case .good: return .green
        case .high: return .orange
        case .nearClipping: return .red
        default: return .white.opacity(0.55)
        }
    }
}

private struct InputGainControls: View {
    @ObservedObject var gain: InputGainController
    let isListening: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if gain.needsRecoveryDecision {
                HStack {
                    Button("Restore saved level") { gain.restore(force: true) }
                    Button("Keep current level") { gain.keepCurrentVolume() }
                }
            } else if gain.canRestore {
                Button(gain.isBoosted ? "Restore mic" : "Restore saved mic volume") { gain.restore() }
            } else {
                Button("Boost mic") { gain.boost() }
                    .disabled(!isListening || !gain.canBoost)
            }
            Text(gain.status ?? description)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var description: String {
        if gain.canRestore { return "A previous mic boost saved the original input volume." }
        if !gain.canBoost { return "This mic doesn’t offer a writable system input volume." }
        return "Temporarily raises system input volume to about 95%."
    }
}
