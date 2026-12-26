import SwiftUI
import XCTest
@testable import PitchPerfectWatch

@MainActor
private final class SilentOutput: WatchToneOutput {
    var onSilenced: () -> Void = {}
    private(set) var notes: Set<WatchNote> = []
    func sound(_ notes: Set<WatchNote>) { self.notes = notes }
}

final class WatchNoteTests: XCTestCase {
    func testRangesAreInclusiveOctaves() {
        XCTAssertEqual(WatchNote.cToC.map(\.readout),
                       ["C4", "C♯4", "D4", "D♯4", "E4", "F4", "F♯4", "G4", "G♯4", "A4", "A♯4", "B4", "C5"])
        XCTAssertEqual(WatchNote.fToF.first?.readout, "F4")
        XCTAssertEqual(WatchNote.fToF.last?.readout, "F5")
        XCTAssertEqual(WatchNote.fToF.count, 13)
    }

    func testFrequencies() {
        XCTAssertEqual(WatchNote(key: 69).frequency, 440)
        XCTAssertEqual(WatchNote(key: 60).frequency, 261.63, accuracy: 0.01)
    }

    func testSpokenNamesMatchTheOtherApps() {
        XCTAssertEqual(WatchNote(key: 69).spoken, "A, octave 4")
        XCTAssertEqual(WatchNote(key: 61).spoken, "C sharp, D flat, octave 4")
        XCTAssertEqual(WatchNote(key: 70).spoken, "A sharp, B flat, octave 4")
    }
}

final class WatchFaceGeometryTests: XCTestCase {
    /// Every current display, in points.
    private let displays = [CGSize(width: 162, height: 197), CGSize(width: 184, height: 224),
                            CGSize(width: 187, height: 223), CGSize(width: 208, height: 248),
                            CGSize(width: 211, height: 257)]

    func testTheRingFillsTheWidthBelowTheClock() {
        for display in displays {
            let geometry = WatchFaceGeometry(bounds: display)
            let bounds = CGRect(origin: .zero, size: display)
            for index in 0..<13 {
                let center = geometry.cellCenters[index]
                let radius = geometry.cellRadius
                let cell = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
                XCTAssertTrue(bounds.contains(cell), "cell \(index) on \(display)")
                XCTAssertGreaterThan(cell.minY, display.height - display.width, "cell \(index) runs into the clock")
            }
        }
    }

    func testSectorsCoverCellsAndGapsButNotTheHoleOrCorners() {
        let geometry = WatchFaceGeometry(bounds: CGSize(width: 208, height: 248))
        for index in 0..<13 {
            XCTAssertEqual(geometry.cell(at: geometry.cellCenters[index]), index)
            let angle = -Double.pi / 2 + Double(index + 1) * 2 * .pi / 13
            let gap = CGPoint(x: geometry.center.x + geometry.ringRadius * cos(angle),
                              y: geometry.center.y + geometry.ringRadius * sin(angle))
            XCTAssertTrue([index, (index + 1) % 13].contains(geometry.cell(at: gap)))
        }
        XCTAssertNil(geometry.cell(at: geometry.center))
        XCTAssertNil(geometry.cell(at: .zero))
        XCTAssertNil(geometry.cell(at: CGPoint(x: 208, y: 248)))
    }

    func testRangeRowsAreInTheHoleOnly() {
        let geometry = WatchFaceGeometry(bounds: CGSize(width: 208, height: 248))
        XCTAssertEqual(geometry.range(at: CGPoint(x: geometry.rangeLowRect.midX, y: geometry.rangeLowRect.midY)), false)
        XCTAssertEqual(geometry.range(at: CGPoint(x: geometry.rangeHighRect.midX, y: geometry.rangeHighRect.midY)), true)
        XCTAssertNil(geometry.range(at: CGPoint(x: geometry.center.x, y: geometry.center.y - 20)))
        for center in geometry.cellCenters { XCTAssertNil(geometry.range(at: center)) }
        // VoiceOver's readout fills the hole above them.
        XCTAssertFalse(geometry.readoutTarget.intersects(geometry.rangeLowTarget))
        for index in geometry.cellCenters.indices {
            XCTAssertFalse(geometry.readoutTarget.intersects(geometry.cellTarget(index)))
        }
    }
}

@MainActor
final class WatchPitchPipeModelTests: XCTestCase {
    private var output: SilentOutput!
    private var defaults: UserDefaults!
    private var haptics = 0
    private var pending: [@MainActor () -> Void] = []
    private var model: WatchPitchPipeModel!
    private let suite = "WatchPitchPipeModelTests"

    override func setUp() async throws {
        output = SilentOutput()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        haptics = 0
        pending = []
        model = makeModel()
    }

    private func makeModel() -> WatchPitchPipeModel {
        let model = WatchPitchPipeModel(output: output, defaults: defaults, haptic: { [unowned self] in haptics += 1 },
                                        later: { [unowned self] _, work in pending.append(work) })
        model.geometry = WatchFaceGeometry(bounds: CGSize(width: 208, height: 248))
        return model
    }

    private func cell(_ index: Int) -> CGPoint { model.geometry.cellCenters[index] }
    private var highRow: CGPoint { CGPoint(x: model.geometry.rangeHighRect.midX, y: model.geometry.rangeHighRect.midY) }

    func testEachFingerPlaysItsOwnNote() {
        model.touch(1, at: cell(0))
        model.touch(2, at: cell(4))
        XCTAssertEqual(output.notes, [WatchNote(key: 60), WatchNote(key: 64)])
        model.touch(1, at: cell(1))
        XCTAssertEqual(model.sounding, [1, 4])
        XCTAssertEqual(haptics, 3)
        model.lift(1)
        XCTAssertEqual(model.sounding, [4])
        model.liftAll()
        XCTAssertTrue(output.notes.isEmpty)
    }

    func testTwoFingersOnOneNoteReleaseItWithTheSecond() {
        model.touch(1, at: cell(3))
        model.touch(2, at: cell(3))
        XCTAssertEqual(haptics, 1)
        model.lift(1)
        XCTAssertEqual(model.sounding, [3])
        model.lift(2)
        XCTAssertTrue(model.sounding.isEmpty)
    }

    func testSlidingOffTheRingReleasesTheNote() {
        model.touch(1, at: cell(0))
        model.touch(1, at: .zero)
        XCTAssertTrue(model.sounding.isEmpty)
        model.touch(1, at: cell(0))
        XCTAssertTrue(model.sounding.isEmpty, "the finger has to land again")
    }

    func testTheFirstFingerPicksTheRangeAndItIsRemembered() {
        model.touch(1, at: highRow)
        XCTAssertTrue(model.isHighRange)
        model.touch(1, at: cell(0))
        XCTAssertTrue(model.sounding.isEmpty, "a finger on the selector plays nothing")
        model.liftAll()
        XCTAssertEqual(makeModel().notes.first?.readout, "F4")
    }

    func testASecondFingerCannotChangeTheRangeUnderAHeldNote() {
        model.touch(1, at: cell(0))
        model.touch(2, at: highRow)
        XCTAssertFalse(model.isHighRange)
        XCTAssertEqual(model.sounding, [0])
    }

    func testChangingRangeSilencesHeldNotes() {
        model.touch(1, at: cell(0))
        model.selectRange(high: true, ticks: false)
        XCTAssertTrue(output.notes.isEmpty)
        XCTAssertEqual(haptics, 1, "the crown ticks for itself")
        model.touch(1, at: cell(1))
        XCTAssertTrue(output.notes.isEmpty)
    }

    func testAnActivationSoundsForAMomentAndNeverCutsANewerOneShort() {
        model.activate(2)
        model.activate(2)
        XCTAssertEqual(model.sounding, [2])
        pending[0]()
        XCTAssertEqual(model.sounding, [2])
        pending[1]()
        XCTAssertTrue(model.sounding.isEmpty)

        model.activate(5)
        model.touch(1, at: cell(5))
        pending[2]()
        XCTAssertEqual(model.sounding, [5], "the finger took the note over")
    }

    func testLosingTheAudioDarkensTheFace() {
        model.touch(1, at: cell(0))
        output.onSilenced()
        XCTAssertTrue(model.sounding.isEmpty)
    }

    func testReadout() {
        XCTAssertNil(model.readout)
        model.touch(1, at: cell(9))
        XCTAssertEqual(model.readout, .init(names: "A4", detail: "440.0 Hz"))
        model.touch(2, at: cell(2))
        XCTAssertEqual(model.readout, .init(names: "D4 A4", detail: "PERFECT 5TH"))
        model.touch(3, at: cell(6))
        XCTAssertEqual(model.readout, .init(names: "D4 F♯4 A4", detail: "3 NOTES"))
        model.touch(4, at: cell(0))
        XCTAssertEqual(model.readout, .init(names: "C4 D4 F♯4 A4", detail: "BARBERSHOP!", isChord: true))
    }

    func testVoiceOverHearsTheReadout() {
        XCTAssertEqual(model.spokenReadout, "No notes")
        model.touch(1, at: cell(9))
        XCTAssertEqual(model.spokenReadout, "A, octave 4, 440.0 hertz")
        model.touch(2, at: cell(2))
        XCTAssertEqual(model.spokenReadout, "D, octave 4, A, octave 4, perfect 5th")
    }

    /// Set TEST_RUNNER_WATCH_FACE_DIR to write the face's states as pictures.
    func testTheFaceDrawsItsStates() throws {
        let directory = ProcessInfo.processInfo.environment["WATCH_FACE_DIR"].map { URL(filePath: $0) }
        let states: [(String, Bool, [Int])] = [("idle", false, []), ("one-note", false, [9]), ("interval", false, [0, 7]),
                                               ("chord", false, [0, 4, 7, 10]), ("high-range", true, [1])]
        var pictures: Set<Data> = []
        for (name, high, cells) in states {
            model.selectRange(high: high)
            for index in cells { model.touch(index, at: cell(index)) }
            let renderer = ImageRenderer(content: WatchFaceView(model: model).frame(width: 208, height: 248))
            renderer.scale = 2
            let picture = try XCTUnwrap(renderer.uiImage?.pngData())
            pictures.insert(picture)
            try directory.map { try picture.write(to: $0.appending(path: "\(name).png")) }
            model.liftAll()
        }
        XCTAssertEqual(pictures.count, states.count)
    }
}

final class ToneBankTests: XCTestCase {
    private func render(_ bank: ToneBank, _ count: Int) -> [Float] {
        var samples = [Float](repeating: 0, count: count)
        // In the slices an audio unit asks for.
        for start in stride(from: 0, to: count, by: 512) {
            samples.withUnsafeMutableBufferPointer {
                bank.render(min(512, count - start), into: $0.baseAddress! + start)
            }
        }
        return samples
    }

    func testANoteSoundsAtItsFrequencyThenFadesOut() {
        let bank = ToneBank()
        XCTAssertTrue(render(bank, 512).allSatisfy { $0 == 0 })
        bank.sound([WatchNote(key: 69)])
        let samples = render(bank, 44_100)
        let rises = zip(samples, samples.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        XCTAssertEqual(Double(rises), 440, accuracy: 1)
        XCTAssertEqual(samples.max() ?? 0, 0.9, accuracy: 0.001)
        bank.sound([])
        XCTAssertTrue(bank.isSilent)
        let tail = render(bank, 1024)
        XCTAssertNotEqual(tail[10], 0, "the note ramps down rather than clicking")
        XCTAssertTrue(tail.suffix(512).allSatisfy { $0 == 0 })
    }

    func testAChordStaysWithinFullScale() {
        let bank = ToneBank()
        bank.sound([WatchNote(key: 60)])
        var samples = render(bank, 4096)
        bank.sound(Set([60, 64, 67, 70].map(WatchNote.init)))
        samples += render(bank, 44_100)
        bank.sound(Set([60, 64].map(WatchNote.init)))
        samples += render(bank, 4096)
        XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 1, 1)
        XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.5)
    }
}
