import AppKit
import SwiftUI

@main
struct UnisonoApp: App {
    @StateObject private var microphone = MicrophoneMonitor()

    var body: some Scene {
        MenuBarExtra {
            Text(microphone.statusText)
            Divider()
            Button(microphone.isListening ? "Pause microphone" : "Resume microphone") {
                microphone.toggleListening()
            }
            Divider()
            Button("Quit Unisono") {
                NSApplication.shared.terminate(nil)
            }
        } label: {
            Text(microphone.menuBarTitle)
        }
    }
}
