import Foundation
import UnisonoCore

enum PitchDetectorMode: String, CaseIterable, Identifiable {
    case swiftClassic = "Swift classic"
    case rust = "Rust"

    var id: String { rawValue }
}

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
    let minimumFrequency = 55.0
    let maximumFrequency = 1_200.0

    func estimate(samples: [Float], sampleRate: Double, mode: PitchDetectorMode) -> PitchEstimate? {
        if mode == .swiftClassic {
            return estimateSwift(samples: samples, sampleRate: sampleRate)
        }
        guard !samples.isEmpty else { return nil }
        var frequency = 0.0
        var confidence = 0.0
        let valid = samples.withUnsafeBufferPointer { buffer in
            unisono_estimate_pitch(buffer.baseAddress, buffer.count, sampleRate, &frequency, &confidence)
        }
        return valid ? PitchEstimate(frequency: frequency, confidence: confidence) : nil
    }

    // Original pre-Rust Swift YIN-style implementation, kept intact for comparison.
    private func estimateSwift(samples: [Float], sampleRate: Double) -> PitchEstimate? {
        let minimumFrequency = 75.0
        let maximumFrequency = 1_100.0
        let minimumRMS = 0.006
        let maximumNormalizedDifference = 0.15
        guard sampleRate.isFinite, sampleRate > 0, samples.count >= 2_048 else { return nil }

        let signal = samples.suffix(8_192).map(Double.init)
        guard signal.allSatisfy(\.isFinite) else { return nil }

        let mean = signal.reduce(0, +) / Double(signal.count)
        let centered = signal.map { $0 - mean }
        let rms = sqrt(centered.reduce(0) { $0 + $1 * $1 } / Double(centered.count))
        guard rms >= minimumRMS else { return nil }

        let minLag = max(2, Int(sampleRate / maximumFrequency))
        let maxLag = Int(ceil(sampleRate / minimumFrequency))
        guard maxLag > minLag + 1, signal.count > maxLag * 2 else { return nil }

        let comparisonCount = centered.count - maxLag
        var difference = [Double](repeating: 0, count: maxLag + 1)
        for lag in 1...maxLag {
            var sum = 0.0
            for i in 0..<comparisonCount {
                let delta = centered[i] - centered[i + lag]
                sum += delta * delta
            }
            difference[lag] = sum
        }

        var normalized = [Double](repeating: 1, count: maxLag + 1)
        var cumulative = 0.0
        for lag in 1...maxLag {
            cumulative += difference[lag]
            if cumulative > 0 {
                normalized[lag] = difference[lag] * Double(lag) / cumulative
            }
        }

        var lag = minLag
        while lag <= maxLag {
            if normalized[lag] < maximumNormalizedDifference {
                while lag < maxLag && normalized[lag + 1] < normalized[lag] {
                    lag += 1
                }
                break
            }
            lag += 1
        }
        guard lag <= maxLag, normalized[lag] < maximumNormalizedDifference else { return nil }

        var refinedLag = Double(lag)
        if lag > 1 && lag < maxLag {
            let left = normalized[lag - 1]
            let middle = normalized[lag]
            let right = normalized[lag + 1]
            let curvature = left - 2 * middle + right
            if abs(curvature) > 1e-12 {
                let offset = 0.5 * (left - right) / curvature
                if abs(offset) <= 1 { refinedLag += offset }
            }
        }
        let frequency = sampleRate / refinedLag
        guard frequency.isFinite, frequency >= minimumFrequency,
              frequency <= maximumFrequency else { return nil }
        return PitchEstimate(frequency: frequency, confidence: 1 - normalized[lag])
    }
}
