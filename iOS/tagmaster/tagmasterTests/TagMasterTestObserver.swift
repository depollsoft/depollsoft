//
//  TagMasterTestObserver.swift
//  tagmasterTests
//
//  The bundle's principal class: runs once before any test.
//

import Foundation
import SwiftUI
import XCTest
@testable import tagmaster

@objc(TagMasterTestObserver)
final class TagMasterTestObserver: NSObject, XCTestObservation {
    override init() {
        super.init()
        // No test may start the audio hardware; see TMBalanceAudioPlayer.usesAudioHardware.
        TMBalanceAudioPlayer.usesAudioHardware = false
        // Nor may an alert's text field summon the software keyboard; see TestKeyboard.
        MainActor.assumeIsolated { TestKeyboard.keepAlertFieldsFromRaisingTheKeyboard() }
        // Nor may Share start the system's sharing service; see TMShareSheet.makeController.
        MainActor.assumeIsolated { TMShareSheet.makeController = { SharedItemsStandIn(items: $0) } }
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        // The first Canvas and alert pay their one-off rendering cost here, not in a test; see TestRendering.
        MainActor.assumeIsolated {
            TestRendering.warmUp([AnyView(TMBarberPole(compact: true)), AnyView(TMBarberPole(compact: false)),
                                  AnyView(TMBarberPole(compact: true, darkSurface: true))])
        }
        // From here on, a main thread that stops answering prints its stack; see MainThreadWatchdog.
        MainThreadWatchdog.start()
    }
}

/// What the hosted tests present in place of the system's activity sheet: it holds the items
/// Share handed over, and starts no other process.
final class SharedItemsStandIn: UIViewController, TMShareSheetController {
    let items: [Any]

    init(items: [Any]) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
