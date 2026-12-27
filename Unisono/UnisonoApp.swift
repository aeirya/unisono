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
    private var hiddenByWidgetButton = false
    private(set) var mainWindow: NSWindow?
    private(set) var statusItem: NSStatusItem?
    private(set) var panelWindow: NSPanel?
    private(set) var preferencesWindow: NSWindow?
    private(set) var widgetWindow: PitchWidgetWindow?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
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
        installMainMenu()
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
        showMainWindow()
        microphone.resume(requestPermission: false)
        if CommandLine.arguments.contains("--show-widget") { preferences.showWidget = true }
        if CommandLine.arguments.contains("--show-panel") { showPanelWindow() }
        #endif
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Unisono")
        let quitItem = NSMenuItem(
            title: "Quit Unisono",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApplication.shared
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        NSApplication.shared.mainMenu = mainMenu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    private func showMainWindow() {
        if mainWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Unisono"
            window.minSize = NSSize(width: 640, height: 560)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: PitchDashboardView(
                microphone: microphone,
                preferences: preferences,
                onOpenSettings: { [weak self] in self?.showPreferencesWindow() }
            ))
            window.center()
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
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
        button.toolTip = "Unisono. Control-click for preferences."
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
            showPreferencesWindow()
            return
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown { return }
        if event.type == .leftMouseUp {
            if hiddenByWidgetButton {
                hiddenByWidgetButton = false
                setWidgetVisible(true)
            } else {
                togglePanel(sender)
            }
        }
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
        let hosting = NSHostingController(rootView: PitchPanel(
            microphone: microphone,
            onOpenPreferences: { [weak self] in self?.showPreferencesWindow() }
        ))
        hosting.sizingOptions = [.preferredContentSize, .minSize]
        return hosting
    }

    private func showPreferencesWindow() {
        if preferencesWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 540),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
            )
            window.title = "Unisono Settings"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: PreferencesView(
                microphone: microphone,
                preferences: preferences,
                onOrientationChange: { [weak self] in self?.widgetWindow?.resizeForOrientation() }
            ))
            window.minSize = NSSize(width: 440, height: 500)
            window.center()
            preferencesWindow = window
        }
        preferencesWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func setWidgetVisible(_ visible: Bool) {
        guard visible else {
            hiddenByWidgetButton = false
            widgetWindow?.orderOut(nil)
            return
        }
        if widgetWindow == nil {
            widgetWindow = PitchWidgetWindow(
                microphone: microphone,
                preferences: preferences,
                onOpenPreferences: { [weak self] in self?.showPreferencesWindow() },
                onHide: { [weak self] in self?.hideAndMuteWidget() }
            )
        }
        widgetWindow?.orderFrontRegardless()
    }

    private func hideAndMuteWidget() {
        microphone.pause()
        hiddenByWidgetButton = true
        widgetWindow?.orderOut(nil)
        panelWindow?.orderOut(nil)
        preferencesWindow?.orderOut(nil)
    }

    #if UNISONO_UI_TEST
    func setShowNoteForTesting(_ enabled: Bool) { preferences.showNote = enabled }
    func setGraphOrientationForTesting(_ orientation: PitchTraceOrientation) {
        preferences.graphOrientation = orientation
        widgetWindow?.resizeForOrientation()
    }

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
    static let acceptableCentsChoices = [5, 10, 15, 20, 25]

    @Published var showWidget: Bool {
        didSet { defaults.set(showWidget, forKey: Self.showWidgetKey) }
    }

    @Published var showNote: Bool {
        didSet { defaults.set(showNote, forKey: Self.key) }
    }

    @Published var acceptableCents: Int {
        didSet { defaults.set(acceptableCents, forKey: Self.acceptableCentsKey) }
    }

    @Published var graphOrientation: PitchTraceOrientation {
        didSet { defaults.set(graphOrientation.rawValue, forKey: Self.graphOrientationKey) }
    }

    private static let key = "showNoteInMenuBar"
    private static let showWidgetKey = "showFloatingWidget"
    private static let acceptableCentsKey = "acceptablePitchCents"
    private static let graphOrientationKey = "pitchGraphOrientation"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.showWidget = defaults.object(forKey: Self.showWidgetKey) as? Bool ?? true
        self.showNote = defaults.bool(forKey: Self.key)
        let savedCents = defaults.object(forKey: Self.acceptableCentsKey) as? Int ?? 5
        self.acceptableCents = Self.acceptableCentsChoices.contains(savedCents) ? savedCents : 5
        let savedOrientation = defaults.string(forKey: Self.graphOrientationKey)
        self.graphOrientation = savedOrientation.flatMap(PitchTraceOrientation.init(rawValue:)) ?? .horizontal
    }
}

private struct PitchPanel: View {
    @ObservedObject var microphone: MicrophoneMonitor
    let onOpenPreferences: () -> Void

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

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button(microphone.isListening ? "Pause mic" : "Resume mic") {
                        microphone.toggleListening()
                    }
                    Spacer(minLength: 8)
                    Button(action: onOpenPreferences) {
                        Label("Preferences", systemImage: "gearshape")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                HStack {
                    Spacer()
                    Button("Quit") {
                        NSApplication.shared.terminate(nil)
                    }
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

private struct PitchDashboardView: View {
    @ObservedObject var microphone: MicrophoneMonitor
    @ObservedObject var preferences: MenuBarPreferences
    let onOpenSettings: () -> Void

    private var cents: Double? {
        microphone.pitch.flatMap { PitchNote.centsFromNearestNote(for: $0.frequency) }
    }

    private var inTune: Bool {
        guard let cents else { return false }
        return PitchTrace.isInTune(cents, acceptableCents: Double(preferences.acceptableCents))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 42, height: 42)
                        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unisono").font(.title2.weight(.semibold))
                        Text("Live singing pitch monitor").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(microphone.isListening ? "Listening" : "Paused",
                          systemImage: microphone.isListening ? "waveform" : "pause.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(microphone.isListening ? Color.green : Color.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.quaternary, in: Capsule())
                    Button(action: onOpenSettings) {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                }

                HStack(spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CURRENT NOTE")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .tracking(1.1)
                        Text(microphone.noteName ?? "—")
                            .font(.system(size: 76, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .accessibilityLabel("Note \(microphone.noteName ?? "unavailable")")
                        Text(microphone.frequencyText ?? "Waiting for a clear note")
                            .font(.title3.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 20)
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(cents.map { String(format: "%+.1f¢", $0) } ?? "—")
                                .font(.title3.weight(.semibold).monospacedDigit())
                            Spacer()
                            Text(inTune ? "IN TUNE" : "PITCH OFFSET")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(inTune ? .green : .secondary)
                        }
                        DashboardTuningMeter(cents: cents,
                            acceptableCents: Double(preferences.acceptableCents), inTune: inTune)
                        HStack {
                            Text("−50¢ FLAT")
                            Spacer()
                            Text("CENTER")
                            Spacer()
                            Text("SHARP +50¢")
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: 330)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.quaternary, lineWidth: 1))

                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Pitch history").font(.headline)
                                Text("Recent notes, updated live").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Graph orientation", selection: Binding(
                                get: { preferences.graphOrientation },
                                set: { preferences.graphOrientation = $0 }
                            )) {
                                Text("Horizontal").tag(PitchTraceOrientation.horizontal)
                                Text("Vertical").tag(PitchTraceOrientation.vertical)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 190)
                        }
                        PitchHistoryGraph(samples: microphone.pitchHistory,
                            acceptableCents: Double(preferences.acceptableCents),
                            orientation: preferences.graphOrientation,
                            isOutOfTune: cents.map { !PitchTrace.isInTune($0,
                                acceptableCents: Double(preferences.acceptableCents)) } ?? false)
                            .frame(height: 154)
                            .accessibilityLabel("Live pitch history")
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.quaternary, lineWidth: 1))

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Input level").font(.headline)
                        HStack(alignment: .firstTextBaseline) {
                            Text(microphone.inputLevel.map { String(format: "%.0f", $0.rmsDBFS) } ?? "—")
                                .font(.system(size: 32, weight: .medium, design: .rounded)).monospacedDigit()
                            Text("dBFS").font(.subheadline).foregroundStyle(.secondary)
                        }
                        ProgressView(value: microphone.inputLevel.map {
                            ($0.rmsDBFS - InputLevel.floorDBFS) / -InputLevel.floorDBFS
                        } ?? 0)
                            .tint(microphone.inputLevel?.range == .nearClipping ? .red : .accentColor)
                        Text(microphone.inputLevel.map { rangeDescription($0.range) } ?? "Waiting for audio")
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        InputGainControls(gain: microphone.inputGain, isListening: microphone.isListening)
                        Divider()
                        KaraokeControls(microphone: microphone)
                    }
                    .padding(20)
                    .frame(width: 250, alignment: .leading)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.quaternary, lineWidth: 1))
                }

                HStack {
                    Text(microphone.statusText).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(microphone.isListening ? "Pause microphone" : "Resume microphone") {
                        microphone.toggleListening()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(26)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 640, minHeight: 560)
    }

    private func rangeDescription(_ range: InputLevel.Range) -> String {
        switch range {
        case .quiet: return "Too quiet"
        case .good: return "Good level"
        case .high: return "Too loud"
        case .nearClipping: return "Near clipping"
        }
    }
}

private struct DashboardTuningMeter: View {
    let cents: Double?
    let acceptableCents: Double
    let inTune: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.16))
                Capsule().fill(Color.green.opacity(0.24))
                    .frame(width: width * min(1, acceptableCents / 50))
                    .frame(maxWidth: .infinity)
                Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1, height: 20)
                    .frame(width: width, alignment: .center)
                if let cents {
                    Circle()
                        .fill(inTune ? Color.green : Color.orange)
                        .frame(width: 12, height: 12)
                        .offset(x: width * (0.5 + min(50, max(-50, cents)) / 100) - 6)
                }
            }
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }
}

private struct KaraokeControls: View {
    @ObservedObject var microphone: MicrophoneMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Live vocal monitor", isOn: $microphone.karaokeMonitorEnabled)
            HStack(spacing: 8) {
                Text("Reverb")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $microphone.karaokeReverbAmount, in: 0...100)
                    .disabled(!microphone.karaokeMonitorEnabled)
                    .accessibilityLabel("Karaoke reverb amount")
            }
            HStack(spacing: 8) {
                Text("Level")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $microphone.karaokeMonitorLevel, in: 0...1)
                    .disabled(!microphone.karaokeMonitorEnabled)
                    .accessibilityLabel("Karaoke monitor level")
            }
            Text("Full dry voice · reverb blended separately")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct PreferencesView: View {
    @ObservedObject var microphone: MicrophoneMonitor
    @ObservedObject var preferences: MenuBarPreferences
    let onOrientationChange: () -> Void

    var body: some View {
        Form {
            Section("Display") {
                Toggle("Show note in menu bar", isOn: $preferences.showNote)
                Toggle("Show floating widget", isOn: $preferences.showWidget)
            }
            Section("Pitch tuning") {
                Picker("Pitch detector", selection: $microphone.pitchDetectorMode) {
                    ForEach(PitchDetectorMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .accessibilityLabel("Pitch detector")

                Picker("Acceptable range", selection: $preferences.acceptableCents) {
                    ForEach(MenuBarPreferences.acceptableCentsChoices, id: \.self) { cents in
                        Text("±\(cents)¢").tag(cents)
                    }
                }
                .accessibilityLabel("Acceptable pitch range")

                Picker("Graph orientation", selection: orientationBinding) {
                    Text("Horizontal").tag(PitchTraceOrientation.horizontal)
                    Text("Vertical").tag(PitchTraceOrientation.vertical)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Graph orientation")
            }
            Section("Microphone") {
                HStack {
                    Label(microphone.isListening ? "Microphone active" : "Microphone paused",
                          systemImage: microphone.isListening ? "mic.fill" : "mic.slash")
                        .foregroundStyle(microphone.isListening ? .primary : .secondary)
                    Spacer()
                    Button(microphone.isListening ? "Pause" : "Resume") {
                        microphone.toggleListening()
                    }
                }
                InputGainControls(gain: microphone.inputGain, isListening: microphone.isListening)
            }
            Section("Karaoke") {
                KaraokeControls(microphone: microphone)
            }
            Section {
                Button("Quit Unisono") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .formStyle(.grouped)
        .padding(12)
        .frame(minWidth: 400, minHeight: 420)
    }

    private var orientationBinding: Binding<PitchTraceOrientation> {
        Binding(
            get: { preferences.graphOrientation },
            set: { orientation in
                preferences.graphOrientation = orientation
                onOrientationChange()
            }
        )
    }
}

final class PitchWidgetWindow: NSPanel {
    private static let compactSize = NSSize(width: 175, height: 108)
    private static let horizontalExpandedSize = NSSize(width: 175, height: 274)
    private static let verticalExpandedSize = NSSize(width: 175, height: 334)
    private let microphone: MicrophoneMonitor
    private let preferences: MenuBarPreferences
    private let onOpenPreferences: () -> Void
    private let onHide: () -> Void
    private var dragOffset: NSPoint?
    private(set) var isExpanded = false

    fileprivate init(
        microphone: MicrophoneMonitor,
        preferences: MenuBarPreferences,
        onOpenPreferences: @escaping () -> Void,
        onHide: @escaping () -> Void
    ) {
        self.microphone = microphone
        self.preferences = preferences
        self.onOpenPreferences = onOpenPreferences
        self.onHide = onHide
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
            microphone: microphone, gain: microphone.inputGain, preferences: preferences,
            isExpanded: false, onOpenPreferences: onOpenPreferences, onHide: onHide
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
        let size = sizeForCurrentLayout(expanded: expanded)
        let oldFrame = frame
        let newFrame = NSRect(x: oldFrame.minX, y: oldFrame.maxY - size.height,
                              width: size.width, height: size.height)
        contentMinSize = size
        contentMaxSize = size
        contentView = NSHostingView(rootView: PitchWidget(
            microphone: microphone, gain: microphone.inputGain, preferences: preferences,
            isExpanded: expanded, onOpenPreferences: onOpenPreferences, onHide: onHide
        ))
        setFrame(newFrame, display: true, animate: true)
    }

    private func sizeForCurrentLayout(expanded: Bool) -> NSSize {
        guard expanded else { return Self.compactSize }
        return preferences.graphOrientation == .vertical
            ? Self.verticalExpandedSize
            : Self.horizontalExpandedSize
    }

    func resizeForOrientation() {
        guard isExpanded else { return }
        let size = sizeForCurrentLayout(expanded: true)
        let oldFrame = frame
        let newFrame = NSRect(x: oldFrame.minX, y: oldFrame.maxY - size.height,
                              width: size.width, height: size.height)
        contentMinSize = size
        contentMaxSize = size
        setFrame(newFrame, display: true, animate: true)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.modifierFlags.contains(.option) {
                setPinned(level != .floating)
            } else if isHideButtonClick(at: event.locationInWindow) &&
                        event.modifierFlags.contains(.control) {
                NSApplication.shared.terminate(nil)
            } else if isHideButtonClick(at: event.locationInWindow) ||
                        isPreferencesButtonClick(at: event.locationInWindow) {
                super.sendEvent(event)
            } else if event.modifierFlags.contains(.control) {
                toggleExpanded()
            } else if isExpanded && event.locationInWindow.y < 100 {
                super.sendEvent(event)
            } else {
                dragOffset = event.locationInWindow
            }
        case .rightMouseDown:
            showContextMenu(at: event.locationInWindow)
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

    private func showContextMenu(at point: NSPoint) {
        let menu = NSMenu()
        let expand = NSMenuItem(title: isExpanded ? "Collapse" : "Expand", action: #selector(toggleExpandedFromMenu), keyEquivalent: "")
        expand.target = self
        menu.addItem(expand)
        menu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide and Mute", action: #selector(hideFromMenu), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        let preferences = NSMenuItem(title: "Preferences…", action: #selector(preferencesFromMenu), keyEquivalent: "")
        preferences.target = self
        menu.addItem(preferences)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Unisono", action: #selector(quitFromMenu), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        menu.popUp(positioning: nil, at: point, in: contentView)
    }

    @objc private func toggleExpandedFromMenu() { toggleExpanded() }
    @objc private func hideFromMenu() { onHide() }
    @objc private func preferencesFromMenu() { onOpenPreferences() }
    @objc private func quitFromMenu() { NSApplication.shared.terminate(nil) }

    private func isPreferencesButtonClick(at point: NSPoint) -> Bool {
        point.x >= frame.width - 38 && point.y >= frame.height - 54
    }

    private func isHideButtonClick(at point: NSPoint) -> Bool {
        isExpanded && point.x >= frame.width - 38 && point.y <= 38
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
    @ObservedObject var preferences: MenuBarPreferences
    let isExpanded: Bool
    let onOpenPreferences: () -> Void
    let onHide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(microphone.noteName ?? "—")
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityLabel("Note \(microphone.noteName ?? "unavailable")")
                Spacer(minLength: 0)
                Text(microphone.frequencyText ?? "— Hz")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.trailing, 28)
            }
            tuningIndicator

            HStack {
                Text(microphone.isListening ? "MIC" : "MIC OFF")
                    .font(.system(size: 9, weight: .semibold))
                Spacer()
                Text(levelText)
                    .font(.system(size: 10))
            }
            .foregroundStyle(.white.opacity(0.75))

            if isExpanded && !microphone.isListening {
                Text(microphone.statusText)
                    .font(.system(size: 8))
                    .foregroundStyle(.orange.opacity(0.9))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("microphoneStatus")
            }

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

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("RECENT PITCH")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.62))
                        Spacer(minLength: 0)
                        Text(String(format: "%.1f cycles", PitchTrace.cycleCount(in: microphone.pitchHistory)))
                            .font(.system(size: 8, weight: .medium))
                            .foregroundStyle(isInTune ? Color.green : .orange)
                            .monospacedDigit()
                    }
                    Group {
                        if preferences.graphOrientation == .horizontal {
                            pitchHistoryGraph.frame(height: 52)
                        } else {
                            HStack {
                                Spacer(minLength: 0)
                                pitchHistoryGraph.frame(width: 60, height: 112)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .accessibilityLabel("Live pitch history")
                    .accessibilityValue(tuningAccessibilityValue)
                }

                HStack(spacing: 6) {
                    Button(microphone.isListening ? "Mute" : "Resume") {
                        microphone.toggleListening()
                    }
                    .accessibilityLabel(microphone.isListening ? "Mute microphone" : "Resume microphone")
                    .accessibilityHint(microphone.statusText)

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
                .fill(widgetBackground)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
        .overlay(alignment: .topTrailing) {
                Button(action: onOpenPreferences) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(12)
                .accessibilityLabel("Preferences")
                .help("Open Preferences")
        }
        .overlay(alignment: .bottomTrailing) {
            if isExpanded {
                Button(action: onHide) {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(12)
                .accessibilityLabel("Hide and mute")
                .help("Hide and mute. Control-click to quit.")
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isInTune)
    }

    private var tuningIndicator: some View {
        VStack(spacing: 3) {
            HStack {
                Text("PITCH")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer(minLength: 0)
                Text(tuningText)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(isInTune ? Color.green : .white.opacity(0.82))
                    .monospacedDigit()
            }

            GeometryReader { geometry in
                let width = geometry.size.width
                let markerX = centsOffset.map {
                    width * (0.5 + min(50, max(-50, $0)) / 100)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule()
                        .fill(Color.green.opacity(0.48))
                        .frame(width: width * (Double(preferences.acceptableCents) / 50))
                        .position(x: width / 2, y: 3)
                    if let markerX {
                        Capsule()
                            .fill(isInTune ? Color.green : Color.white)
                            .frame(width: 3, height: 11)
                            .position(x: min(width - 1.5, max(1.5, markerX)), y: 3)
                    }
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pitch tuning")
        .accessibilityValue(tuningAccessibilityValue)
    }

    private var pitchHistoryGraph: PitchHistoryGraph {
        PitchHistoryGraph(
            samples: microphone.pitchHistory,
            acceptableCents: Double(preferences.acceptableCents),
            orientation: preferences.graphOrientation,
            isOutOfTune: graphIsOutOfTune
        )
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

    private var centsOffset: Double? {
        microphone.pitch.flatMap { PitchNote.centsFromNearestNote(for: $0.frequency) }
    }

    private var isInTune: Bool {
        guard let centsOffset else { return false }
        return abs(centsOffset) <= Double(preferences.acceptableCents)
    }

    private var graphIsOutOfTune: Bool {
        let currentCents = centsOffset ?? microphone.pitchHistory.reversed().compactMap { $0 }.first
        guard let currentCents else { return false }
        return !PitchTrace.isInTune(currentCents, acceptableCents: Double(preferences.acceptableCents))
    }

    private var tuningText: String {
        guard let centsOffset else { return "— cents" }
        if isInTune { return "IN TUNE" }
        return String(format: "%@ %+.0f¢", centsOffset < 0 ? "FLAT" : "SHARP", centsOffset)
    }

    private var tuningAccessibilityValue: String {
        guard let centsOffset else { return "No reliable pitch" }
        return String(format: "%+.1f cents %@", centsOffset, isInTune ? "in tune" : "out of tune")
    }

    private var widgetBackground: Color {
        isInTune
            ? Color(red: 0.15, green: 0.22, blue: 0.16).opacity(0.96)
            : Color(white: 0.17).opacity(0.93)
    }

}

private struct PitchHistoryGraph: View {
    let samples: [Double?]
    let acceptableCents: Double
    let orientation: PitchTraceOrientation
    let isOutOfTune: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let scale = PitchTrace.scale(for: acceptableCents)
            let acceptanceFraction = min(1, acceptableCents / scale)
            let points = PitchTrace.plot(samples, acceptableCents: acceptableCents, orientation: orientation)
            let current = points.last.flatMap { $0 }

            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.055))
                if orientation == .horizontal {
                    Rectangle()
                        .fill(Color.green.opacity(0.16))
                        .frame(height: height * CGFloat(acceptanceFraction))
                    Rectangle().fill(Color.white.opacity(0.24)).frame(height: 1)
                    Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1)
                } else {
                    Rectangle()
                        .fill(Color.green.opacity(0.16))
                        .frame(width: width * CGFloat(acceptanceFraction))
                    Rectangle().fill(Color.white.opacity(0.24)).frame(width: 1)
                    Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
                }

                Path { path in
                    var isContinuing = false
                    for tracePoint in points {
                        guard let tracePoint else {
                            isContinuing = false
                            continue
                        }
                        let point = CGPoint(x: width * CGFloat(tracePoint.x),
                                            y: height * CGFloat(tracePoint.y))
                        if isContinuing {
                            path.addLine(to: point)
                        } else {
                            path.move(to: point)
                            isContinuing = true
                        }
                    }
                }
                .stroke(isOutOfTune ? Color.red : Color.green,
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                if let current {
                    Circle()
                        .fill(isOutOfTune ? Color.red : Color.green)
                        .frame(width: 7, height: 7)
                        .position(x: width * CGFloat(current.x), y: height * CGFloat(current.y))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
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
