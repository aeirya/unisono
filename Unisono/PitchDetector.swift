import Foundation
import UnisonoCore

struct PitchEstimate {
    let frequency: Double
    let confidence: Double
}

struct InputLevel {
    enum Range: Equatable { case quiet, good, high, nearClipping }
    static let floorDBFS = -90.0
    let rmsDBFS: Double
    let peakDBFS: Double
    var range: Range {
        switch rawRange {
        case 0: return .quiet
        case 2: return .high
        case 3: return .nearClipping
        default: return .good
        }
    }
    private let rawRange: Int32

    init?(samples: [Float]) {
        guard !samples.isEmpty else { return nil }
        var result = UnisonoInputLevel(rms_dbfs: 0, peak_dbfs: 0, range: 0)
        let valid = samples.withUnsafeBufferPointer { buffer in
            unisono_input_level(buffer.baseAddress, buffer.count, &result)
        }
        guard valid else { return nil }
        rmsDBFS = result.rms_dbfs
        peakDBFS = result.peak_dbfs
        rawRange = result.range
    }
}

struct PitchDetector {
    let minimumFrequency = 75.0
    let maximumFrequency = 1_100.0

    func estimate(samples: [Float], sampleRate: Double) -> PitchEstimate? {
        guard !samples.isEmpty else { return nil }
        var frequency = 0.0
        var confidence = 0.0
        let valid = samples.withUnsafeBufferPointer { buffer in
            unisono_estimate_pitch(buffer.baseAddress, buffer.count, sampleRate, &frequency, &confidence)
        }
        return valid ? PitchEstimate(frequency: frequency, confidence: confidence) : nil
    }
}
