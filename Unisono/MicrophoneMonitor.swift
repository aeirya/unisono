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
    @Published var pitchDetectorMode: PitchDetectorMode = PitchDetectorMode(
        rawValue: UserDefaults.standard.string(forKey: "pitchDetectorMode") ?? ""
    ) ?? .swiftClassic {
        didSet {
            UserDefaults.standard.set(pitchDetectorMode.rawValue, forKey: "pitchDetectorMode")
            detectorModeLock.lock()
            detectorModeForAnalysis = pitchDetectorMode
            detectorModeLock.unlock()
        }
    }
    @Published var karaokeMonitorEnabled = false {
        didSet {
            guard oldValue != karaokeMonitorEnabled, isListening else { return }
            activeSession = nil
            stopEngine()
            startEngine()
        }
    }
    @Published var karaokeReverbAmount = 35.0 {
        didSet { reverbReturnMixer?.outputVolume = Float(karaokeReverbAmount / 100) }
    }
    @Published var karaokeMonitorLevel = 0.75 {
        didSet {
            guard oldValue != karaokeMonitorLevel, karaokeMonitorEnabled else { return }
            engine?.mainMixerNode.outputVolume = Float(karaokeMonitorLevel)
        }
    }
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
    private var reverbReturnMixer: AVAudioMixerNode?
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
    private var lastPitchEstimate: PitchEstimate?
    private var lastPitchEstimateTime: TimeInterval = 0
    private let detector = PitchDetector()
    private let detectorModeLock = NSLock()
    private var detectorModeForAnalysis: PitchDetectorMode = .swiftClassic

    init(startListening: Bool = true) {
        detectorModeForAnalysis = pitchDetectorMode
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
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            state = .unavailable("no input device")
            return
        }

        var activeReverb: AVAudioUnitReverb?
        var activeReverbReturnMixer: AVAudioMixerNode?
        if karaokeMonitorEnabled {
            let karaokeInputMixer = AVAudioMixerNode()
            let karaokeReverb = AVAudioUnitReverb()
            let karaokeReverbReturnMixer = AVAudioMixerNode()
            karaokeReverb.loadFactoryPreset(.largeHall)
            karaokeReverb.wetDryMix = 100
            karaokeReverbReturnMixer.outputVolume = Float(karaokeReverbAmount / 100)
            newEngine.attach(karaokeInputMixer)
            newEngine.attach(karaokeReverb)
            newEngine.attach(karaokeReverbReturnMixer)
            newEngine.connect(input, to: karaokeInputMixer, format: format)
            let reverbInputFormat = karaokeReverb.inputFormat(forBus: 0)
            let dryAndReverbDestinations = [
                AVAudioConnectionPoint(node: newEngine.mainMixerNode, bus: 0),
                AVAudioConnectionPoint(node: karaokeReverb, bus: 0)
            ]
            newEngine.connect(karaokeInputMixer, to: dryAndReverbDestinations,
                              fromBus: 0, format: reverbInputFormat)
            let reverbOutputFormat = karaokeReverb.outputFormat(forBus: 0)
            newEngine.connect(karaokeReverb, to: karaokeReverbReturnMixer, format: reverbOutputFormat)
            newEngine.connect(karaokeReverbReturnMixer, to: newEngine.mainMixerNode,
                              format: reverbOutputFormat)
            newEngine.mainMixerNode.outputVolume = Float(karaokeMonitorLevel)
            activeReverb = karaokeReverb
            activeReverbReturnMixer = karaokeReverbReturnMixer
        }

        let session = UUID()
        input.installTap(onBus: 0, bufferSize: 512, format: format) { [weak self] buffer, _ in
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
            reverb = activeReverb
            reverbReturnMixer = activeReverbReturnMixer
            analysisTapNode = input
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
        analysisTapNode?.removeTap(onBus: 0)
        analysisTapNode = nil
        self.engine = nil
        reverb = nil
        reverbReturnMixer = nil
    }

    private func process(_ chunk: [Float], sampleRate: Double, session: UUID) {
        if analysisSession != session {
            analysisSession = session
            recentSamples.removeAll(keepingCapacity: true)
            samplesSinceAnalysis = 0
            lastPitchEstimate = nil
            lastPitchEstimateTime = 0
        }
        recentSamples.append(contentsOf: chunk)
        if recentSamples.count > 4_096 {
            recentSamples.removeFirst(recentSamples.count - 4_096)
        }
        samplesSinceAnalysis += chunk.count
        guard recentSamples.count >= 4_096, samplesSinceAnalysis >= 512 else { return }
        samplesSinceAnalysis = 0

        detectorModeLock.lock()
        let detectorMode = detectorModeForAnalysis
        detectorModeLock.unlock()
        let detectedPitch = detector.estimate(samples: recentSamples, sampleRate: sampleRate, mode: detectorMode)
        let now = ProcessInfo.processInfo.systemUptime
        if let detectedPitch {
            lastPitchEstimate = detectedPitch
            lastPitchEstimateTime = now
        }
        let stablePitch = detectedPitch ?? (now - lastPitchEstimateTime <= 0.2 ? lastPitchEstimate : nil)
        let reading = Reading(
            pitch: stablePitch,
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
