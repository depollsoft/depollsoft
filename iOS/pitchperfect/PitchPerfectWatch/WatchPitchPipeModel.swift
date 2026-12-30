//
//  WatchPitchPipeModel.swift
//  PitchPerfectWatch
//

import CoreGraphics
import Foundation
import Observation

/// The watch's thirteen notes, and what fingers, the crown and VoiceOver do to them.
/// It follows the Wear OS app's rules (InstrumentState.kt).
@Observable
@MainActor
final class WatchPitchPipeModel {
    /// How long a VoiceOver activation sounds a note, as on the phone.
    static let activationDuration = 1.5
    /// The phone app's key for the same choice, in the watch's own defaults.
    static let rangeKey = "depollsoft.pitchperfect.isFToF"

    /// F to F, not C to C.
    private(set) var isHighRange: Bool
    /// The cells sounding.
    private(set) var sounding: Set<Int> = []

    @ObservationIgnored var geometry = WatchFaceGeometry(bounds: .zero)
    /// Finger → the cell it holds; nil for a finger holding none.
    @ObservationIgnored private var fingers: [AnyHashable: Int?] = [:]
    /// The cells VoiceOver started, each with the stop it is waiting for.
    @ObservationIgnored private var activations: [Int: UUID] = [:]
    @ObservationIgnored private let output: WatchToneOutput
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let haptic: () -> Void
    @ObservationIgnored private let later: (Double, @escaping @MainActor () -> Void) -> Void

    init(output: WatchToneOutput, defaults: UserDefaults = .standard, haptic: @escaping () -> Void = {},
         later: @escaping (Double, @escaping @MainActor () -> Void) -> Void = WatchPitchPipeModel.onMain) {
        self.output = output
        self.defaults = defaults
        self.haptic = haptic
        self.later = later
        isHighRange = defaults.bool(forKey: Self.rangeKey)
        output.onSilenced = { [weak self] in self?.stopAll() }
    }

    nonisolated static func onMain(after delay: Double, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }

    var notes: [WatchNote] { isHighRange ? WatchNote.fToF : WatchNote.cToC }

    // MARK: Fingers

    /// A finger landed or moved. The first finger down may pick a range instead of a
    /// note. A finger that landed on a note plays whichever it slides to, until it
    /// slides off the ring.
    func touch(_ finger: AnyHashable, at point: CGPoint) {
        guard let held = fingers[finger] else {
            if fingers.isEmpty, let high = geometry.range(at: point) {
                fingers[finger] = .some(nil)
                selectRange(high: high)
                return
            }
            let cell = geometry.cell(at: point)
            fingers[finger] = .some(cell)
            if let cell { press(cell) }
            return
        }
        guard let held else { return }
        let cell = geometry.cell(at: point)
        guard cell != held else { return }
        fingers[finger] = .some(cell)
        release(held)
        if let cell { press(cell) }
    }

    func lift(_ finger: AnyHashable) {
        guard let held = fingers.removeValue(forKey: finger), let held else { return }
        release(held)
    }

    /// The gesture is over: every finger is up.
    func liftAll() {
        fingers.keys.forEach(lift)
    }

    private func press(_ cell: Int) {
        // A finger takes over a note VoiceOver started.
        activations[cell] = nil
        // Another finger may be on the cell already.
        guard fingers.values.filter({ $0 == cell }).count == 1 else { return }
        haptic()
        sounding.insert(cell)
        updateOutput()
    }

    private func release(_ cell: Int) {
        guard !fingers.values.contains(cell) else { return }
        sounding.remove(cell)
        updateOutput()
    }

    // MARK: Commands

    /// Switches octave range. Every sounding note stops: the old range's cells are gone.
    /// The crown ticks for itself, so it asks for no haptic.
    func selectRange(high: Bool, ticks: Bool = true) {
        stopAll()
        guard high != isHighRange else { return }
        isHighRange = high
        defaults.set(high, forKey: Self.rangeKey)
        if ticks { haptic() }
    }

    /// VoiceOver activated a cell: it sounds for a moment.
    func activate(_ cell: Int) {
        guard notes.indices.contains(cell), !fingers.values.contains(cell) else { return }
        let activation = UUID()
        activations[cell] = activation
        haptic()
        sounding.insert(cell)
        updateOutput()
        later(Self.activationDuration) { [weak self] in
            // Activated again, or taken over by a finger, since.
            guard let self, activations[cell] == activation else { return }
            activations[cell] = nil
            sounding.remove(cell)
            updateOutput()
        }
    }

    /// Silences the face: on changing range, leaving it or losing the audio.
    func stopAll() {
        activations.removeAll()
        // Fingers still down hold nothing until they lift and land again.
        for finger in fingers.keys { fingers[finger] = .some(nil) }
        guard !sounding.isEmpty else { return }
        sounding.removeAll()
        updateOutput()
    }

    private func updateOutput() {
        let notes = notes
        output.sound(Set(sounding.map { notes[$0] }))
    }

    // MARK: Words

    /// The readout in the ring's hole: the sounding notes' names, then a frequency, an
    /// interval, a chord's name or a count.
    struct Readout: Equatable {
        var names: String
        var detail: String
        var isChord = false
    }

    var readout: Readout? {
        let cells = sounding.sorted()
        guard !cells.isEmpty else { return nil }
        let names = cells.map { notes[$0].readout }.joined(separator: " ")
        switch cells.count {
        case 1:
            return Readout(names: names, detail: String(format: "%.1f Hz", notes[cells[0]].frequency))
        case 2:
            return Readout(names: names, detail: PitchInterval.name(between: cells[0], and: cells[1]))
        default:
            if let chord = PitchChord.name(cells: cells) { return Readout(names: names, detail: chord, isChord: true) }
            return Readout(names: names, detail: "\(cells.count) NOTES")
        }
    }

    /// The readout as VoiceOver says it.
    var spokenReadout: String {
        guard let readout else { return "No notes" }
        let names = sounding.sorted().map { notes[$0].spoken }
        let detail = readout.detail.replacingOccurrences(of: "Hz", with: "hertz").lowercased()
        return (names + [detail]).joined(separator: ", ")
    }
}
