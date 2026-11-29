//
//  PitchPerfectTestSupport.swift
//  pitchperfectTests
//
//  Mounting the app for hosted tests, and answering the alerts it presents.
//

import FirebaseCore
import SwiftUI
import UIKit
import XCTest
@testable import pitchperfect

extension UIAlertController {
    /// Types into the alert's field the way the keyboard would, so the
    /// validation that gates the confirming action actually runs.
    func pp_type(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let field = textFields?.first else {
            return XCTFail("This alert has no text field", file: file, line: line)
        }
        field.text = text
        field.sendActions(for: .editingChanged)
        NotificationCenter.default.post(name: UITextField.textDidChangeNotification, object: field)
        ScreenCatalog.flush(view.window)
    }

    /// Runs the handler of the named action, the way tapping it would.
    func pp_fire(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let action = actions.first(where: { $0.title == title }) else {
            return XCTFail("No “\(title)” action in this alert", file: file, line: line)
        }
        XCTAssertTrue(action.isEnabled, "“\(title)” is disabled", file: file, line: line)
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        guard action.responds(to: Selector(("handler"))), let raw = action.value(forKey: "handler") else {
            return XCTFail("UIAlertAction no longer exposes its handler", file: file, line: line)
        }
        unsafeBitCast(raw as AnyObject, to: Handler.self)(action)
    }
}

/// Drives the app into catalog states: through its controls where a finger
/// would, through its models where a gesture cannot be synthesized.
@MainActor
final class HostedApp {
    let window: UIWindow
    let models: PitchPerfectModels
    let host: UIViewController

    init(style: UIUserInterfaceStyle) throws {
        window = ScreenCatalog.makeWindow(style: style)
        models = PitchPerfectModels()
        host = UIHostingController(rootView: PitchPerfectRoot(models: models))
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        ui.wait(5) {
            self.descendants(of: MultiTouchSurface.Surface.self, in: self.window).contains { $0.window != nil }
                && self.descendants(of: UINavigationBar.self, in: self.window).contains { $0.window != nil }
        }
        ScreenCatalog.flush(window)
    }

    func tearDown() {
        ScreenCatalog.scene?.traitOverrides.userInterfaceStyle = .unspecified
        host.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
    }

    var ui: UIDriver { UIDriver(window) }

    /// Scrolls the sheet's list down until the row `id` exists: a list only
    /// makes rows near the screen, and a small phone or large text puts
    /// Settings' later rows below the fold.
    func revealInSheet(id: String) {
        guard let list = descendants(of: UICollectionView.self, in: topPresented.view).last(where: { $0.window != nil }) else { return }
        for _ in 0..<30 where !sheet.exists(id: id) {
            let bottom = list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom
            let next = min(list.contentOffset.y + list.bounds.height / 3, bottom)
            list.setContentOffset(CGPoint(x: 0, y: next), animated: false)
            ScreenCatalog.flush(topPresented.view.window)
        }
    }

    /// Leaves the presented Settings as a test found it: Settings is one
    /// controller for the app's life, so a pushed Sound list or a scrolled
    /// list would otherwise greet the next test.
    func resetSettings() {
        guard topPresented !== host else { return }
        var navigations: [UINavigationController] = []
        func visit(_ controller: UIViewController) {
            if let navigation = controller as? UINavigationController { navigations.append(navigation) }
            controller.children.forEach(visit)
        }
        visit(topPresented)
        navigations.forEach { $0.popToRootViewController(animated: false) }
        ScreenCatalog.flush(topPresented.view.window)
        for list in descendants(of: UICollectionView.self, in: topPresented.view) where list.window != nil {
            list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        }
        ScreenCatalog.flush(topPresented.view.window)
    }

    var topPresented: UIViewController {
        var top = host
        while let next = top.presentedViewController { top = next }
        return top
    }

    /// The frontmost sheet's own controls.
    var sheet: UIDriver { UIDriver(topPresented.view) }

    /// Scrolls the presented sheet's list to its end: SwiftUI builds rows (and
    /// their accessibility elements) only as they come on screen, and on a
    /// small phone Settings' last rows start below the fold.
    func scrollSheetToBottom() {
        guard let list = descendants(of: UICollectionView.self, in: topPresented.view).last(where: { $0.window != nil }) else { return }
        var stablePasses = 0
        for _ in 0..<8 {
            list.layoutIfNeeded()
            let previousHeight = list.contentSize.height
            let bottom = max(-list.adjustedContentInset.top,
                             list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: bottom), animated: false)
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            list.layoutIfNeeded()
            let updatedBottom = max(-list.adjustedContentInset.top,
                                    list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
            if abs(list.contentSize.height - previousHeight) < 0.5 && abs(list.contentOffset.y - updatedBottom) < 0.5 {
                stablePasses += 1
                if stablePasses >= 2 { break }
            } else {
                stablePasses = 0
            }
        }
    }

    private var tabBarController: UITabBarController? {
        func find(_ controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            return controller.children.lazy.compactMap(find).first
        }
        return find(host)
    }

    func show(tab index: Int) {
        let target: PitchPerfectTab = [.pitchPipe, .notes, .keys, .songs][index]
        if models.tab == target, tabBarController?.selectedIndex == index {
            return
        }
        models.tab = target
        window.layoutIfNeeded()
        let title = ["Pitch Pipe", "Notes", "Keys", "Songs"][index]
        ui.wait(5) {
            self.tabBarController?.selectedIndex == index
                && self.descendants(of: UINavigationBar.self, in: self.window).contains {
                    $0.window != nil && !$0.isHidden
                        && ($0.topItem?.title == title || (index == 3 && $0.topItem?.title == "Set Lists"))
                }
        }
        if index == 1 || index == 2 {
            ui.wait(5) {
                self.descendants(of: UICollectionView.self, in: self.window)
                    .contains { $0.window != nil && !$0.isHidden && $0.bounds.height > 100 }
            }
        }
        ScreenCatalog.flush(window)
    }

    var songs: SongListModel { models.songs }

    // MARK: Actions

    /// Toggle mode: each activation starts a note that keeps sounding.
    func pressInstrument(_ labels: [String], toggle: Bool) {
        show(tab: 0)
        for label in labels { ui.tap(label: label) }
    }

    func selectRange(high: Bool) {
        show(tab: 0)
        ui.tap(label: high ? "Octave range F to F" : "Octave range C to C")
    }

    func showMinorKeys() {
        show(tab: 2)
        models.keys.mode = .minor
        let middleMinor = SongEditorSpeech.name(for: (DPKey.minorKeys() as! [DPKey])[6], minor: true)
        ui.wait(5) { self.ui.exists(label: middleMinor) }
        ScreenCatalog.settleForCapture(0.2, window: window)
    }

    func pressSong(row: Int) {
        show(tab: 3)
        songs.press(DPSongsModel.sharedInstance.currentList.songs[row])
    }

    func editSongs() {
        show(tab: 3)
        // Edit is tapped on a list that is on screen, as a person would.
        let deadline = Date().addingTimeInterval(10)
        while !descendants(of: UICollectionView.self, in: window).contains(where: { $0.window != nil }),
              Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        ui.tap(id: "pencil")
    }

    func openSettings() { ui.tap(id: "gearshape") }

    func addSong() { ui.tap(id: "plus") }

    func editSong(row: Int) {
        songs.editSong(DPSongsModel.sharedInstance.currentList.songs[row])
    }

    func typeSongTitle(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        // The editor's toolbar can be in the tree a beat before its title field (CI saw
        // Done without the field), so wait for the field rather than crash the suite.
        let deadline = Date().addingTimeInterval(10)
        var field = descendants(of: UITextField.self, in: topPresented.view).first
        while field == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            field = descendants(of: UITextField.self, in: topPresented.view).first
        }
        guard let field else {
            XCTFail("The song editor never showed its title field", file: file, line: line)
            return
        }
        field.text = title
        field.sendActions(for: .editingChanged)
    }

    func pressEditorDone() { sheet.tap(id: "checkmark") }

    func manageSetLists() { songs.manageSetLists() }

    func addSongsFromAnotherList(choose rows: [IndexPath]) {
        songs.addSongsFromAnotherList()
        let groups = DPSongsModel.sharedInstance.addableSongs(for: DPSongsModel.sharedInstance.currentList)
        let labels = rows.map { row -> String in
            let song = groups[row.section].songs[row.row]
            return "\(song.name ?? ""), \(song.key?.friendlyName() ?? "")"
        }
        // The picker is presented from UIKit; on a slow CI runner it can take a few
        // seconds before its rows are on screen, rather than the Songs list beneath it.
        ui.wait(10) { self.topPresented !== self.host && labels.allSatisfy { self.sheet.exists(label: $0) } }
        for row in rows {
            let song = groups[row.section].songs[row.row]
            sheet.tap(label: "\(song.name ?? ""), \(song.key?.friendlyName() ?? "")")
        }
    }

    func promptNewSetList(typing text: String?) {
        show(tab: 3)
        ui.tap(id: "setlist.new")
        ui.wait(5) { self.topPresented is UIAlertController }
        if let text, let alert = topPresented as? UIAlertController {
            alert.pp_type(text)
        }
        ScreenCatalog.settleForCapture(0.35, window: window)
    }

    func confirmDelete(_ list: DPSongList) { songs.confirmDelete(list) }

    func showLogin() {
        host.present(UIHostingController(rootView: NavigationStack { LoginIntroScreen() }), animated: false)
    }

    func showPrivacyChoices() { TelemetryConsent.present(from: host) }

    /// The titles of every navigation bar on screen, sheets included.
    var navigationTitles: [String] {
        descendants(of: UINavigationBar.self, in: window).compactMap { $0.topItem?.title }
    }

    func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result = (root as? T).map { [$0] } ?? []
        for child in root.subviews { result += descendants(of: type, in: child) }
        return result
    }
}


/// Every hosted test starts from the same local state (no Firebase listeners,
/// no ad requests, no animations, one empty set list, nothing sounding) and
/// puts back whatever it changed.
@MainActor
class PitchPerfectTestCase: XCTestCase {
    private var savedDefaults: [String: Any] = [:]
    private var savedLists: [String: DPSongList] = [:]
    private(set) var app: HostedApp?

    override func setUp() async throws {
        await MainActor.run {
            let defaults = UserDefaults.standard
            savedDefaults = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("depollsoft.pitchperfect.") }
            savedLists = DPSongsModel.sharedInstance.songLists
            setenv("STORE_SCREENSHOTS", "1", 1)
            if FirebaseApp.app() == nil { FirebaseApp.configure() }
            UIView.setAnimationsEnabled(false)
            TestKeyboard.keepAlertFieldsFromRaisingTheKeyboard()
            DPSettingsModel.sharedInstance.detachFromFirestore()
            DPSettingsModel.sharedInstance.toggleNotes = false
            DPSettingsModel.sharedInstance.wakeLock = false
            DPSettingsModel.sharedInstance.classicPitchPipe = false
            DPSettingsModel.sharedInstance.referencePitch = DPSettingsModel.standardReferencePitch
            DPSettingsModel.sharedInstance.noteSound = DPNoteSoundPitchPipe
            DPPitchPipeModel().isFromFToF = false
            stopAll()
            DPSongsModel.sharedInstance.songLists = ["default": DPSongList(id: "default")]
            DPSongsModel.sharedInstance.currentListId = "default"
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            app?.tearDown()
            app = nil
            stopAll()
            let defaults = UserDefaults.standard
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("depollsoft.pitchperfect.") {
                defaults.removeObject(forKey: key)
            }
            for (key, value) in savedDefaults { defaults.set(value, forKey: key) }
            DPSongsModel.sharedInstance.songLists = savedLists
            // The test host never applies the stored tuning at launch; leave it at A440.
            DPNote.referencePitch = Double(DPSettingsModel.standardReferencePitch)
            DPNote.sound = DPNoteSoundPitchPipe
            DPNote.instrumentPlayer = nil
            WidgetInstrumentHook.start = nil
            WidgetInstrumentHook.stop = nil
            WidgetInstrumentHook.releaseSessionWhenIdle = nil
            NotificationCenter.default.post(name: .settingsChanged, object: DPSettingsModel.sharedInstance)
            UIView.setAnimationsEnabled(true)
            unsetenv("STORE_SCREENSHOTS")
        }
    }

    func stopAll() {
        NotePlayer.shared.stop(DPNote.commonNotes() as! [DPNote])
    }

    /// Mounts the whole app, full screen, in `style`.
    func launch(_ style: UIUserInterfaceStyle = .light) throws -> HostedApp {
        // Theme Default, as the UIKit captures had it, with the system appearance
        // set on the host scene, so the window follows it as a device's would and
        // no capture depends on the simulator's own appearance.
        UserDefaults.standard.set(0, forKey: "depollsoft.pitchperfect.theme")
        ScreenCatalog.scene?.traitOverrides.userInterfaceStyle = style
        let app = try HostedApp(style: style)
        self.app = app
        return app
    }

    /// Songs in My Songs, each in the given (or middle) major key.
    @discardableResult
    func seedSongs(_ names: [String], keys: [DPKey]? = nil) -> [DPPitchedSong] {
        let majors = DPKey.majorKeys() as! [DPKey]
        let songs = names.enumerated().map { index, name in
            let song = DPPitchedSong()
            song.name = name
            song.key = keys?[index] ?? majors[6]
            return song
        }
        DPSongsModel.sharedInstance.defaultSongList.songs = songs
        return songs
    }

    func customList(named name: String) throws -> DPSongList {
        try XCTUnwrap(DPSongsModel.sharedInstance.createList(named: name))
    }

    func settle(_ seconds: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line,
                until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "Timed out waiting", file: file, line: line)
    }
}
