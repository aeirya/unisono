import AppKit
import SwiftUI

@main
struct UnisonoApp: App {
    @StateObject private var microphone = MicrophoneMonitor()

    var body: some Scene {
        MenuBarExtra("Unisono", systemImage: "waveform") {
            PitchPanel(microphone: microphone)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct PitchPanel: View {
    @ObservedObject var microphone: MicrophoneMonitor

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
