//
//  WatchTonePlayer.swift
//  PitchPerfectWatch
//

import AVFAudio
import Foundation
import Synchronization

/// Sounds the pitch pipe's notes; tests stand a silent one in.
@MainActor
protocol WatchToneOutput: AnyObject {
    /// Sounds exactly `notes`, and nothing once it is empty.
    func sound(_ notes: Set<WatchNote>)
    /// Runs when the output gives up on its own: it couldn't start, or something
    /// else (a call, Siri) took the audio.
    var onSilenced: () -> Void { get set }
}

/// The pitch pipe voice for every note, mixed. The main thread says which notes
/// should sound with one atomic mask; the audio thread alone touches the voices.
///
/// The voice is the phone's (DPAudioSynthesizer.m): a sine driven to three times full
/// scale and clipped. Notes ramp over a few milliseconds so they don't click, and
/// share the output's headroom so a chord doesn't distort.
final class ToneBank: Sendable {
    static let sampleRate = 44_100.0
    /// C4 to F5: both ranges.
    private static let keys = 60...77
    private static let ramp: Float = 1 / (0.005 * 44_100)
    private static let level: Float = 0.9

    private struct Voice {
        var phase = 0.0
        var step = 0.0
        var envelope: Float = 0
    }

    private let mask = Atomic<UInt32>(0)
    nonisolated(unsafe) private let voices: UnsafeMutableBufferPointer<Voice>

    init() {
        voices = .allocate(capacity: Self.keys.count)
        voices.initialize(repeating: Voice())
        for (index, key) in Self.keys.enumerated() {
            voices[index].step = WatchNote(key: key).frequency / Self.sampleRate
        }
    }

    deinit {
        voices.deallocate()
    }

    var isSilent: Bool { mask.load(ordering: .acquiring) == 0 }

    func sound(_ notes: Set<WatchNote>) {
        var bits: UInt32 = 0
        for note in notes where Self.keys.contains(note.key) { bits |= 1 << UInt32(note.key - Self.keys.lowerBound) }
        mask.store(bits, ordering: .releasing)
    }

    /// The next `count` samples. Audio thread only: no locks, no allocation.
    func render(_ count: Int, into output: UnsafeMutablePointer<Float>) {
        let bits = mask.load(ordering: .acquiring)
        for frame in 0..<count {
            var sum: Float = 0
            var envelopes: Float = 0
            for index in voices.indices {
                let on = bits & (1 << UInt32(index)) != 0
                guard on || voices[index].envelope > 0 else { continue }
                // A note starts from the beginning of its wave.
                if voices[index].envelope == 0 { voices[index].phase = 0 }
                let envelope = on ? min(voices[index].envelope + Self.ramp, 1) : max(voices[index].envelope - Self.ramp, 0)
                let driven = Float(sin(2 * .pi * voices[index].phase)) * 3
                sum += max(-1, min(1, driven)) * envelope
                envelopes += envelope
                voices[index].envelope = envelope
                voices[index].phase += voices[index].step
                if voices[index].phase >= 1 { voices[index].phase -= 1 }
            }
            output[frame] = sum / max(envelopes, 1) * Self.level
        }
    }
}

/// Plays a `ToneBank` through the watch's speaker (or headphones). The engine starts
/// with the first note and gives the audio back once the pipe has been silent a while.
@MainActor
final class WatchTonePlayer: WatchToneOutput {
    var onSilenced: () -> Void = {}

    private let bank = ToneBank()
    private let engine: EngineHost
    /// Long enough that playing a tune doesn't restart the engine at every note.
    private static let idleDelay = 3.0

    init() {
        engine = EngineHost(bank: bank)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.onSilenced() }
        }
        // The route changed (headphones came or went) and stopped the engine.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.startIfSounding() }
        }
    }

    func sound(_ notes: Set<WatchNote>) {
        bank.sound(notes)
        if notes.isEmpty {
            engine.stopIfSilent(after: Self.idleDelay)
        } else {
            startIfSounding()
        }
    }

    private func startIfSounding() {
        engine.startIfSounding { [weak self] in
            DispatchQueue.main.async { self?.onSilenced() }
        }
    }
}

/// The audio engine, driven on a queue of its own: activating the audio session can
/// block for long enough to hold up a touch.
private final class EngineHost: @unchecked Sendable {
    private let queue = DispatchQueue(label: "depollsoft.pitchperfect.watch.audio", qos: .userInteractive)
    private let bank: ToneBank
    private let engine = AVAudioEngine()
    private var connected = false
    private var sessionIsActive = false
    /// The stop waiting for the pipe to have been silent long enough.
    private var idleStop: DispatchWorkItem?

    init(bank: ToneBank) { self.bank = bank }

    func startIfSounding(failed: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            guard !bank.isSilent else { return }
            idleStop?.cancel()
            guard !engine.isRunning else { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback)
                try session.setActive(true)
                sessionIsActive = true
                connect()
                try engine.start()
            } catch {
                NSLog("WatchTonePlayer: the audio engine did not start: %@", "\(error)")
                stop()
                failed()
            }
        }
    }

    func stopIfSilent(after delay: Double) {
        queue.async { [self] in
            // The wait starts over with each silence.
            idleStop?.cancel()
            let stop = DispatchWorkItem { [self] in
                if bank.isSilent { self.stop() }
            }
            idleStop = stop
            queue.asyncAfter(deadline: .now() + delay, execute: stop)
        }
    }

    /// Gives the audio back, whether or not the engine is still (or ever was) running.
    private func stop() {
        engine.stop()
        guard sessionIsActive else { return }
        sessionIsActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func connect() {
        guard !connected else { return }
        connected = true
        let format = AVAudioFormat(standardFormatWithSampleRate: ToneBank.sampleRate, channels: 1)!
        let source = AVAudioSourceNode(format: format) { [bank] _, _, frames, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            if let samples = list.first?.mData?.assumingMemoryBound(to: Float.self) {
                bank.render(Int(frames), into: samples)
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }
}
