import AVFoundation
import Combine
import Foundation

final class MicrophoneMonitor: ObservableObject {
    struct Reading {
        let pitch: PitchEstimate?
        let level: InputLevel?
    }

    enum State {
        case requestingPermission
        case listening
        case paused
        case denied
        case unavailable(String)
    }

    @Published private(set) var state: State = .requestingPermission
    @Published private(set) var reading: Reading?
    let inputGain = InputGainController()
    @Published private(set) var menuBarNote: String?
    private var previousNote: String?
    private var unstableNoteFrames = 0

    var pitch: PitchEstimate? { reading?.pitch }
    var inputLevel: InputLevel? { reading?.level }
    var noteName: String? { pitch.flatMap { PitchNote.name(for: $0.frequency) } }
    var frequencyText: String? { pitch.map { String(format: "%.1f Hz", $0.frequency) } }

    var isListening: Bool {
        if case .listening = state { return true }
        return false
    }

    var statusText: String {
        switch state {
        case .requestingPermission: return "Requesting microphone permission…"
        case .listening:
            if reading == nil { return "Waiting for microphone input…" }
            return pitch == nil ? "Listening · no reliable pitch" : "Listening"
        case .paused: return "Microphone paused"
        case .denied: return "Microphone denied — allow Unisono in System Settings → Privacy & Security → Microphone"
        case .unavailable(let message): return "Microphone unavailable: \(message)"
        }
    }

    private var engine: AVAudioEngine?
    private var engineObserver: NSObjectProtocol?
    private var activeSession: UUID?
    private let analysisQueue = DispatchQueue(label: "dev.aeirya.unisono.pitch", qos: .userInitiated)
    // These properties are accessed exclusively on analysisQueue.
    private var analysisSession: UUID?
    private var recentSamples: [Float] = []
    private var samplesSinceAnalysis = 0
    private let detector = PitchDetector()

    init(startListening: Bool = true) {
        if startListening { resume() } else { state = .paused }
    }

    func toggleListening() {
        if isListening { pause() } else { resume() }
    }

    func pause() {
        activeSession = nil
        stopEngine()
        inputGain.endSession()
        menuBarNote = nil
        previousNote = nil
        unstableNoteFrames = 0
        reading = nil
        state = .paused
    }

    func resume() {
        guard !isListening else { return }
        reading = nil
        #if UNISONO_UI_TEST
        state = .listening
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startEngine()
        case .notDetermined:
            state = .requestingPermission
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, case .requestingPermission = self.state else { return }
                    if granted { self.startEngine() } else { self.state = .denied }
                }
            }
        case .denied, .restricted:
            state = .denied
        @unknown default:
            state = .unavailable("unknown authorization status")
        }
        #endif
    }

    private func startEngine() {
        let newEngine = AVAudioEngine()
        let input = newEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            state = .unavailable("no input device")
            return
        }

        let session = UUID()
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            let stride = buffer.stride
            let copy = stride == 1
                ? Array(UnsafeBufferPointer(start: channel, count: count))
                : (0..<count).map { channel[$0 * stride] }
            self.analysisQueue.async { [weak self] in
                self?.process(copy, sampleRate: format.sampleRate, session: session)
            }
        }

        do {
            newEngine.prepare()
            try newEngine.start()
            engine = newEngine
            activeSession = session
            state = .listening
            engineObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: newEngine, queue: nil
            ) { [weak self, weak newEngine] _ in
                DispatchQueue.main.async { [weak self, weak newEngine] in
                    guard let self, let newEngine, self.engine === newEngine else { return }
                    self.pause()
                    self.resume()
                }
            }
        } catch {
            newEngine.stop()
            input.removeTap(onBus: 0)
            state = .unavailable(error.localizedDescription)
        }
    }

    private func stopEngine() {
        guard let engine else { return }
        if let engineObserver {
            NotificationCenter.default.removeObserver(engineObserver)
            self.engineObserver = nil
        }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    private func process(_ chunk: [Float], sampleRate: Double, session: UUID) {
        if analysisSession != session {
            analysisSession = session
            recentSamples.removeAll(keepingCapacity: true)
            samplesSinceAnalysis = 0
        }
        recentSamples.append(contentsOf: chunk)
        if recentSamples.count > 8_192 {
            recentSamples.removeFirst(recentSamples.count - 8_192)
        }
        samplesSinceAnalysis += chunk.count
        guard recentSamples.count >= 8_192, samplesSinceAnalysis >= 4_096 else { return }
        samplesSinceAnalysis = 0

        let reading = Reading(
            pitch: detector.estimate(samples: recentSamples, sampleRate: sampleRate),
            level: InputLevel(samples: recentSamples)
        )
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeSession == session else { return }
            self.acceptReading(reading)
        }
    }

    func acceptReading(_ reading: Reading) {
        let note = reading.pitch.flatMap { PitchNote.name(for: $0.frequency) }
        // Ignore single-frame changes and clear an old note if the pitch stays unstable.
        if note == previousNote {
            if menuBarNote != note { menuBarNote = note }
            unstableNoteFrames = 0
        } else if menuBarNote != nil {
            unstableNoteFrames += 1
            if unstableNoteFrames >= 4 { menuBarNote = nil }
        }
        previousNote = note
        self.reading = reading
    }
}
