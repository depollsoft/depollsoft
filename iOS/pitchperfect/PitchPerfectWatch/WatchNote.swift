//
//  WatchNote.swift
//  PitchPerfectWatch
//

import Foundation

/// One of the pitch pipe's notes, by its MIDI key.
struct WatchNote: Hashable {
    let key: Int

    private static let names: [(letter: String, sharp: Bool)] = [
        ("C", false), ("C", true), ("D", false), ("D", true), ("E", false), ("F", false),
        ("F", true), ("G", false), ("G", true), ("A", false), ("A", true), ("B", false),
    ]
    private static let letters = ["C", "D", "E", "F", "G", "A", "B"]

    /// C4 to C5, inclusive.
    static let cToC = (60...72).map(WatchNote.init)
    /// F4 to F5, inclusive.
    static let fToF = (65...77).map(WatchNote.init)

    var letter: String { Self.names[key % 12].letter }
    var isNatural: Bool { !Self.names[key % 12].sharp }
    var octave: Int { key / 12 - 1 }

    /// Equal temperament at A4 = 440 Hz.
    var frequency: Double { 440 * pow(2, Double(key - 69) / 12) }

    /// The centre readout: "C4", "F♯4".
    var readout: String { "\(letter)\(isNatural ? "" : "\u{266F}")\(octave)" }

    /// What VoiceOver says for the note's cell.
    var spoken: String {
        guard !isNatural, let index = Self.letters.firstIndex(of: letter) else { return "\(letter), octave \(octave)" }
        return "\(letter) sharp, \(Self.letters[(index + 1) % Self.letters.count]) flat, octave \(octave)"
    }
}
