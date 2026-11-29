//
//  PitchPerfectScreenCatalogTests.swift
//  pitchperfectTests
//
//  Puts every Pitch Perfect screen into each state worth seeing and captures
//  it (see docs/ios-swiftui.md). With SCREEN_CATALOG_DIR unset this is a
//  smoke test that every state can be reached and rendered.
//

import FirebaseCore
import SwiftUI
import UIKit
import XCTest
@testable import pitchperfect

@MainActor
final class PitchPerfectScreenCatalogTests: PitchPerfectTestCase {
    private func capture(_ name: String, _ app: HostedApp, settle: TimeInterval = 0.5) {
        ScreenCatalog.capture(name, window: app.window, settle: settle)
    }

    private static let songTitles = ["Blue Skies", "Down Our Way", "Heart of My Heart", "Shenandoah",
                                     "Sweet Adeline", "The Old Songs", "When You Were Sweet Sixteen",
                                     "You Are My Sunshine"]

    /// Eight songs in several keys, plus two custom set lists.
    @discardableResult
    private func seedCatalog(lists: Bool = true) -> [DPSongList] {
        let majors = DPKey.majorKeys() as! [DPKey]
        let minors = DPKey.minorKeys() as! [DPKey]
        let keys = [majors[6], majors[1], majors[8], minors[4], majors[11], majors[3], minors[9], majors[6]]
        DPSongsModel.sharedInstance.defaultSongList.songs = zip(Self.songTitles, keys).map { name, key in
            let song = DPPitchedSong()
            song.name = name
            song.key = key
            return song
        }
        guard lists else { return [] }
        let model = DPSongsModel.sharedInstance
        let saturday = model.createList(named: "Saturday show")!
        model.copySongs(Array(model.defaultSongList.songs.prefix(3)), to: saturday)
        let afterglow = model.createList(named: "Afterglow")!
        return [saturday, afterglow]
    }

    // MARK: - Pitch pipe

    func testPitchPipe() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let app = try launch(style)
            app.show(tab: 0)
            capture("pipe-c-to-c\(style == .dark ? "-dark" : "")", app)
            app.tearDown()
        }
        let app = try launch()
        app.selectRange(high: true)
        capture("pipe-f-to-f", app)
    }

    func testPitchPipeSounding() throws {
        DPSettingsModel.sharedInstance.toggleNotes = true
        PitchInstrumentView.breathingFrozen = true
        defer { PitchInstrumentView.breathingFrozen = false }
        let app = try launch()
        app.show(tab: 0)
        ScreenCatalog.settleForCapture(window: app.window)
        app.pressInstrument(["C, octave 4"], toggle: true)
        capture("pipe-one-note", app, settle: 0.01)
        app.pressInstrument(["E, octave 4", "G, octave 4", "A sharp, B flat, octave 4"], toggle: true)
        capture("pipe-barbershop", app, settle: 0.01)
    }

    // MARK: - Folded (iPhone Duo)

    /// The face on the inner display upright, standing (tabletop): under the
    /// banner, which moves to the top there, and above the tabs, with the fold
    /// across it; and held wide beside its side bar, above the banner, with the
    /// fold down it. Sizes and folds as measured on the iPhone Duo simulator with
    /// the hinge at 130° (the region's 40-point frame, its margins included).
    private static let tabletop = (size: CGSize(width: 669, height: 703), fold: CGRect(x: 0, y: 290.5, width: 669, height: 40))
    private static let book = (size: CGSize(width: 867, height: 483), fold: CGRect(x: 455.5, y: 0, width: 40, height: 483))

    /// The pitch pipe alone at `size`, folded at `fold` (a hosted test gets no
    /// fold from the simulator), with `sounding` cells held on.
    private func captureFolded(_ name: String, _ pose: (size: CGSize, fold: CGRect), classic: Bool = false,
                               style: UIUserInterfaceStyle = .light, sounding: [Int] = []) {
        DPSettingsModel.sharedInstance.toggleNotes = true
        DPSettingsModel.sharedInstance.classicPitchPipe = classic
        Fold.simulated = { _ in pose.fold }
        PitchInstrumentView.breathingFrozen = true
        defer {
            Fold.simulated = nil
            PitchInstrumentView.breathingFrozen = false
        }
        let model = PitchPipeModel()
        let window = ScreenCatalog.makeWindow(style: style)
        window.frame = CGRect(origin: .zero, size: pose.size)
        // The inner display is regular both ways.
        window.traitOverrides.horizontalSizeClass = .regular
        window.traitOverrides.verticalSizeClass = .regular
        let face = Group {
            if classic { ClassicPitchPipeView(model: model) } else { PitchInstrumentView(model: model) }
        }
        window.rootViewController = UIHostingController(rootView: face.ignoresSafeArea())
        window.makeKeyAndVisible()
        ScreenCatalog.settleForCapture(window: window)
        for cell in sounding { model.activate(cell: cell) }
        capture(name, window: window)
        model.stopAll()
        window.isHidden = true
        window.rootViewController = nil
    }

    private func capture(_ name: String, window: UIWindow) {
        ScreenCatalog.capture(name, window: window, settle: 0.3)
    }

    func testPitchPipeFolded() throws {
        captureFolded("fold-tabletop", Self.tabletop)
        captureFolded("fold-tabletop-sounding-dark", Self.tabletop, style: .dark, sounding: [0])
        // E, G, A♯ and C: a barbershop seventh.
        captureFolded("fold-tabletop-barbershop", Self.tabletop, sounding: [0, 4, 7, 10])
        captureFolded("fold-book", Self.book)
        captureFolded("fold-book-sounding-dark", Self.book, style: .dark, sounding: [9])
        captureFolded("fold-book-interval", Self.book, sounding: [0, 7])
    }

    func testClassicPitchPipeFolded() throws {
        captureFolded("fold-classic-tabletop", Self.tabletop, classic: true, sounding: [4])
        captureFolded("fold-classic-tabletop-dark", Self.tabletop, classic: true, style: .dark)
        captureFolded("fold-classic-book", Self.book, classic: true, sounding: [0, 4, 7])
    }

    // MARK: - Notes and keys

    func testNotesAndKeys() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "-dark" : ""
            let app = try launch(style)
            app.show(tab: 1)
            capture("notes\(suffix)", app)
            app.show(tab: 2)
            capture("keys-major\(suffix)", app)
            app.tearDown()
        }
        let app = try launch()
        app.showMinorKeys()
        capture("keys-minor", app)
    }

    // MARK: - Songs

    func testSongsEmpty() throws {
        let app = try launch()
        app.show(tab: 3)
        capture("songs-empty", app)
    }

    func testSongsPopulated() throws {
        seedCatalog()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let app = try launch(style)
            app.show(tab: 3)
            capture("songs\(style == .dark ? "-dark" : "")", app)
            app.tearDown()
        }
        let app = try launch()
        app.pressSong(row: 1)
        capture("songs-pressed", app)
    }

    func testSongsEditing() throws {
        seedCatalog()
        let app = try launch()
        app.editSongs()
        capture("songs-editing", app)
    }

    func testSongsCustomLists() throws {
        let lists = seedCatalog()
        DPSongsModel.sharedInstance.currentListId = lists[0].id
        let app = try launch()
        app.show(tab: 3)
        capture("songs-custom", app)
        DPSongsModel.sharedInstance.currentListId = lists[1].id
        capture("songs-custom-empty", app)
    }

    func testSetListsScreen() throws {
        seedCatalog()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let app = try launch(style)
            app.editSongs()
            app.manageSetLists()
            capture("setlists\(style == .dark ? "-dark" : "")", app, settle: 0.8)
            app.tearDown()
        }
    }

    func testAddSongsPicker() throws {
        let lists = seedCatalog()
        DPSongsModel.sharedInstance.currentListId = lists[1].id
        let app = try launch()
        app.editSongs()
        app.addSongsFromAnotherList(choose: [IndexPath(row: 0, section: 0), IndexPath(row: 2, section: 0)])
        capture("addsongs", app, settle: 0.8)
    }

    func testSetListAlerts() throws {
        let lists = seedCatalog()
        let app = try launch()
        app.show(tab: 3)
        app.promptNewSetList(typing: nil)
        capture("alert-new-set-list", app, settle: 0.8)
        (app.topPresented as! UIAlertController).pp_fire("Cancel")
        settle { app.topPresented === app.host }
        app.promptNewSetList(typing: "My Songs")
        capture("alert-new-set-list-error", app, settle: 0.8)
        (app.topPresented as! UIAlertController).pp_fire("Cancel")
        settle { app.topPresented === app.host }
        app.confirmDelete(lists[0])
        capture("alert-delete-set-list", app, settle: 0.8)
    }

    // MARK: - Song editor

    func testSongEditor() throws {
        seedCatalog(lists: false)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let app = try launch(style)
            app.editSongs()
            app.addSong()
            capture("editor-add\(style == .dark ? "-dark" : "")", app, settle: 0.8)
            app.tearDown()
        }
        var app = try launch()
        app.editSongs()
        app.editSong(row: 3)
        capture("editor-edit", app, settle: 0.8)
        app.tearDown()
        app = try launch()
        app.editSongs()
        app.addSong()
        settle { app.topPresented !== app.host && app.sheet.exists(id: "checkmark") }
        app.pressEditorDone()
        capture("editor-title-required", app, settle: 0.8)
    }

    // MARK: - Settings, login, privacy

    func testSettings() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let app = try launch(style)
            app.show(tab: 0)
            app.openSettings()
            capture("settings\(style == .dark ? "-dark" : "")", app, settle: 0.8)
            app.tearDown()
        }
    }

    /// Settings at the largest accessibility text size, where the Tuning
    /// menu sits under its title.
    func testSettingsAtTheLargestText() throws {
        let scene = try XCTUnwrap(ScreenCatalog.scene)
        defer { scene.traitOverrides.preferredContentSizeCategory = .unspecified }
        scene.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        let app = try launch()
        app.show(tab: 0)
        app.openSettings()
        settle { app.navigationTitles.contains("Settings") }
        app.revealInSheet(id: "settings.tuning")
        capture("settings-ax5", app, settle: 0.8)
        app.tearDown()
    }

    func testSoundPicker() throws {
        DPSettingsModel.sharedInstance.noteSound = "choir"
        for style in [UIUserInterfaceStyle.light, .dark] {
            let app = try launch(style)
            app.show(tab: 0)
            app.openSettings()
            app.sheet.tap(id: "settings.sound")
            settle { app.navigationTitles.contains("Sound") && app.sheet.exists(id: "sound.organ") }
            capture("settings-sound\(style == .dark ? "-dark" : "")", app, settle: 0.8)
            app.resetSettings()
            app.tearDown()
        }
    }

    /// The Sound list at its end, and at the largest accessibility text size.
    func testSoundPickerScrolledAndAtTheLargestText() throws {
        DPSettingsModel.sharedInstance.noteSound = "harp"
        defer { DPSettingsModel.sharedInstance.noteSound = DPNoteSoundPitchPipe }
        let scene = try XCTUnwrap(ScreenCatalog.scene)
        defer { scene.traitOverrides.preferredContentSizeCategory = .unspecified }
        for largest in [false, true] {
            scene.traitOverrides.preferredContentSizeCategory = largest ? .accessibilityExtraExtraExtraLarge : .unspecified
            let app = try launch()
            app.show(tab: 0)
            app.openSettings()
            settle { app.navigationTitles.contains("Settings") }
            app.revealInSheet(id: "settings.sound")
            app.sheet.tap(id: "settings.sound")
            // The list opens on the current choice, the last one here.
            settle { app.navigationTitles.contains("Sound") && app.sheet.exists(id: "sound.harp") }
            if largest {
                capture("settings-sound-ax5", app, settle: 0.8)
            }
            scrollListsToBottom(in: app.topPresented.view)
            capture(largest ? "settings-sound-ax5-end" : "settings-sound-end", app, settle: 0.8)
            app.resetSettings()
            app.tearDown()
        }
    }

    func testLogin() throws {
        let app = try launch()
        app.show(tab: 0)
        app.showLogin()
        capture("login", app, settle: 0.8)
    }

    func testPrivacyChoices() throws {
        let app = try launch()
        app.show(tab: 0)
        app.showPrivacyChoices()
        capture("privacy", app, settle: 0.8)
    }
}

// MARK: - Scrolled to the end

@MainActor
private func scrollListsToBottom(in root: UIView) {
    func visibleScrolls(_ view: UIView) -> [UIScrollView] {
        var result: [UIScrollView] = []
        if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.window != nil,
           !(view is UITextView), scroll.contentSize.height > scroll.bounds.height {
            result.append(scroll)
        }
        for subview in view.subviews { result += visibleScrolls(subview) }
        return result
    }
    // Estimated row heights can stop a scroll short; repeat until it stays put.
    var stablePasses = 0
    for _ in 0..<6 {
        let scrolls = visibleScrolls(root)
        let before = scrolls.map { ($0.contentSize.height, $0.contentOffset.y) }
        for scroll in scrolls {
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: bottom), animated: false)
        }
        root.layoutIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(ScreenCatalog.directory != nil ? 0.05 : 0.01))
        root.layoutIfNeeded()
        let settled = zip(scrolls, before).allSatisfy { scroll, prev in
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            return abs(scroll.contentSize.height - prev.0) < 0.5 && abs(scroll.contentOffset.y - bottom) < 0.5
        }
        if settled {
            stablePasses += 1
            if stablePasses >= 2 { break }
        } else {
            stablePasses = 0
        }
    }
}

extension PitchPerfectScreenCatalogTests {
    func testListsScrolledToTheEnd() throws {
        seedCatalogForScroll()
        let app = try launch()
        for (tab, name) in [(1, "notes-end"), (2, "keys-end"), (3, "songs-end")] {
            app.show(tab: tab)
            _ = app.waitForListScrollView()
            ScreenCatalog.settleForCapture(0.5, window: app.window)
            scrollListsToBottom(in: app.window)
            capture(name, app, settle: 0.8)
        }
    }

    private func seedCatalogForScroll() {
        let majors = DPKey.majorKeys() as! [DPKey]
        DPSongsModel.sharedInstance.defaultSongList.songs = (1...20).map { index in
            let song = DPPitchedSong()
            song.name = "Song \(index)"
            song.key = majors[index % majors.count]
            return song
        }
    }
}
