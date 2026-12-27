import AVFoundation
import AppKit
import Combine
import Foundation

final class MicrophoneMonitor: ObservableObject {
    struct Reading {
        let pitch: PitchEstimate?
        let level: InputLevel?
    }

    enum State {
        case requestingPermission
        case permissionNeeded
        case permissionRequestTimedOut
        case listening
        case paused
        case denied
        case unavailable(String)
    }

    @Published private(set) var state: State = .requestingPermission
    @Published private(set) var reading: Reading?
    @Published private(set) var pitchHistory: [Double?] = []
    @Published var karaokeMonitorEnabled = false {
        didSet {
            guard oldValue != karaokeMonitorEnabled, isListening else { return }
            activeSession = nil
            stopEngine()
            startEngine()
        }
    }
    @Published var karaokeReverbAmount = 58.0 {
        didSet { reverb?.wetDryMix = Float(karaokeReverbAmount) }
    }
    @Published var karaokeMonitorLevel = 0.2 {
        didSet {
            guard oldValue != karaokeMonitorLevel, karaokeMonitorEnabled else { return }
            engine?.mainMixerNode.outputVolume = Float(karaokeMonitorLevel)
        }
    }
    @Published private(set) var karaokeEchoCancellationEnabled = false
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
        case .permissionNeeded: return "Allow microphone access, then press Resume"
        case .permissionRequestTimedOut: return "No permission prompt appeared — check Microphone in System Settings, then press Resume"
        case .listening:
            if reading == nil { return "Waiting for microphone input…" }
            return pitch == nil ? "Listening · no reliable pitch" : "Listening"
        case .paused: return "Microphone paused"
        case .denied: return "Microphone denied — allow Unisono in System Settings → Privacy & Security → Microphone"
        case .unavailable(let message): return "Microphone unavailable: \(message)"
        }
    }

    private var engine: AVAudioEngine?
    private var reverb: AVAudioUnitReverb?
    private var analysisTapNode: AVAudioNode?
    private var engineObserver: NSObjectProtocol?
    private var activeSession: UUID?
    private var permissionRestorePolicy: NSApplication.ActivationPolicy?
    private var permissionRequestID: UUID?
    private var permissionRequestTimeout: DispatchWorkItem?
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

    func resume(requestPermission: Bool = true) {
        guard !isListening else { return }
        if case .requestingPermission = state { return }
        reading = nil
        #if UNISONO_UI_TEST
        state = .listening
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            startEngine()
        case .notDetermined:
            guard requestPermission else {
                state = .permissionNeeded
                return
            }
            requestMicrophonePermission()
        case .denied, .restricted:
            state = .denied
        @unknown default:
            state = .unavailable("unknown authorization status")
        }
        #endif
    }

    private func requestMicrophonePermission() {
        let application = NSApplication.shared
        if application.activationPolicy() == .accessory,
           application.setActivationPolicy(.regular) {
            permissionRestorePolicy = .accessory
        }
        application.activate(ignoringOtherApps: true)
        state = .requestingPermission
        let requestID = UUID()
        permissionRequestID = requestID
        let timeout = DispatchWorkItem { [weak self] in
            self?.finishPermissionRequest(requestID, result: .timedOut)
        }
        permissionRequestTimeout?.cancel()
        permissionRequestTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)

        // Let AppKit complete activation before asking the system to display its consent UI.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.permissionRequestID == requestID,
                  case .requestingPermission = self.state else { return }
            let completion: (Bool) -> Void = { [weak self] granted in
                DispatchQueue.main.async {
                    self?.finishPermissionRequest(requestID, result: granted ? .granted : .denied)
                }
            }
            AVCaptureDevice.requestAccess(for: .audio, completionHandler: completion)
        }
    }

    private enum PermissionResult {
        case granted
        case denied
        case timedOut
    }

    private func finishPermissionRequest(_ requestID: UUID, result: PermissionResult) {
        guard permissionRequestID == requestID else { return }
        permissionRequestID = nil
        permissionRequestTimeout?.cancel()
        permissionRequestTimeout = nil
        if let policy = permissionRestorePolicy {
            permissionRestorePolicy = nil
            NSApplication.shared.setActivationPolicy(policy)
        }
        guard case .requestingPermission = state else { return }
        switch result {
        case .granted:
            startEngine()
        case .denied:
            state = .denied
        case .timedOut:
            state = .permissionRequestTimedOut
        }
    }

    #if UNISONO_UI_TEST
    func simulatePendingPermissionRequestForTesting() {
        state = .requestingPermission
        let requestID = UUID()
        permissionRequestID = requestID
        permissionRequestTimeout = DispatchWorkItem { [weak self] in
            self?.finishPermissionRequest(requestID, result: .timedOut)
        }
    }

    func timeoutPermissionRequestForTesting() {
        guard let permissionRequestID else { return }
        finishPermissionRequest(permissionRequestID, result: .timedOut)
    }
    #endif

    private func startEngine() {
        let newEngine = AVAudioEngine()
        let input = newEngine.inputNode
        var echoCancellationEnabled = false
        if karaokeMonitorEnabled {
            let output = newEngine.outputNode
            do {
                try input.setVoiceProcessingEnabled(true)
                try output.setVoiceProcessingEnabled(true)
                echoCancellationEnabled = true
            } catch {
                if input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
                if output.isVoiceProcessingEnabled { try? output.setVoiceProcessingEnabled(false) }
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            state = .unavailable("no input device")
            return
        }

        let analysisNode: AVAudioNode
        let analysisFormat: AVAudioFormat
        var activeReverb: AVAudioUnitReverb?
        if karaokeMonitorEnabled {
            let karaokeReverb = AVAudioUnitReverb()
            karaokeReverb.loadFactoryPreset(.largeHall)
            karaokeReverb.wetDryMix = Float(karaokeReverbAmount)
            let karaokeInputMixer = AVAudioMixerNode()
            newEngine.attach(karaokeInputMixer)
            newEngine.attach(karaokeReverb)
            newEngine.connect(input, to: karaokeInputMixer, format: format)
            let reverbFormat = karaokeReverb.inputFormat(forBus: 0)
            newEngine.connect(karaokeInputMixer, to: karaokeReverb, format: reverbFormat)
            newEngine.connect(karaokeReverb, to: newEngine.mainMixerNode, format: reverbFormat)
            if echoCancellationEnabled {
                newEngine.connect(newEngine.mainMixerNode, to: newEngine.outputNode, format: format)
            }
            newEngine.mainMixerNode.outputVolume = echoCancellationEnabled
                ? Float(karaokeMonitorLevel)
                : min(Float(karaokeMonitorLevel), 0.08)
            analysisNode = karaokeInputMixer
            analysisFormat = karaokeInputMixer.outputFormat(forBus: 0)
            activeReverb = karaokeReverb
        } else {
            analysisNode = input
            analysisFormat = format
        }

        let session = UUID()
        analysisNode.installTap(onBus: 0, bufferSize: 4_096, format: analysisFormat) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            let stride = buffer.stride
            let copy = stride == 1
                ? Array(UnsafeBufferPointer(start: channel, count: count))
                : (0..<count).map { channel[$0 * stride] }
            self.analysisQueue.async { [weak self] in
                self?.process(copy, sampleRate: analysisFormat.sampleRate, session: session)
            }
        }

        do {
            newEngine.prepare()
            try newEngine.start()
            engine = newEngine
            reverb = activeReverb
            analysisTapNode = analysisNode
            karaokeEchoCancellationEnabled = echoCancellationEnabled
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
            analysisNode.removeTap(onBus: 0)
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
        analysisTapNode?.removeTap(onBus: 0)
        analysisTapNode = nil
        self.engine = nil
        reverb = nil
        karaokeEchoCancellationEnabled = false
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
        guard recentSamples.count >= 8_192, samplesSinceAnalysis >= 2_048 else { return }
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

        pitchHistory.append(reading.pitch.flatMap { PitchNote.centsFromNearestNote(for: $0.frequency) })
        if pitchHistory.count > PitchTrace.recentFrameCount {
            pitchHistory.removeFirst(pitchHistory.count - PitchTrace.recentFrameCount)
        }
    }
}
