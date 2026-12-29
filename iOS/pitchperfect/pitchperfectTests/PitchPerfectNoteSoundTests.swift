//
//  PitchPerfectNoteSoundTests.swift
//  pitchperfectTests
//
//  The Sound setting (docs/pitchperfect-note-sounds.md): the instrument
//  tuning table, the MIDI player's sampler pool, the setting and its sync,
//  the Settings row and list, and the widget's instruments.
//

import AVFoundation
import SwiftUI
import UIKit
import XCTest
@testable import pitchperfect

/// A sampler that records what it was asked to do.
private final class FakeSampler: NoteSampler {
    let index: Int
    var loads: [Int] = []
    var started: [InstrumentNote] = []
    var stopped: [Int] = []
    /// What happened, in order: "load", "start", "stop", "silence".
    var events: [String] = []
    var failsToLoad = false
    /// Advanced by the test, as the render thread would.
    var renderCount = 0
    init(index: Int) { self.index = index }

    func load(program: Int) throws {
        if failsToLoad { throw CocoaError(.fileReadCorruptFile) }
        loads.append(program)
        events.append("load")
    }
    func start(_ note: InstrumentNote) { started.append(note); events.append("start") }
    func stop(key: Int) { stopped.append(key); events.append("stop") }
    func silence() { events.append("silence") }
}

private final class FakeHost: NoteSamplerHost {
    var samplers: [FakeSampler] = []
    var runs = 0
    var stops = 0
    var isRunning = false
    var onNeedsRestart: (() -> Void)?
    /// No sampler can be made (the sound bank is missing).
    var refusesSamplers = false
    var releaseRequests = 0
    var releaseChecks = 0

    func makeSampler() -> NoteSampler? {
        guard !refusesSamplers else { return nil }
        let sampler = FakeSampler(index: samplers.count)
        samplers.append(sampler)
        return sampler
    }
    func ensureRunning() { runs += 1 }
    func stopOutput() { stops += 1 }
    func requestSessionRelease() { releaseRequests += 1 }
    func releaseSessionIfIdle() { releaseChecks += 1 }
}

private let tableJSON = """
{
 "firstKey": 24, "lastKey": 27,
 "ios": {
  "0": {"gainDb": -8.6, "correctionCents": [1.0, 2.0, 3.0, 4.0]},
  "19": {"gainDb": 8.3, "correctionCents": [-5.0, null, 0.5, 7.0]},
  "11": {"gainDb": 20.0, "correctionCents": [0, 0, 0, 0]},
  "20": {"gainDb": 10.5, "correctionCents": [-1.5, 1.5, 2.5, null]},
  "21": {"gainDb": 7.4, "correctionCents": [null, 0.0, 0.0, null]},
  "22": {"gainDb": 11.2, "correctionCents": [null, null, 3.0, null]}
 },
 "android": {}
}
"""

final class InstrumentTuningTests: XCTestCase {
    private func table() throws -> InstrumentTuning {
        try InstrumentTuning(data: Data(tableJSON.utf8))
    }

    func testANoteTakesItsKeysCorrectionAndItsInstrumentsGain() throws {
        let note = try XCTUnwrap(table().note(program: 19, key: 26, referencePitch: 440))
        XCTAssertEqual(note, InstrumentNote(program: 19, key: 26, pitchCents: 0.5, gainDb: 8.3))
    }

    func testTheTuningAddsItsOffsetFromA440() throws {
        let note = try XCTUnwrap(table().note(program: 19, key: 27, referencePitch: 430))
        XCTAssertEqual(note.pitchCents, 1200 * log2(430.0 / 440) + 7, accuracy: 1e-9)
    }

    func testKeysOutsideTheTableUseTheNearestEnd() throws {
        let low = try XCTUnwrap(table().note(program: 19, key: 12, referencePitch: 440))
        XCTAssertEqual(low.pitchCents, -5)
        XCTAssertEqual(low.key, 12, "the key itself still plays")
        let high = try XCTUnwrap(table().note(program: 0, key: 100, referencePitch: 440))
        XCTAssertEqual(high.pitchCents, 4)
    }

    func testASilentKeyPlaysThePiano() throws {
        let note = try XCTUnwrap(table().note(program: 19, key: 25, referencePitch: 440))
        XCTAssertEqual(note, InstrumentNote(program: 0, key: 25, pitchCents: 2, gainDb: -8.6))
    }

    func testASilentFreeReedKeyPlaysTheReedOrganWhereItSounds() throws {
        // Harmonica and accordion fall back to the reed organ, the nearest
        // sound to a pitch pipe's reed.
        XCTAssertEqual(try table().note(program: 22, key: 24, referencePitch: 440),
                       InstrumentNote(program: 20, key: 24, pitchCents: -1.5, gainDb: 10.5))
        XCTAssertEqual(try table().note(program: 21, key: 24, referencePitch: 440)?.program, 20)
        XCTAssertEqual(try table().note(program: 22, key: 26, referencePitch: 440)?.program, 22)
    }

    func testAKeyNeitherTheFreeReedNorTheReedOrganSoundsPlaysThePiano() throws {
        XCTAssertEqual(try table().note(program: 22, key: 27, referencePitch: 440),
                       InstrumentNote(program: 0, key: 27, pitchCents: 4, gainDb: -8.6))
        XCTAssertEqual(try table().note(program: 21, key: 27, referencePitch: 440)?.program, 0)
        XCTAssertEqual(try table().note(program: 20, key: 27, referencePitch: 440)?.program, 0,
                       "the reed organ's own silent keys play the piano")
    }

    func testGainStopsAtTheSamplersLimitAndUnknownProgramsDontPlay() throws {
        XCTAssertEqual(try table().note(program: 11, key: 24, referencePitch: 440)?.gainDb, 12)
        XCTAssertNil(try table().note(program: 73, key: 24, referencePitch: 440))
    }

    func testATableWithTheWrongNumberOfKeysIsRejected() {
        let bad = tableJSON.replacingOccurrences(of: "[1.0, 2.0, 3.0, 4.0]", with: "[1.0]")
        XCTAssertThrowsError(try InstrumentTuning(data: Data(bad.utf8)))
    }

    func testTheBundledTableCoversEveryInstrumentAndKey() throws {
        let table = try XCTUnwrap(InstrumentTuning.bundled)
        XCTAssertEqual(table.firstKey, 24)
        XCTAssertEqual(table.lastKey, 107)
        let programs = Set(DPNoteSound.instruments().map { Int(DPNoteSound.program(forSound: $0)) })
        XCTAssertEqual(Set(table.instruments.keys), programs)
        for (program, instrument) in table.instruments {
            XCTAssertEqual(instrument.correctionCents.count, 84, "program \(program)")
            // GeneralUser GS sounds every key of every instrument on iOS.
            XCTAssertFalse(instrument.correctionCents.contains { $0 == nil }, "program \(program)")
            XCTAssertLessThan(instrument.correctionCents.compactMap { $0 }.map(abs).max() ?? 0, 50)
        }
    }

    func testTheSoundBankShipsInTheApp() {
        XCTAssertNotNil(Bundle.main.url(forResource: "PitchPerfectInstruments", withExtension: "sf2"))
    }
}

final class MIDINotePlayerTests: XCTestCase {
    private var host: FakeHost!
    private var clock: TimeInterval = 100
    private var player: MIDINotePlayer!

    override func setUpWithError() throws {
        host = FakeHost()
        clock = 100
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, now: { [unowned self] in clock }, deliver: { $0() })
        DPNote.referencePitch = 440
    }

    override func tearDown() {
        DPNote.instrumentPlayer = nil
        DPNote.sound = DPNoteSoundPitchPipe
        DPNote.referencePitch = 440
        super.tearDown()
    }

    /// The A440 frequency of MIDI key `key`.
    private func frequency(_ key: Int) -> Double { 440 * pow(2, Double(key - 69) / 12) }

    func testStoppedInstrumentTokenIsReleased() throws {
        let note = DPNote(friendlyName: "A", octave: 4, accidental: DPNote.c4().accidental, frequency: 440)!
        weak var observed: MIDINotePlayer.Token?
        try autoreleasepool {
            let token = try XCTUnwrap(player.startNote(note, sound: "organ") as? MIDINotePlayer.Token)
            observed = token
            player.stopNote(token)
        }
        XCTAssertNil(observed)
    }

    func testEachSoundingNoteGetsASamplerOfItsOwn() throws {
        let first = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        let second = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(26)))
        XCTAssertEqual(host.samplers.count, 2)
        XCTAssertEqual(host.samplers.map(\.loads), [[19], [19]])
        XCTAssertEqual(host.samplers[0].started, [InstrumentNote(program: 19, key: 24, pitchCents: -5, gainDb: 8.3)])
        XCTAssertEqual(host.samplers[1].started.map(\.key), [26])
        XCTAssertEqual(host.runs, 2, "the output is started (or kept) running for each note")
        player.stopNote(first)
        player.stopNote(second)
        XCTAssertEqual(host.samplers.map(\.stopped), [[24], [26]])
        player.stopNote(first)
        XCTAssertEqual(host.samplers[0].stopped, [24], "a second stop does nothing")
    }

    func testASamplerIsReusedOnlyOnceItsReleaseHasFinished() throws {
        let note = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        player.stopNote(note)
        clock += 1
        _ = player.start(sound: "organ", a440Frequency: frequency(26))
        XCTAssertEqual(host.samplers.count, 2, "the first is still releasing")
        clock += MIDINotePlayer.releaseTime
        _ = player.start(sound: "organ", a440Frequency: frequency(27))
        XCTAssertEqual(host.samplers.count, 2)
        XCTAssertEqual(host.samplers[0].started.map(\.key), [24, 27])
        XCTAssertEqual(host.samplers[0].loads, [19], "already loaded with the organ")
    }

    func testAnIdleSamplerWithTheRightInstrumentIsPreferred() throws {
        let piano = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)))
        let organ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        player.stopNote(piano)
        player.stopNote(organ)
        clock += 10
        _ = player.start(sound: "organ", a440Frequency: frequency(27))
        XCTAssertEqual(host.samplers[1].started.map(\.key), [24, 27])
        XCTAssertEqual(host.samplers[0].started.count, 1)
    }

    func testAChangeOfInstrumentReloadsTheSampler() throws {
        let organ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        player.stopNote(organ)
        clock += 10
        _ = player.start(sound: "piano", a440Frequency: frequency(24))
        XCTAssertEqual(host.samplers.count, 1)
        XCTAssertEqual(host.samplers[0].loads, [19, 0])
    }

    func testTheSilentKeysFallBackToThePianosSampler() throws {
        _ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(25)))
        XCTAssertEqual(host.samplers[0].loads, [0])
        XCTAssertEqual(host.samplers[0].started.first?.program, 0)
    }

    func testThePoolHoldsThirteenAndThenTheLongestSoundingNoteGivesWay() throws {
        var tokens: [MIDINotePlayer.Token] = []
        for _ in 0..<MIDINotePlayer.maximumVoices {
            tokens.append(try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24))))
            clock += 0.01
        }
        XCTAssertEqual(host.samplers.count, 13)
        _ = player.start(sound: "piano", a440Frequency: frequency(27))
        XCTAssertEqual(host.samplers.count, 13)
        XCTAssertEqual(host.samplers[0].stopped, [24], "the first note gave up its sampler")
        XCTAssertEqual(host.samplers[0].started.map(\.key), [24, 27])
        player.stopNote(tokens[0])
        XCTAssertEqual(host.samplers[0].stopped, [24], "and its own stop no longer reaches it")
    }

    func testPreparingWarmsTwoSamplersAndLeavesSoundingAndReleasingOnesAlone() throws {
        player.prepare(sound: "organ")
        XCTAssertEqual(host.samplers.map(\.loads), [[19], [19]], "two samplers are made ready")
        player.prepare(sound: "organ")
        XCTAssertEqual(host.samplers.count, 2, "already warm")
        let note = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        _ = player.start(sound: "organ", a440Frequency: frequency(26))
        player.stopNote(note)
        player.prepare(sound: "flute")
        XCTAssertEqual(host.samplers.map(\.loads), [[19], [19], [73], [73]],
                       "the releasing and the sounding sampler keep the organ; two new ones take the flute")
        XCTAssertEqual(player.voiceStates.map(\.sounding), [false, true, false, false])
        clock += 10
        player.prepare(sound: "piano")
        XCTAssertEqual(host.samplers.map(\.loads), [[19, 0], [19], [73, 0], [73]],
                       "only two samplers load, however many are idle")
        player.prepare(sound: "square")
        XCTAssertEqual(host.samplers.count, 4, "a wave loads nothing")
    }

    func testANoteAskedForWhilePreparingStartsAfterTheFirstLoad() throws {
        var queue: [() -> Void] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { queue.append($0) }, now: { [unowned self] in clock })
        player.prepare(sound: "organ")
        _ = player.start(sound: "organ", a440Frequency: frequency(24))
        queue.removeFirst()()
        XCTAssertEqual(host.samplers.count, 1, "one sampler loads per queued block")
        queue.removeFirst()()
        XCTAssertEqual(host.samplers[0].started.map(\.key), [24], "the note didn't wait for the second load")
        while !queue.isEmpty { queue.removeFirst()() }
        XCTAssertEqual(host.samplers.map(\.loads), [[19], [19]])
    }

    func testAReleasingOrStolenSamplerIsSilencedBeforeItsNextNote() throws {
        var tokens: [MIDINotePlayer.Token] = []
        for key in [24, 26] {
            tokens.append(try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(key))))
        }
        player.stopNote(tokens[0])
        clock += MIDINotePlayer.releaseTime + 1
        _ = player.start(sound: "piano", a440Frequency: frequency(27))
        XCTAssertEqual(host.samplers[0].events, ["load", "start", "stop", "start"],
                       "a sampler whose release is over isn't silenced")
        for _ in 0..<(MIDINotePlayer.maximumVoices - 2) {
            _ = player.start(sound: "piano", a440Frequency: frequency(24))
        }
        _ = player.start(sound: "piano", a440Frequency: frequency(25))
        XCTAssertEqual(host.samplers[1].events, ["load", "start", "stop", "silence", "start"],
                       "the longest-sounding note is stopped and cut before its sampler is retuned")
    }

    func testAFallbackToAStillReleasingSamplerCutsItsTail() throws {
        var tokens: [MIDINotePlayer.Token] = []
        for _ in 0..<MIDINotePlayer.maximumVoices {
            tokens.append(try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24))))
        }
        tokens.forEach { player.stopNote($0) }
        clock += 0.1
        _ = player.start(sound: "piano", a440Frequency: frequency(26))
        XCTAssertEqual(host.samplers[0].events.suffix(2), ["silence", "start"])
    }

    func testTheOutputStopsOnceEveryReleaseHasFinished() throws {
        var later: [(TimeInterval, () -> Void)] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, performAfter: { later.append(($0, $1)) },
                                now: { [unowned self] in clock })
        let first = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)))
        let second = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(26)))
        XCTAssertTrue(player.isSounding)
        player.stopNote(first)
        XCTAssertEqual(later.map(\.0), [MIDINotePlayer.releaseTime + 0.25])
        clock += MIDINotePlayer.releaseTime + 0.25
        later.removeFirst().1()
        XCTAssertEqual(host.stops, 0, "a note still sounds")
        player.stopNote(second)
        let check = later.removeFirst().1
        clock += 0.5
        check()
        XCTAssertEqual(host.stops, 0, "the second release isn't over")
        XCTAssertTrue(player.isSounding)
        clock += MIDINotePlayer.releaseTime
        check()
        XCTAssertEqual(host.stops, 1)
        XCTAssertFalse(player.isSounding)
    }

    func testTheOutputStopsWhenNothingIsLeftSounding() throws {
        var later: [() -> Void] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, performAfter: { later.append($1) },
                                now: { [unowned self] in clock })
        let note = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)))
        player.stopNote(note)
        clock += MIDINotePlayer.releaseTime + 0.25
        later.removeFirst()()
        XCTAssertEqual(host.stops, 1)
        XCTAssertFalse(player.isSounding)
        _ = player.start(sound: "piano", a440Frequency: frequency(24))
        XCTAssertEqual(host.runs, 2, "the next note starts the output again")
    }

    /// The first-tap bug: a note on a sampler whose instrument loaded while the
    /// output was rendering was silent, because AUSampler drops a note-on that
    /// arrives before its next render. The note now waits for two renders.
    func testANoteOnASamplerLoadedWhileTheOutputRunsWaitsForItToRender() throws {
        var later: [(TimeInterval, () -> Void)] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, performAfter: { later.append(($0, $1)) },
                                now: { [unowned self] in clock })
        host.isRunning = true
        _ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        let sampler = host.samplers[0]
        XCTAssertEqual(sampler.events, ["load"], "no note-on yet")
        XCTAssertEqual(later.map(\.0), [MIDINotePlayer.renderPollInterval])
        sampler.renderCount = 1
        later.removeFirst().1()
        XCTAssertEqual(sampler.events, ["load"], "one render isn't enough")
        sampler.renderCount = 2
        later.removeFirst().1()
        XCTAssertEqual(sampler.events, ["load", "start"])
        XCTAssertTrue(later.isEmpty)

        // Once it has rendered, the loaded sampler's next note starts at once.
        clock += 10
        _ = player.start(sound: "organ", a440Frequency: frequency(26))
        XCTAssertEqual(host.samplers.count, 2)
        XCTAssertEqual(host.samplers[1].events, ["load"], "a new sampler loaded while running waits too")
    }

    func testASamplerLoadedWhileTheOutputIsStoppedStartsItsNoteAtOnce() throws {
        host.isRunning = false
        _ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        XCTAssertEqual(host.samplers[0].events, ["load", "start"])
    }

    func testAPreparedSamplerThatHasRenderedPlaysItsFirstNoteAtOnce() throws {
        host.isRunning = true
        player.prepare(sound: "organ")
        host.samplers.forEach { $0.renderCount = 5 }
        _ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        XCTAssertEqual(host.samplers[0].events, ["load", "start"])
    }

    func testANoteReleasedWhileWaitingToRenderStillSoundsThenStops() throws {
        var later: [(TimeInterval, () -> Void)] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, performAfter: { later.append(($0, $1)) },
                                now: { [unowned self] in clock })
        host.isRunning = true
        let note = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        player.stopNote(note)
        let sampler = host.samplers[0]
        XCTAssertTrue(sampler.stopped.isEmpty)
        clock += 0.02
        sampler.renderCount = 2
        later.removeFirst().1()
        XCTAssertEqual(sampler.events, ["load", "start", "stop"],
                       "a quick tap is heard: it starts, then its stop applies")
    }

    func testAWaitingNoteStartsAnywayIfTheSamplerNeverRenders() throws {
        var later: [(TimeInterval, () -> Void)] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, performAfter: { later.append(($0, $1)) },
                                now: { [unowned self] in clock })
        host.isRunning = true
        _ = try XCTUnwrap(player.start(sound: "organ", a440Frequency: frequency(24)))
        var checks = 0
        while !later.isEmpty, checks < 100 {
            later.removeFirst().1()
            checks += 1
        }
        XCTAssertEqual(checks, MIDINotePlayer.renderPollLimit)
        XCTAssertEqual(host.samplers[0].events, ["load", "start"])
    }

    func testANoteThatStartedLateIsStoppedAsLateSoATimedNoteKeepsItsLength() throws {
        var queue: [() -> Void] = []
        var later: [(TimeInterval, () -> Void)] = []
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { queue.append($0) }, performAfter: { later.append(($0, $1)) },
                                now: { [unowned self] in clock })
        let note = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)))
        clock += 0.4 // a load ahead of it took this long
        queue.removeFirst()()
        clock += 1
        player.stopNote(note)
        queue.removeFirst()()
        XCTAssertTrue(host.samplers[0].stopped.isEmpty)
        XCTAssertEqual(later.first?.0 ?? 0, 0.4, accuracy: 0.001)
        later.removeFirst().1()
        XCTAssertEqual(host.samplers[0].stopped, [24])
    }

    func testAnInstrumentThatWontLoadStaysSilentAndSaysSo() throws {
        player.prepare(sound: "organ")
        host.samplers.forEach { $0.failsToLoad = true }
        var ended: [Bool] = []
        _ = player.start(sound: "piano", a440Frequency: frequency(24)) { ended.append($0) }
        XCTAssertTrue(host.samplers.allSatisfy { $0.started.isEmpty })
        XCTAssertEqual(ended, [true], "the owner hears the note failed, so it can fall back")
    }

    func testANoteWithNoSamplerToPlayOnSaysItFailed() throws {
        host.refusesSamplers = true
        var ended: [Bool] = []
        let token = player.start(sound: "organ", a440Frequency: frequency(24)) { ended.append($0) }
        XCTAssertNotNil(token)
        XCTAssertEqual(ended, [true])
    }

    func testANoteWhoseSamplerIsTakenTellsItsOwner() throws {
        var ended: [Int: [Bool]] = [:]
        for index in 0..<MIDINotePlayer.maximumVoices {
            _ = player.start(sound: "piano", a440Frequency: frequency(24)) { ended[index, default: []].append($0) }
            clock += 0.01
        }
        XCTAssertTrue(ended.isEmpty)
        _ = player.start(sound: "piano", a440Frequency: frequency(27))
        XCTAssertEqual(ended, [0: [false]], "only the longest-sounding note gave way, and it wasn't a failure")
    }

    func testAStoppedNoteDoesntReportEnding() throws {
        var ended: [Bool] = []
        let token = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)) { ended.append($0) })
        player.stopNote(token)
        clock += 5
        _ = player.start(sound: "piano", a440Frequency: frequency(25))
        XCTAssertTrue(ended.isEmpty)
    }

    func testWithoutAnEngineOrForAWaveNothingStarts() throws {
        let silent = MIDINotePlayer(host: nil, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)), perform: { $0() })
        XCTAssertNil(silent.start(sound: "organ", a440Frequency: 440))
        XCTAssertNil(player.start(sound: "sine", a440Frequency: 440))
        XCTAssertNil(player.start(sound: "pitchPipe", a440Frequency: 440))
    }

    func testMakingAndLoadingSamplersDoesntBuildTheEnginesOutput() throws {
        let engine = SamplerEngine()
        let sampler = try XCTUnwrap(engine.makeSampler())
        try sampler.load(program: 19)
        XCTAssertFalse(engine.outputConnected, "launch and preloading leave the output unbuilt")
    }

    func testTheOutputRestartsAfterAnInterruptionOnlyWhileSomethingSounds() throws {
        host.onNeedsRestart?()
        XCTAssertEqual(host.runs, 0, "idle: the next note starts the output")
        let token = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)))
        let runs = host.runs
        host.onNeedsRestart?()
        XCTAssertEqual(host.runs, runs + 1, "a sounding note gets its output back")
        player.stopNote(token)
        clock += 0.5
        host.onNeedsRestart?()
        XCTAssertEqual(host.runs, runs + 2, "and so does a release still playing")
        clock += MIDINotePlayer.releaseTime
        host.onNeedsRestart?()
        XCTAssertEqual(host.runs, runs + 2)
    }

    func testTheSessionIsGivenUpOnlyOnceNothingSounds() throws {
        let token = try XCTUnwrap(player.start(sound: "piano", a440Frequency: frequency(24)))
        player.releaseSessionWhenIdle()
        XCTAssertEqual(host.releaseRequests, 1, "the widget's request is remembered")
        XCTAssertEqual(host.releaseChecks, 0, "but a note still sounds")
        player.stopNote(token)
        player.releaseSessionIfIdle()
        XCTAssertEqual(host.releaseChecks, 0, "its release still plays")
        clock += MIDINotePlayer.releaseTime
        player.releaseSessionIfIdle()
        XCTAssertEqual(host.releaseChecks, 1, "the last pitch pipe note stopping gives it up")
    }

    func testAPlayingNoteWhoseSamplerIsTakenStopsAndRedraws() throws {
        DPNote.instrumentPlayer = player
        DPNote.sound = "piano"
        let first = DPNote(friendlyName: "C", octave: 1, accidental: DPNote.c4().accidental, frequency: frequency(24))!
        first.play()
        XCTAssertTrue(first.isPlaying)
        let redraw = expectation(forNotification: .DPNotePlayingDidChange, object: first)
        var others: [DPNote] = []
        for _ in 1...MIDINotePlayer.maximumVoices {
            clock += 0.01
            let note = DPNote(friendlyName: "D", octave: 1, accidental: DPNote.c4().accidental, frequency: frequency(26))!
            note.play()
            others.append(note)
        }
        wait(for: [redraw], timeout: 1)
        XCTAssertFalse(first.isPlaying, "its sampler went to a newer note")
        XCTAssertTrue(others.allSatisfy(\.isPlaying))
        (others + [first]).forEach { $0.stop() }
    }

    func testANoteWhoseInstrumentFailsLaterFallsBackToThePitchPipeVoice() throws {
        // As in the app: the player reports on the main queue, after startNote
        // has handed the note its token.
        host.refusesSamplers = true
        player = MIDINotePlayer(host: host, tuning: try InstrumentTuning(data: Data(tableJSON.utf8)),
                                perform: { $0() }, now: { [unowned self] in clock })
        DPNote.instrumentPlayer = player
        DPNote.sound = "organ"
        let note = DPNote(friendlyName: "A", octave: 4, accidental: DPNote.c4().accidental, frequency: 440)!
        let redraw = expectation(forNotification: .DPNotePlayingDidChange, object: note)
        note.play()
        wait(for: [redraw], timeout: 2)
        XCTAssertTrue(note.isPlaying, "it sounds in the pitch pipe voice instead of silently")
        XCTAssertTrue(host.samplers.isEmpty)
        note.stop()
        XCTAssertFalse(note.isPlaying)
    }

    func testANoteWhoseInstrumentFailsAtOncePlaysThePitchPipeVoiceAtOnce() throws {
        host.refusesSamplers = true
        DPNote.instrumentPlayer = player
        DPNote.sound = "organ"
        let note = DPNote(friendlyName: "A", octave: 4, accidental: DPNote.c4().accidental, frequency: 440)!
        XCTAssertNil(player.startNote(note, sound: "organ"), "no token for a note that can't play")
        note.play()
        XCTAssertTrue(note.isPlaying)
        note.stop()
        XCTAssertFalse(note.isPlaying)
    }

    func testANotePlaysThroughThePlayerAtItsKeyAndTuning() throws {
        let bundled = try XCTUnwrap(InstrumentTuning.bundled)
        let host = FakeHost()
        let player = MIDINotePlayer(host: host, tuning: bundled, perform: { $0() })
        DPNote.instrumentPlayer = player
        DPNote.sound = "choir"
        DPNote.referencePitch = 442
        let c4 = try XCTUnwrap(DPNote(friendlyName: "C", octave: 4, accidental: DPNote.c4().accidental, frequency: DPNote.c4().frequency))
        c4.play()
        XCTAssertTrue(c4.isPlaying)
        let started = try XCTUnwrap(host.samplers.first?.started.first)
        let correction = try XCTUnwrap(bundled.instruments[52]?.correctionCents[60 - 24] ?? nil)
        XCTAssertEqual(started.program, 52)
        XCTAssertEqual(started.key, 60)
        XCTAssertEqual(started.pitchCents, 1200 * log2(442.0 / 440) + correction, accuracy: 1e-9)
        c4.stop()
        XCTAssertEqual(host.samplers.first?.stopped, [60])
    }
}

@MainActor
final class NoteSoundSettingTests: PitchPerfectTestCase {
    func testThePitchPipeIsTheDefault() {
        XCTAssertEqual(DPSettingsModel.sharedInstance.noteSound, "pitchPipe")
        UserDefaults.standard.removeObject(forKey: "depollsoft.pitchperfect.NoteSound")
        XCTAssertEqual(DPSettingsModel.sharedInstance.noteSound, "pitchPipe")
        XCTAssertEqual(SettingsModel(account: AccountService(isSignedIn: { false }, userDescription: { "" }, signOut: {}, deleteAccount: { _ in })).noteSound, "pitchPipe")
    }

    func testChoosingASoundStoresItAndTellsTheNotesAndTheWidget() {
        let widgetSound = WidgetSoundState.sound
        defer { WidgetSoundState.set(widgetSound) }
        DPSettingsModel.sharedInstance.noteSound = "strings"
        XCTAssertEqual(UserDefaults.standard.string(forKey: "depollsoft.pitchperfect.NoteSound"), "strings")
        XCTAssertEqual(DPNote.sound, "strings")
        XCTAssertEqual(WidgetSoundState.sound, "strings")
    }

    func testAnUnknownSoundIsRefusedAndAStoredOneReadsAsThePitchPipe() {
        DPSettingsModel.sharedInstance.noteSound = "square"
        DPSettingsModel.sharedInstance.noteSound = "theremin"
        XCTAssertEqual(DPSettingsModel.sharedInstance.noteSound, "square")
        UserDefaults.standard.set("kazoo", forKey: "depollsoft.pitchperfect.NoteSound")
        XCTAssertEqual(DPSettingsModel.sharedInstance.noteSound, "pitchPipe")
    }

    func testASyncedSoundIsAppliedAndOneThisVersionDoesntKnowPlaysThePitchPipe() {
        let settings = DPSettingsModel.sharedInstance
        settings.applyRemote(wakeLock: nil, toggleNotes: nil, referencePitch: nil, noteSound: "choir")
        XCTAssertEqual(settings.noteSound, "choir")
        XCTAssertEqual(DPNote.sound, "choir")
        settings.applyRemote(wakeLock: nil, toggleNotes: nil, referencePitch: nil, noteSound: "theremin")
        XCTAssertEqual(settings.noteSound, "pitchPipe")
        XCTAssertEqual(DPNote.sound, "pitchPipe")
    }

    func testThePickersSectionsAndLabels() {
        let sections = DPSettingsModel.noteSoundSections
        XCTAssertEqual(sections.map(\.title), [nil, "Sustained", "Waves", "Plucked & Struck"])
        XCTAssertEqual(sections[1].sounds.first, "organ", "sustained instruments come first")
        XCTAssertEqual(sections[3].sounds, ["piano", "electricPiano", "harpsichord", "vibraphone", "guitar", "harp"])
        XCTAssertEqual(sections.flatMap(\.sounds), DPNoteSound.allSounds())
        XCTAssertEqual(DPSettingsModel.noteSoundLabel("pitchPipe"), "Pitch Perfect (Loud)")
        XCTAssertEqual(DPSettingsModel.noteSoundLabel("electricPiano"), "Electric Piano")
        for sound in DPNoteSound.allSounds() {
            XCTAssertNotEqual(DPSettingsModel.noteSoundLabel(sound), sound, sound)
        }
    }

    func testChoosingASoundInSettingsPlaysAPreview() {
        var played: [String] = []
        var stops = 0
        let model = SettingsModel(account: AccountService(isSignedIn: { false }, userDescription: { "" }, signOut: {}, deleteAccount: { _ in }),
                                  preview: SoundPreview(play: { played.append($0) }, stop: { stops += 1 }))
        model.chooseNoteSound("vibraphone")
        XCTAssertEqual(model.noteSound, "vibraphone")
        XCTAssertEqual(played, ["vibraphone"])
        model.stopPreview()
        XCTAssertEqual(stops, 1)
    }

    func testTheSoundRowShowsTheChoiceAndOpensTheList() throws {
        DPSettingsModel.sharedInstance.noteSound = "organ"
        let app = try launch()
        app.ui.tap(id: "gearshape")
        settle { app.sheet.exists(id: "settings.sound") }
        XCTAssertEqual(app.sheet.label(id: "settings.sound"), "Sound")
        XCTAssertEqual(app.sheet.value(id: "settings.sound"), "Organ")
        XCTAssertEqual(SettingsModel.soundDetail, "How every note sounds", "matches Android's detail")
        app.sheet.tap(id: "settings.sound")
        settle { app.navigationTitles.contains("Sound") && app.sheet.exists(id: "sound.strings") }
        XCTAssertTrue(app.sheet.isSelected(id: "sound.organ"))
        XCTAssertFalse(app.sheet.isSelected(id: "sound.pitchPipe"))
        // The later headings can be below the fold on a small phone;
        // PitchPerfectListScrollingTests scrolls there.
        for header in ["Sustained"] {
            XCTAssertTrue(app.sheet.exists(label: header), header)
        }
        XCTAssertEqual(app.sheet.label(id: "sound.pitchPipe"), "Pitch Perfect (Loud)")
        app.sheet.tap(id: "sound.strings")
        settle { app.sheet.isSelected(id: "sound.strings") }
        XCTAssertEqual(DPSettingsModel.sharedInstance.noteSound, "strings")
        XCTAssertFalse(app.sheet.isSelected(id: "sound.organ"))
        XCTAssertTrue(app.navigationTitles.contains("Sound"), "choosing stays on the list")
        app.resetSettings()
    }

    /// The Tuning row shows the frequency alone, as a measurement; the
    /// historical names stay in its menu and in what VoiceOver reads.
    func testTheTuningRowShowsTheFrequencyAndReadsItsName() throws {
        XCTAssertEqual(SettingsModel.tuningValue(440), "440 Hz")
        XCTAssertEqual(SettingsModel.tuningAccessibilityValue(415), "415 Hz, Baroque")
        XCTAssertEqual(SettingsModel.tuningAccessibilityValue(442), "442 Hz")
        DPSettingsModel.sharedInstance.referencePitch = 440
        defer { DPSettingsModel.sharedInstance.referencePitch = 440 }
        let app = try launch()
        app.ui.tap(id: "gearshape")
        settle { app.sheet.exists(id: "settings.tuning") }
        XCTAssertEqual(app.sheet.label(id: "settings.tuning"), "Tuning")
        XCTAssertEqual(app.sheet.value(id: "settings.tuning"), "440 Hz, Standard")
        app.resetSettings()
    }
}

@MainActor
final class WidgetNoteSoundTests: XCTestCase {
    private var savedSound = WidgetSoundState.pitchPipe

    override func setUp() {
        super.setUp()
        savedSound = WidgetSoundState.sound
        WidgetTonePlayer.shared.stop()
    }

    override func tearDown() {
        WidgetTonePlayer.shared.stop()
        WidgetInstrumentHook.start = nil
        WidgetInstrumentHook.stop = nil
        WidgetInstrumentHook.isSounding = nil
        WidgetInstrumentHook.releaseSessionWhenIdle = nil
        WidgetSoundState.set(savedSound)
        DPNote.instrumentPlayer = nil
        super.tearDown()
    }

    func testAnInstrumentCellPlaysThroughTheAppsPlayer() throws {
        let host = FakeHost()
        let player = MIDINotePlayer(host: host, tuning: try XCTUnwrap(InstrumentTuning.bundled), perform: { $0() })
        MIDINotePlayer.install(player)
        XCTAssertTrue(DPNote.instrumentPlayer === player)
        WidgetSoundState.set("trumpet")
        let widget = WidgetTonePlayer.shared
        try widget.toggle(pitchIndex: 9, frequency: 440)
        XCTAssertEqual(widget.activePitches, [9])
        XCTAssertEqual(host.samplers.first?.started.map(\.program), [56])
        XCTAssertEqual(host.samplers.first?.started.map(\.key), [69])
        try widget.toggle(pitchIndex: 9, frequency: 440)
        XCTAssertTrue(widget.activePitches.isEmpty)
        XCTAssertEqual(host.samplers.first?.stopped, [69])
    }

    func testTogglingAnInstrumentCellOffReleasesItsToken() throws {
        let host = FakeHost()
        let player = MIDINotePlayer(host: host, tuning: try XCTUnwrap(InstrumentTuning.bundled),
                                    perform: { $0() }, now: { 100 })
        MIDINotePlayer.install(player)
        WidgetSoundState.set("trumpet")
        weak var observed: AnyObject?
        let start = try XCTUnwrap(WidgetInstrumentHook.start)
        WidgetInstrumentHook.start = { sound, frequency, ended in
            let token = start(sound, frequency, ended)
            observed = token
            return token
        }
        let widget = WidgetTonePlayer.shared
        try autoreleasepool {
            try widget.toggle(pitchIndex: 9, frequency: 440)
            XCTAssertNotNil(observed)
            try widget.toggle(pitchIndex: 9, frequency: 440)
        }
        XCTAssertNil(observed)
    }

    func testTheWidgetsKeyComesFromTheTunedFrequency() throws {
        let host = FakeHost()
        let player = MIDINotePlayer(host: host, tuning: try XCTUnwrap(InstrumentTuning.bundled), perform: { $0() })
        MIDINotePlayer.install(player)
        DPNote.referencePitch = 415
        defer { DPNote.referencePitch = 440 }
        WidgetSoundState.set("flute")
        try WidgetTonePlayer.shared.toggle(pitchIndex: 9, frequency: 415)
        XCTAssertEqual(host.samplers.first?.started.first?.key, 69)
    }

    func testAnInstrumentCellLeavesTheSessionToTheAppsPlayer() throws {
        var deactivations = 0
        let widget = WidgetTonePlayer.shared
        let original = widget.deactivateSession
        widget.deactivateSession = { deactivations += 1 }
        defer { widget.deactivateSession = original }
        var appSounding = true
        WidgetInstrumentHook.start = { _, _, _ in NSObject() }
        WidgetInstrumentHook.stop = { _ in }
        WidgetInstrumentHook.isSounding = { appSounding }
        WidgetSoundState.set("piano")
        try widget.toggle(pitchIndex: 0, frequency: 261.63)
        try widget.toggle(pitchIndex: 0, frequency: 261.63)
        XCTAssertEqual(deactivations, 0, "the instrument's release is still playing; the app's player gives the session up")
        widget.stop()
        XCTAssertEqual(deactivations, 0, "the app still sounds")
        XCTAssertFalse(WidgetToneActivity.isSounding)
        appSounding = false
        widget.stop()
        XCTAssertEqual(deactivations, 1, "with nothing left sounding the widget gives the session back")
    }

    func testAnInstrumentCellGoesDarkWhenItsNoteEndsOnItsOwn() throws {
        var ended: (@Sendable () -> Void)?
        WidgetInstrumentHook.start = { _, _, onEnded in
            ended = onEnded
            return NSObject()
        }
        WidgetInstrumentHook.stop = { _ in }
        WidgetInstrumentHook.isSounding = { false }
        WidgetSoundState.set("organ")
        let widget = WidgetTonePlayer.shared
        try widget.toggle(pitchIndex: 3, frequency: 311.13)
        XCTAssertEqual(widget.activePitches, [3])
        try XCTUnwrap(ended)()
        XCTAssertTrue(widget.activePitches.isEmpty, "a stolen or failed note leaves no lit cell")
        XCTAssertTrue(WidgetPitchState.activePitches.isEmpty)
    }

    func testTheWidgetAsksTheAppToGiveUpTheSessionWhenItStillSounds() throws {
        var requests = 0
        let widget = WidgetTonePlayer.shared
        let original = widget.deactivateSession
        widget.deactivateSession = { XCTFail("the app still sounds") }
        defer { widget.deactivateSession = original }
        WidgetInstrumentHook.isSounding = { true }
        WidgetInstrumentHook.releaseSessionWhenIdle = { requests += 1 }
        WidgetSoundState.set(WidgetSoundState.pitchPipe)
        try widget.toggle(pitchIndex: 0, frequency: 261.63)
        try widget.toggle(pitchIndex: 0, frequency: 261.63)
        XCTAssertEqual(requests, 1, "the last of the app's sounds to stop gives the session up")
    }

    func testAWaveCellFadesOutBeforeTheSessionIsGivenUp() throws {
        var deactivations = 0
        var pending: [@MainActor () -> Void] = []
        let widget = WidgetTonePlayer.shared
        let original = (widget.deactivateSession, widget.later)
        widget.deactivateSession = { deactivations += 1 }
        widget.later = { delay, work in
            XCTAssertEqual(delay, WidgetTonePlayer.waveFade + 0.01, accuracy: 1e-9)
            pending.append(work)
        }
        defer { (widget.deactivateSession, widget.later) = original }
        WidgetSoundState.set("square")
        try widget.toggle(pitchIndex: 2, frequency: 293.66)
        XCTAssertEqual(widget.activePitches, [2])
        try widget.toggle(pitchIndex: 2, frequency: 293.66)
        XCTAssertTrue(widget.activePitches.isEmpty, "the cell is off at once")
        XCTAssertEqual(deactivations, 0, "the loop is still fading out")
        XCTAssertTrue(WidgetToneActivity.isSounding)
        XCTAssertEqual(pending.count, 1)
        pending.removeFirst()()
        XCTAssertEqual(deactivations, 1, "once it has faded, the session is given back")
        XCTAssertFalse(WidgetToneActivity.isSounding)
    }

    func testThePitchPipeCellStopsAtOnceAsItAlwaysHas() throws {
        var deactivations = 0
        var pending: [@MainActor () -> Void] = []
        let widget = WidgetTonePlayer.shared
        let original = (widget.deactivateSession, widget.later)
        widget.deactivateSession = { deactivations += 1 }
        widget.later = { _, work in pending.append(work) }
        defer { (widget.deactivateSession, widget.later) = original }
        WidgetSoundState.set(WidgetSoundState.pitchPipe)
        try widget.toggle(pitchIndex: 2, frequency: 293.66)
        try widget.toggle(pitchIndex: 2, frequency: 293.66)
        XCTAssertTrue(pending.isEmpty, "no fade")
        XCTAssertEqual(deactivations, 1)
    }

    func testStoppingTheWidgetStopsItsInstrumentNotes() throws {
        var stopped = 0
        WidgetInstrumentHook.start = { _, _, _ in NSObject() }
        WidgetInstrumentHook.stop = { _ in stopped += 1 }
        WidgetSoundState.set("piano")
        try WidgetTonePlayer.shared.toggle(pitchIndex: 0, frequency: 261.63)
        try WidgetTonePlayer.shared.toggle(pitchIndex: 4, frequency: 329.63)
        WidgetTonePlayer.shared.stop()
        XCTAssertEqual(stopped, 2)
        XCTAssertTrue(WidgetTonePlayer.shared.activePitches.isEmpty)
    }

    /// The 16-bit samples of a widget tone.
    private func pcm(_ data: Data) -> [Int16] {
        data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    func testAWaveLoopsSeamlesslyAtTheAppsLevel() {
        for sound in DPNoteSound.waves() {
            let samples = pcm(PlayWidgetPitchIntent.loopingTone(frequency: 440.1, sound: sound))
            XCTAssertEqual(samples.count, 44_100 * 4)
            let peak = samples.map { abs(Int($0)) }.max() ?? 0
            XCTAssertLessThanOrEqual(peak, Int(0.89 * 32767) + 1, sound)
            XCTAssertGreaterThan(peak, Int(0.85 * 32767), sound)
            // The loop point continues the wave: the jump from the last sample
            // back to the first is no bigger than the wave's own steps.
            let steps = zip(samples, samples.dropFirst()).map { abs(Int($0) - Int($1)) }
            let wrap = abs(Int(samples.last!) - Int(samples.first!))
            XCTAssertLessThanOrEqual(wrap, steps.max()!, sound)
        }
    }

    func testThePitchPipeToneIsUnchanged() {
        let samples = pcm(PlayWidgetPitchIntent.loopingTone(frequency: 440, sound: "pitchPipe"))
        for frame in [0, 7, 100, 4410] {
            XCTAssertEqual(samples[frame], PlayWidgetPitchIntent.pitchPipeSample(frequency: 440, time: Double(frame) / 44_100))
        }
        XCTAssertEqual(pcm(PlayWidgetPitchIntent.loopingTone(frequency: 440, sound: "piano")), samples,
                       "an instrument the app can't play falls back to the pitch pipe")
    }

    func testTheWidgetsWavesMatchTheApps() {
        // The widget can't link pitchperfectlib, so it has its own copy of the formulas.
        for (index, sound) in DPNoteSound.waves().enumerated() {
            var state = DPWaveStateMake(DPWaveShape(rawValue: Int32(index))!, 440.1, 44_100)
            var app = [Float](repeating: 0, count: 2000)
            DPWaveRender(&state, &app, 2000)
            let widget = PlayWidgetPitchIntent.samples(frequency: 440.1, frames: 2000, sampleRate: 44_100, sound: sound)
            for frame in 882..<2000 {
                XCTAssertEqual(widget[frame] / Double(Int16.max), Double(app[frame]), accuracy: 1e-5, "\(sound) \(frame)")
            }
        }
    }
}

/// The bundled sound bank through a real AVAudioUnitSampler, rendered offline:
/// no audio hardware is involved.
final class SoundBankRenderingTests: XCTestCase {
    /// Peaks of a note held for `seconds`: the first 0.2 s, and the 0.2 s from `probe`.
    private func heldNotePeaks(program: UInt8, key: UInt8, seconds: Double, probe: Double) throws -> (attack: Float, later: Float) {
        let bank = try XCTUnwrap(Bundle.main.url(forResource: "PitchPerfectInstruments", withExtension: "sf2"))
        let engine = AVAudioEngine()
        let sampler = AVAudioUnitSampler()
        engine.attach(sampler)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        try sampler.loadSoundBankInstrument(at: bank, program: program,
                                            bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                                            bankLSB: UInt8(kAUSampler_DefaultBankLSB))
        try engine.start()
        defer { engine.stop() }
        sampler.startNote(key, withVelocity: 100, onChannel: 0)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
        var attack: Float = 0, later: Float = 0
        var frame = 0
        while Double(frame) < seconds * 44_100 {
            XCTAssertEqual(try engine.renderOffline(4096, to: buffer), .success)
            let left = try XCTUnwrap(buffer.floatChannelData?[0])
            for i in 0..<Int(buffer.frameLength) {
                let time = Double(frame + i) / 44_100
                if time < 0.2 { attack = max(attack, abs(left[i])) }
                if time >= probe, time < probe + 0.2 { later = max(later, abs(left[i])) }
            }
            frame += Int(buffer.frameLength)
        }
        return (attack, later)
    }

    /// The bundled bank's plucked and struck presets sustain while the key is
    /// down (HELD_PROGRAMS in subset_soundfont.py), so a held piano C4 still
    /// sounds at 2.5 s, within 20 dB of its attack (piano: about 6), rather
    /// than dying away.
    func testAHeldPluckedOrStruckNoteStillSoundsAfterTwoAndAHalfSeconds() throws {
        for sound in DPNoteSound.pluckedInstruments() {
            let (attack, later) = try heldNotePeaks(program: UInt8(DPNoteSound.program(forSound: sound)),
                                                     key: 60, seconds: 2.8, probe: 2.5)
            XCTAssertGreaterThan(attack, 0.01, sound)
            XCTAssertGreaterThan(later, attack * 0.1, "\(sound): \(later) at 2.5 s against \(attack) at the start")
        }
    }

    func testEveryInstrumentLoadsFromTheBundledBankAndSounds() throws {
        let bank = try XCTUnwrap(Bundle.main.url(forResource: "PitchPerfectInstruments", withExtension: "sf2"))
        for sound in DPNoteSound.instruments() {
            let program = UInt8(DPNoteSound.program(forSound: sound))
            let engine = AVAudioEngine()
            let sampler = AVAudioUnitSampler()
            engine.attach(sampler)
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            engine.connect(sampler, to: engine.mainMixerNode, format: nil)
            try sampler.loadSoundBankInstrument(at: bank, program: program,
                                                bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                                                bankLSB: UInt8(kAUSampler_DefaultBankLSB))
            try engine.start()
            sampler.startNote(60, withVelocity: 100, onChannel: 0)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
            var peak: Float = 0
            for _ in 0..<8 {
                XCTAssertEqual(try engine.renderOffline(4096, to: buffer), .success)
                let left = try XCTUnwrap(buffer.floatChannelData?[0])
                for frame in 0..<Int(buffer.frameLength) { peak = max(peak, abs(left[frame])) }
            }
            engine.stop()
            XCTAssertGreaterThan(peak, 0.01, sound)
        }
    }
}
