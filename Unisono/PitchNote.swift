import Foundation

enum PitchNote {
    private static let names = ["C", "C♯", "D", "D♯", "E", "F",
                                "F♯", "G", "G♯", "A", "A♯", "B"]
    static let acceptableCents = 5.0

    static func name(for frequency: Double) -> String? {
        guard let midi = midiNumber(for: frequency) else { return nil }
        return "\(names[midi % 12])\(midi / 12 - 1)"
    }

    static func centsFromNearestNote(for frequency: Double) -> Double? {
        guard let midi = midiNumber(for: frequency) else { return nil }
        let targetFrequency = 440 * pow(2, Double(midi - 69) / 12)
        let cents = 1_200 * log2(frequency / targetFrequency)
        return cents.isFinite ? cents : nil
    }

    private static func midiNumber(for frequency: Double) -> Int? {
        guard frequency.isFinite, frequency > 0 else { return nil }
        let semitone = 69 + 12 * log2(frequency / 440)
        guard semitone.isFinite, semitone >= 0, semitone <= 127 else { return nil }
        return Int(semitone.rounded())
    }
}

enum PitchTraceOrientation: String, CaseIterable {
    case horizontal
    case vertical
}

struct PitchTracePoint: Equatable {
    let x: Double
    let y: Double
    let cents: Double
}

enum PitchTrace {
    static let recentFrameCount = 32
    private static let centerDeadband = 1.0

    static func scale(for acceptableCents: Double) -> Double {
        max(12, acceptableCents * 1.5)
    }

    static func isInTune(_ cents: Double, acceptableCents: Double) -> Bool {
        cents.isFinite && acceptableCents.isFinite && acceptableCents >= 0 &&
            abs(cents) <= acceptableCents
    }

    static func plot(
        _ samples: [Double?],
        acceptableCents: Double,
        orientation: PitchTraceOrientation
    ) -> [PitchTracePoint?] {
        let recent = Array(samples.suffix(recentFrameCount))
        let scale = scale(for: acceptableCents)
        return recent.enumerated().map { index, sample in
            guard let cents = sample, cents.isFinite else { return nil }
            let time = recent.count <= 1 ? 0.5 : 0.5 * Double(index) / Double(recent.count - 1)
            let clampedCents = min(scale, max(-scale, cents))
            let centeredPitch = clampedCents / (2 * scale)
            switch orientation {
            case .horizontal:
                return PitchTracePoint(x: time, y: 0.5 - centeredPitch, cents: cents)
            case .vertical:
                return PitchTracePoint(x: 0.5 + centeredPitch, y: time, cents: cents)
            }
        }
    }

    static func cycleCount(in samples: [Double?]) -> Double {
        var previousSide: Int?
        var centerCrossings = 0
        for sample in samples.suffix(recentFrameCount) {
            guard let sample, sample.isFinite else {
                previousSide = nil
                continue
            }
            let side = sample > centerDeadband ? 1 : (sample < -centerDeadband ? -1 : 0)
            guard side != 0 else { continue }
            if let previousSide, side != previousSide {
                centerCrossings += 1
            }
            previousSide = side
        }
        return Double(centerCrossings) / 2
    }
}
