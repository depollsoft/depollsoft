//
//  PitchPerfectWatchApp.swift
//  PitchPerfectWatch
//
//  Pitch Perfect on Apple Watch: the pitch pipe on its own, as on Wear OS. It
//  synthesizes its own notes and never needs the phone.
//

import SwiftUI
import WatchKit

@main
struct PitchPerfectWatchApp: App {
    @State private var model = WatchPitchPipeModel(output: Self.output) {
        WKInterfaceDevice.current().play(.click)
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchFaceView(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            // A lowered wrist or another app silences the pipe.
            if phase != .active { model.stopAll() }
            #if DEBUG
            if phase == .active { Task { await WatchStoreScene.press(on: model) } }
            #endif
        }
    }

    private static var output: WatchToneOutput {
        #if DEBUG
        if !WatchStoreScene.cells.isEmpty { return WatchStoreScene.SilentOutput() }
        #endif
        return WatchTonePlayer()
    }
}
