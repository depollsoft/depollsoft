//
//  WatchStoreScene.swift
//  PitchPerfectWatch
//
//  Debug builds only: holds notes down for the App Store screenshots. The
//  simulator has no second finger, so a chord can't be pressed from outside.
//

#if DEBUG
import Foundation

/// The cells `scripts/release/capture.py` asks for (`WATCH_STORE_CELLS=0,4,7`),
/// pressed through the model's own touch handling.
@MainActor
enum WatchStoreScene {
    static let cells: [Int] = (ProcessInfo.processInfo.environment["WATCH_STORE_CELLS"] ?? "")
        .split(separator: ",").compactMap { Int($0) }

    /// Makes no sound: a runner without audio would silence the notes again.
    final class SilentOutput: WatchToneOutput {
        var onSilenced: () -> Void = {}
        func sound(_ notes: Set<WatchNote>) {}
    }

    /// Presses the cells, then tells the script by leaving a file named for them.
    static func press(on model: WatchPitchPipeModel) async {
        guard !cells.isEmpty else { return }
        while model.geometry.size <= 0 { try? await Task.sleep(for: .milliseconds(50)) }
        for cell in cells { model.touch(cell, at: model.geometry.cellCenters[cell]) }
        guard model.sounding == Set(cells) else { return }
        try? await Task.sleep(for: .milliseconds(500))
        FileManager.default.createFile(atPath: NSHomeDirectory() + "/Documents/store-scene-ready", contents: nil)
    }
}
#endif
