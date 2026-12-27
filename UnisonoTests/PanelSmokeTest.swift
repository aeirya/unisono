import AppKit
import Foundation
import Vision

@main
enum PanelSmokeTest {
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)

        let defaults = UserDefaults(suiteName: "UnisonoPanelSmokeTest")!
        defaults.removePersistentDomain(forName: "UnisonoPanelSmokeTest")
        let microphone = MicrophoneMonitor(startListening: false)
        let app = UnisonoApp(microphone: microphone, defaults: defaults)
        application.delegate = app
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        guard let statusItem = app.statusItem, let button = statusItem.button else {
            fatalError("Expected a native menu bar status item and button")
        }
        require(app.widgetWindow?.isVisible == true,
                "Floating widget should be visible by default")
        require(button.image != nil, "Expected the default waveform status item")
        require(button.title.isEmpty, "Default waveform status item should not have a title")

        let tone = MicrophoneMonitor.Reading(
            pitch: PitchEstimate(frequency: 440, confidence: 1),
            level: InputLevel(samples: [Float](repeating: 0.2, count: 8_192))
        )
        microphone.acceptReading(tone)
        microphone.acceptReading(tone)
        app.setShowNoteForTesting(true)
        require(button.title == "A4", "Expected stable A4 status label; got \(button.title.debugDescription)")
        require(button.image == nil, "Note label should replace the waveform image")

        let silence = MicrophoneMonitor.Reading(pitch: nil, level: nil)
        microphone.acceptReading(silence)
        microphone.acceptReading(silence)
        require(button.title.isEmpty, "Expected waveform fallback after pitch clears")
        require(button.image != nil, "Expected waveform image after pitch clears")

        guard let action = button.action else {
            fatalError("Expected an action on the native status item button")
        }
        require(application.sendAction(action, to: button.target, from: button),
                "Status item should handle clicks")
        pumpRunLoop(for: 0.25)
        guard let panel = app.panelWindow else {
            fatalError("Expected status item click to create the panel window")
        }
        require(panel.isVisible, "Panel window should be visible after clicking the status item")
        require(panel.title == "Unisono", "Panel window should be titled Unisono")
        guard let statusWindow = button.window, let controlClick = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil),
            modifierFlags: .control, timestamp: 0, windowNumber: statusWindow.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { fatalError("Couldn’t create a Control-click on the status button") }
        app.handleStatusButtonAction(button, event: controlClick)
        guard let preferencesWindow = app.preferencesWindow else {
            fatalError("Control-click should open the Preferences window")
        }
        require(preferencesWindow.isVisible && preferencesWindow.title == "Unisono Settings",
                "Control-click on the status button should show Preferences")
        guard let controlRelease = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil),
            modifierFlags: .control, timestamp: 0, windowNumber: statusWindow.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { fatalError("Couldn’t create a Control-click release") }
        app.handleStatusButtonAction(button, event: controlRelease)
        require(preferencesWindow.isVisible, "A Control-click should leave Preferences open")
        app.setWidgetVisible(true)
        guard let controlWidget = app.widgetWindow else {
            fatalError("Expected the floating widget")
        }
        controlWidget.setExpanded(true)
        require(abs(controlWidget.frame.height - 274) < 1,
                "Horizontal pitch graph should use the compact expanded layout")
        app.setGraphOrientationForTesting(.vertical)
        pumpRunLoop(for: 0.3)
        require(abs(controlWidget.frame.height - 334) < 1,
                "Changing to vertical orientation should resize the expanded widget")
        require(defaults.string(forKey: "pitchGraphOrientation") == "vertical",
                "Graph orientation selection should persist")
        app.setGraphOrientationForTesting(.horizontal)
        pumpRunLoop(for: 0.3)
        require(abs(controlWidget.frame.height - 274) < 1,
                "Changing back to horizontal should restore the expanded size")
        controlWidget.setExpanded(false)
        require(panel.isVisible, "Control-click should keep the pitch panel open")
        guard let hostedView = panel.contentViewController?.view else {
            fatalError("Expected a hosted SwiftUI panel")
        }
        require(String(reflecting: type(of: hostedView)).contains("NSHostingView"),
                "Fallback window should host the SwiftUI panel")

        guard let renderedPanel = app.renderPanelForTesting() else {
            fatalError("Couldn’t render the SwiftUI panel")
        }
        var labels = visibleText(in: renderedPanel)
        for expected in ["Note", "Frequency", "Mic level", "Preferences", "Boost mic", "Resume mic", "Quit"] {
            require(containsPhrase(expected, in: labels),
                    "Expected visible SwiftUI text \(expected); found: \(labels)")
        }
        require(containsToken("Note", in: labels), "Expected the Note readout label; found: \(labels)")
        require(containsToken("Frequency", in: labels), "Expected the Frequency readout label; found: \(labels)")

        microphone.toggleListening()
        // Simulate macOS crowding the item out when it shows the microphone indicator.
        statusItem.isVisible = false
        pumpRunLoop(for: 0.25)
        require(microphone.isListening && panel.isVisible,
                "The same panel must stay open when capture resumes and the status item disappears")

        microphone.acceptReading(tone)
        microphone.acceptReading(tone)
        pumpRunLoop(for: 0.25)
        guard let renderedPanel = app.renderPanelForTesting() else {
            fatalError("Couldn’t render the SwiftUI panel after pitch update")
        }
        labels = visibleText(in: renderedPanel)
        require(containsToken("A4", in: labels) && containsPhrase("440.0 Hz", in: labels),
                "Expected injected pitch frequency in hosted panel; found: \(labels)")
        require(containsPhrase("Pause mic", in: labels), "Expected pause control after capture resumes")

        panel.orderOut(nil)
        _ = app.applicationShouldHandleReopen(application, hasVisibleWindows: false)
        pumpRunLoop(for: 0.25)
        require(app.mainWindow?.isVisible == true && app.mainWindow?.title == "Unisono",
                "Finder reopen should bring back the main Unisono window")

        app.setWidgetVisible(true)
        guard let widget = app.widgetWindow else { fatalError("Expected a floating widget window") }
        require(widget.isVisible && widget.level == .floating, "Widget should open above other apps")
        require(widget.styleMask.contains(.nonactivatingPanel), "Widget should avoid activating the app")
        require(!widget.styleMask.contains(.titled) && !widget.styleMask.contains(.resizable),
                "Widget should have no title bar or resize controls")
        require(abs(widget.frame.width / widget.frame.height - 1.618) < 0.005,
                "Widget should use a golden ratio frame")
        func mouseEvent(_ type: NSEvent.EventType, x: CGFloat, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            guard let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: 30), modifierFlags: modifiers,
                timestamp: 0, windowNumber: widget.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ) else { fatalError("Couldn’t create a widget mouse event") }
            return event
        }
        let originalWidgetFrame = widget.frame
        widget.sendEvent(mouseEvent(.leftMouseDown, x: 70))
        widget.sendEvent(mouseEvent(.leftMouseDragged, x: 40))
        widget.sendEvent(mouseEvent(.leftMouseUp, x: 40))
        require(widget.frame.origin.x == originalWidgetFrame.origin.x - 30 &&
                widget.frame.size == originalWidgetFrame.size, "Dragging should move the widget without resizing it")
        let optionClick = mouseEvent(.leftMouseDown, x: 30, modifiers: .option)
        widget.sendEvent(optionClick)
        require(widget.level == .normal && widget.isVisible, "Option-click should unpin the widget")
        widget.sendEvent(optionClick)
        require(widget.level == .floating, "Option-click again should pin the widget")
        let controlWidgetClick = mouseEvent(.leftMouseDown, x: 30, modifiers: .control)
        let compactHeight = widget.frame.height
        widget.sendEvent(controlWidgetClick)
        require(widget.isExpanded && widget.frame.height > compactHeight,
                "Control-click on the widget should expand its controls")
        widget.sendEvent(mouseEvent(.leftMouseUp, x: 30, modifiers: .control))
        widget.sendEvent(controlWidgetClick)
        require(!widget.isExpanded && widget.frame.height == compactHeight,
                "Control-click on the expanded widget should collapse its controls")
        app.setWidgetVisible(false)
        require(!widget.isVisible, "Hiding the widget should leave the controls panel available")

        microphone.pause()
        require(button.title.isEmpty && button.image != nil, "Pause should retain waveform fallback")
        microphone.simulatePendingPermissionRequestForTesting()
        require(microphone.statusText.contains("Requesting microphone permission"),
                "A fresh resume should show that permission is pending")
        microphone.timeoutPermissionRequestForTesting()
        require(!microphone.isListening && microphone.statusText.contains("No permission prompt appeared"),
                "A stalled permission prompt should recover to an actionable state")
        microphone.toggleListening()
        require(microphone.isListening, "Resume should recover after a stalled permission prompt")
        microphone.pause()
        microphone.toggleListening()
        require(microphone.isListening, "Resume should unmute after the microphone has been paused")
        print("Unisono panel smoke test passed")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    private static func pumpRunLoop(for duration: TimeInterval) {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private static func visibleText(in image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            fatalError("Couldn’t recognize panel text: \(error)")
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    private static func containsPhrase(_ expected: String, in lines: [String]) -> Bool {
        let normalizedExpected = expected.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return lines.contains { line in
            line.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(normalizedExpected)
        }
    }

    private static func containsToken(_ expected: String, in lines: [String]) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: expected)
        let pattern = "(?:^|[^A-Za-z0-9])\(escaped)(?:$|[^A-Za-z0-9])"
        return lines.contains { $0.range(of: pattern, options: .regularExpression) != nil }
    }
}
