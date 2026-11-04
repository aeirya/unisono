import Foundation

enum PitchNote {
    private static let names = ["C", "C♯", "D", "D♯", "E", "F",
                                "F♯", "G", "G♯", "A", "A♯", "B"]

    static func name(for frequency: Double) -> String? {
        guard frequency.isFinite, frequency > 0 else { return nil }
        let semitone = 69 + 12 * log2(frequency / 440)
        guard semitone.isFinite, semitone >= 0, semitone <= 127 else { return nil }
        let midi = Int(semitone.rounded())
        return "\(names[midi % 12])\(midi / 12 - 1)"
    }
}
