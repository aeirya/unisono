import XCTest

final class PitchDetectorTests: XCTestCase {
    private let detector = PitchDetector()
    private let sampleRate = 44_100.0

    private func tone(_ frequency: Double, amplitude: Double = 0.3) -> [Float] {
        (0..<8_192).map { i in
            Float(amplitude * sin(2 * .pi * frequency * Double(i) / sampleRate))
        }
    }

    func testKnownTones() {
        for frequency in [110.0, 220.0, 440.0, 523.25, 880.0] {
            let result = detector.estimate(samples: tone(frequency), sampleRate: sampleRate)
            XCTAssertNotNil(result, "Failed to detect \(frequency) Hz")
            if let result {
                XCTAssertEqual(result.frequency, frequency, accuracy: 1.5)
                XCTAssertGreaterThan(result.confidence, 0.85)
            }
        }
    }

    func testHarmonicsWithWeakFundamental() {
        let samples: [Float] = (0..<8_192).map { i in
            let phase = 2 * Double.pi * 220 * Double(i) / sampleRate
            let fundamental = 0.04 * sin(phase)
            let second = 0.3 * sin(2 * phase)
            let third = 0.2 * sin(3 * phase)
            return Float(fundamental + second + third)
        }
        let result = detector.estimate(samples: samples, sampleRate: sampleRate)
        XCTAssertNotNil(result)
        if let result { XCTAssertEqual(result.frequency, 220, accuracy: 2) }
    }

    func testSilenceAndVeryQuietAudio() {
        XCTAssertNil(detector.estimate(samples: [Float](repeating: 0, count: 8_192), sampleRate: sampleRate))
        XCTAssertNil(detector.estimate(samples: tone(440, amplitude: 0.001), sampleRate: sampleRate))
    }

    func testUnpitchedNoiseIsRejected() {
        var seed: UInt32 = 12345
        let noise: [Float] = (0..<8_192).map { _ in
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return Float(Double(seed) / Double(UInt32.max) * 0.4 - 0.2)
        }
        XCTAssertNil(detector.estimate(samples: noise, sampleRate: sampleRate))
    }

    func testNoteNamesAndOctaves() {
        XCTAssertEqual(PitchNote.name(for: 440), "A4")
        XCTAssertEqual(PitchNote.name(for: 261.625565), "C4")
        XCTAssertEqual(PitchNote.name(for: 880), "A5")
        XCTAssertEqual(PitchNote.name(for: 110), "A2")
        XCTAssertNil(PitchNote.name(for: 0))
    }

    func testInputLevelMeasuresRMSAndPeak() throws {
        let level = try XCTUnwrap(InputLevel(samples: tone(441, amplitude: 0.5)))
        XCTAssertEqual(level.rmsDBFS, -9.03, accuracy: 0.05)
        XCTAssertEqual(level.peakDBFS, -6.02, accuracy: 0.05)
        XCTAssertEqual(level.range, .good)
    }

    func testInputLevelDistinguishesSilenceAndOverload() throws {
        let silence = try XCTUnwrap(InputLevel(samples: [Float](repeating: 0, count: 8_192)))
        XCTAssertEqual(silence.rmsDBFS, InputLevel.floorDBFS)
        XCTAssertEqual(silence.range, .quiet)
        let loud = try XCTUnwrap(InputLevel(samples: tone(441, amplitude: 0.9)))
        XCTAssertEqual(loud.range, .high)
        let clipped = try XCTUnwrap(InputLevel(samples: [0, -1, 0, 0]))
        XCTAssertEqual(clipped.peakDBFS, 0)
        XCTAssertEqual(clipped.range, .nearClipping)
        XCTAssertNil(InputLevel(samples: []))
    }
}
