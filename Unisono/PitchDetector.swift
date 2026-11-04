import Foundation

struct PitchEstimate {
    let frequency: Double
    let confidence: Double
}

struct InputLevel {
    enum Range: Equatable {
        case quiet, good, high, nearClipping
    }

    static let floorDBFS = -90.0
    let rmsDBFS: Double
    let peakDBFS: Double

    var range: Range {
        if peakDBFS >= -0.1 { return .nearClipping }
        if peakDBFS >= -3 { return .high }
        if rmsDBFS < -44 { return .quiet }
        return .good
    }

    init?(samples: [Float]) {
        guard !samples.isEmpty else { return nil }
        var energy = 0.0
        var peak = 0.0
        for sample in samples {
            guard sample.isFinite else { return nil }
            let magnitude = abs(Double(sample))
            energy += magnitude * magnitude
            peak = max(peak, magnitude)
        }
        rmsDBFS = Self.decibels(sqrt(energy / Double(samples.count)))
        peakDBFS = Self.decibels(peak)
    }

    private static func decibels(_ amplitude: Double) -> Double {
        guard amplitude > 0 else { return floorDBFS }
        return min(0, max(floorDBFS, 20 * log10(amplitude)))
    }
}

/// A small YIN-style autocorrelation-difference detector for monophonic voices.
/// Audio capture and UI are deliberately kept outside this type.
struct PitchDetector {
    let minimumFrequency: Double = 75
    let maximumFrequency: Double = 1_100
    let minimumRMS: Double = 0.006
    let maximumNormalizedDifference: Double = 0.15

    func estimate(samples: [Float], sampleRate: Double) -> PitchEstimate? {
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

        // Constant comparison-window length avoids biasing longer periods.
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

        // Cumulative mean normalized difference, as in YIN.
        var normalized = [Double](repeating: 1, count: maxLag + 1)
        var cumulative = 0.0
        for lag in 1...maxLag {
            cumulative += difference[lag]
            if cumulative > 0 {
                normalized[lag] = difference[lag] * Double(lag) / cumulative
            }
        }

        // Choose the first convincing local minimum to reduce octave errors.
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

        // Parabolic interpolation improves accuracy between integer sample lags.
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
