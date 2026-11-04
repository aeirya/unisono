import AppKit
import CoreAudio

/// Owns one temporary change to the system input volume. All calls run on the main thread.
final class InputGainController: ObservableObject {
    private struct RestorePoint: Codable {
        let deviceUID: String
        let original: Float32
        let requested: Float32
        var applied: Float32?
    }

    private static let target: Float32 = 0.95
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let defaultInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private static let volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyVolumeScalar,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain
    )

    @Published private var restorePoint: RestorePoint?
    @Published private(set) var isBoosted = false
    @Published private(set) var canBoost = false
    @Published private(set) var status: String?
    @Published private(set) var needsRecoveryDecision = false
    var canRestore: Bool { restorePoint != nil }

    private let journal = URL.applicationSupportDirectory
        .appendingPathComponent("Unisono", isDirectory: true)
        .appendingPathComponent("InputGainRestore.json")
    private var defaultInput: AudioDeviceID?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var quitObserver: NSObjectProtocol?

    init() {
        #if !UNISONO_UI_TEST
        if let data = try? Data(contentsOf: journal) {
            restorePoint = try? JSONDecoder().decode(RestorePoint.self, from: data)
        }

        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshDevice()
        }
        var address = Self.defaultInputAddress
        if AudioObjectAddPropertyListenerBlock(Self.system, &address, .main, listener) == noErr {
            deviceListener = listener
            refreshDevice()
        }
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.endSession()
        }
        #endif
    }

    deinit {
        if let deviceListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(Self.system, &address, .main, deviceListener)
        }
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    func boost() {
        guard restorePoint == nil, canBoost, let device = defaultInput,
              Self.currentDefaultInput() == device,
              let uid = Self.uid(of: device), let original = Self.readVolume(of: device) else {
            status = "Input volume is unavailable."
            return
        }
        guard original < Self.target else {
            status = "Input volume is already near maximum."
            return
        }

        var point = RestorePoint(deviceUID: uid, original: original, requested: Self.target)
        do {
            try save(point)
        } catch {
            status = "Couldn’t save the original input volume."
            return
        }
        restorePoint = point

        guard Self.writeVolume(point.requested, to: device) else {
            finish("Couldn’t change input volume.")
            return
        }
        isBoosted = true

        // HAL writes can take effect asynchronously and quantize to a hardware step.
        guard let applied = Self.awaitVolume(on: device, matching: {
            $0 > original && abs($0 - point.requested) <= 0.01
        }) else {
            status = "Couldn’t confirm the boost. Check input volume or retry Restore mic."
            return
        }
        point.applied = applied
        restorePoint = point
        status = "System input volume is boosted to \(Int((applied * 100).rounded()))%."
        do {
            try save(point)
        } catch {
            status = "Mic boosted. Automatic recovery may need a manual check."
        }
    }

    func restore(force: Bool = false) {
        guard let point = restorePoint else { return }
        guard let device = Self.device(for: point.deviceUID), let current = Self.readVolume(of: device) else {
            isBoosted = false
            status = "Reconnect the boosted mic to restore its volume."
            return
        }
        if current == point.original, point.applied != nil || force {
            finish("Original input volume restored.")
            return
        }

        if !force {
            if let applied = point.applied {
                guard current == applied else {
                    finish("Kept the newer system input volume.")
                    return
                }
            } else if current == point.original || abs(current - point.requested) > 0.01 {
                isBoosted = false
                needsRecoveryDecision = true
                status = "Unisono couldn’t confirm the boost. Choose which input volume to keep."
                return
            }
        }
        guard Self.writeVolume(point.original, to: device),
              Self.awaitVolume(on: device, matching: { $0 == point.original }) != nil else {
            status = "Couldn’t restore input volume. Try Restore mic again."
            return
        }
        finish("Original input volume restored.")
    }

    func endSession() {
        if isBoosted { restore() }
    }

    func keepCurrentVolume() {
        guard needsRecoveryDecision else { return }
        finish("Kept the current system input volume.")
    }

    private func refreshDevice() {
        let device = Self.currentDefaultInput()
        if device != defaultInput {
            endSession()
            defaultInput = device
        }
        canBoost = device.map(Self.hasWritableVolume) ?? false
    }

    private func save(_ point: RestorePoint) throws {
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(point).write(to: journal, options: .atomic)
    }

    private func finish(_ message: String) {
        do {
            try FileManager.default.removeItem(at: journal)
            restorePoint = nil
            needsRecoveryDecision = false
            status = message
        } catch {
            status = "\(message) Couldn’t clear the recovery record."
        }
        isBoosted = false
    }

    private static func currentDefaultInput() -> AudioDeviceID? {
        var address = defaultInputAddress
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let result = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device)
        return result == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value.map { $0.takeRetainedValue() as String }
    }

    private static func device(for uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let name = uid as CFString
        var qualifier = Unmanaged.passUnretained(name)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let result = withExtendedLifetime(name) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout.size(ofValue: qualifier)), &qualifier, &size, &device)
        }
        return result == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func hasWritableVolume(_ device: AudioDeviceID) -> Bool {
        var address = volumeAddress
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr
            && settable.boolValue
    }

    private static func readVolume(of device: AudioDeviceID) -> Float32? {
        var address = volumeAddress
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              (0...1).contains(value) else { return nil }
        return value
    }

    private static func writeVolume(_ value: Float32, to device: AudioDeviceID) -> Bool {
        var address = volumeAddress
        var scalar = value
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &scalar) == noErr
    }

    private static func awaitVolume(on device: AudioDeviceID, matching matches: (Float32) -> Bool) -> Float32? {
        for attempt in 0..<10 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.01) }
            if let current = readVolume(of: device), matches(current) { return current }
        }
        return nil
    }
}
