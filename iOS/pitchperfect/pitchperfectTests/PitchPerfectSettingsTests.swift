import SwiftUI
import UIKit
import XCTest
@testable import pitchperfect

/// An account the tests control.
@MainActor
private final class FakeAccount {
    var signedIn = false
    var signOuts = 0
    var deleteResult: Error?
    var pendingDelete: ((Error?) -> Void)?

    var service: AccountService {
        AccountService(
            isSignedIn: { [self] in self.signedIn },
            userDescription: { "Google: singer@example.com" },
            signOut: { [self] in self.signedIn = false; self.signOuts += 1 },
            deleteAccount: { [self] completion in self.pendingDelete = completion }
        )
    }
}

@MainActor
final class SettingsModelTests: PitchPerfectTestCase {
    func testSwitchesWriteThroughAndFollowTheStore() {
        let model = SettingsModel(account: FakeAccount().service)
        XCTAssertFalse(model.toggleNotes)
        model.setToggleNotes(true)
        XCTAssertTrue(DPSettingsModel.sharedInstance.toggleNotes)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "depollsoft.pitchperfect.ToggleNote"))
        model.setWakeLock(true)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "depollsoft.pitchperfect.WakeLock"))
        // A change from elsewhere (another device, through Firestore) shows at once.
        DPSettingsModel.sharedInstance.toggleNotes = false
        XCTAssertFalse(model.toggleNotes)
    }

    func testTuningStartsAtA440AndAChoiceRetunesTheNotes() throws {
        let model = SettingsModel(account: FakeAccount().service)
        XCTAssertEqual(model.referencePitch, 440)
        model.setReferencePitch(442)
        XCTAssertEqual(DPSettingsModel.sharedInstance.referencePitch, 442)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "depollsoft.pitchperfect.ReferencePitch"), 442)
        XCTAssertEqual(model.referencePitch, 442)
        XCTAssertEqual(NotePlayer.shared.referencePitch, 442, "screens showing a frequency redraw")
        let a4 = try XCTUnwrap((DPNote.commonNotes() as! [DPNote]).first { $0.friendlyName == "A" && $0.octave == 4 && abs($0.frequency - 440) < 1e-9 })
        XCTAssertEqual(a4.tunedFrequency, 442, accuracy: 1e-9)
        XCTAssertEqual(a4.frequency, 440, accuracy: 1e-9, "the stored A440 frequency is kept")
        XCTAssertEqual(NotePlayer.shared.frequency(of: a4), 442, accuracy: 1e-9)
    }

    func testAnUnexpectedTuningIsRefused() {
        let model = SettingsModel(account: FakeAccount().service)
        model.setReferencePitch(1000)
        XCTAssertEqual(DPSettingsModel.sharedInstance.referencePitch, 440)
        UserDefaults.standard.set(12, forKey: "depollsoft.pitchperfect.ReferencePitch")
        XCTAssertEqual(DPSettingsModel.sharedInstance.referencePitch, 440, "a bad stored value reads as A440")
    }

    func testASyncedTuningThisVersionCannotUseFallsBackToA440() {
        let settings = DPSettingsModel.sharedInstance
        settings.referencePitch = 442
        settings.applyRemote(wakeLock: nil, toggleNotes: nil, referencePitch: 1000)
        XCTAssertEqual(settings.referencePitch, 440)
        XCTAssertEqual(DPNote.referencePitch, 440)
        settings.applyRemote(wakeLock: nil, toggleNotes: nil, referencePitch: 431)
        XCTAssertEqual(settings.referencePitch, 431, "an uncommon value in range is kept")
        XCTAssertEqual(NotePlayer.shared.referencePitch, 431)
    }

    func testAnUncommonTuningIsOfferedAmongTheChoices() {
        XCTAssertEqual(Array(DPSettingsModel.referencePitchChoices(current: 431).prefix(4)), [415, 430, 431, 432])
        XCTAssertEqual(DPSettingsModel.referencePitchChoices(current: 440), DPSettingsModel.commonReferencePitches)
    }

    func testAnySettingsChangeResyncsTheNotePlayersTuning() {
        // As at launch: the tuning is applied without a notification, then one follows.
        DPNote.referencePitch = 435
        XCTAssertEqual(NotePlayer.shared.referencePitch, 440)
        NotificationCenter.default.post(name: .settingsChanged, object: DPSettingsModel.sharedInstance)
        XCTAssertEqual(NotePlayer.shared.referencePitch, 435)
        DPNote.referencePitch = 440
        NotificationCenter.default.post(name: .settingsChanged, object: DPSettingsModel.sharedInstance)
        XCTAssertEqual(NotePlayer.shared.referencePitch, 440)
    }

    func testTuningChoicesNameTheHistoricalAndStandardPitches() {
        XCTAssertTrue(DPSettingsModel.commonReferencePitches.contains(440))
        XCTAssertEqual(SettingsModel.tuningLabel(415), "415 Hz (Baroque)")
        XCTAssertEqual(SettingsModel.tuningLabel(440), "440 Hz (Standard)")
        XCTAssertEqual(SettingsModel.tuningLabel(442), "442 Hz")
    }

    func testTheThemeIsStored() {
        let model = SettingsModel(account: FakeAccount().service)
        model.setTheme(2)
        XCTAssertEqual(DPTheme.storedTheme, 2)
        XCTAssertEqual(model.theme, 2)
        model.setTheme(0)
    }

    func testLoggingInOpensSignInAndADismissedSheetStopsTheSpinner() {
        let account = FakeAccount()
        let model = SettingsModel(account: account.service)
        XCTAssertEqual(model.accountTitle, "Log in")
        model.logInOrOut()
        XCTAssertTrue(model.showingSignIn)
        XCTAssertTrue(model.signingIn)
        // The UIKit screen left this spinner turning when sign-in was cancelled.
        model.signInDismissed()
        XCTAssertFalse(model.signingIn)
        XCTAssertFalse(model.showingSignIn)
    }

    func testSigningInShowsLogOutAndDeleteAccount() {
        let account = FakeAccount()
        let model = SettingsModel(account: account.service)
        model.logInOrOut()
        account.signedIn = true
        model.signedIn(isNewUser: true)
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.accountTitle, "Log out")
        model.requestDelete()
        XCTAssertEqual(model.deleteTitle, "Delete Account Google: singer@example.com")
        model.cancelDelete()
        model.logInOrOut()
        XCTAssertEqual(account.signOuts, 1)
        XCTAssertFalse(model.isSignedIn)
    }

    func testDeletingTheAccountSignsOutOnSuccess() throws {
        let account = FakeAccount()
        account.signedIn = true
        let model = SettingsModel(account: account.service)
        model.requestDelete()
        XCTAssertTrue(model.confirmingDelete)
        XCTAssertTrue(model.deleting)
        model.confirmDelete()
        XCTAssertFalse(model.confirmingDelete)
        try XCTUnwrap(account.pendingDelete)(nil)
        XCTAssertFalse(model.deleting)
        XCTAssertEqual(account.signOuts, 1)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.deleteError)
    }

    func testAFailedDeleteExplainsAndKeepsTheAccount() throws {
        let account = FakeAccount()
        account.signedIn = true
        let model = SettingsModel(account: account.service)
        model.requestDelete()
        model.confirmDelete()
        try XCTUnwrap(account.pendingDelete)(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Offline"]))
        XCTAssertEqual(model.deleteError,
                       "Something went wrong and your account was not deleted. Please try again. (Offline)")
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(account.signOuts, 0)
    }

    func testCancellingADeleteStopsItsSpinner() {
        let model = SettingsModel(account: FakeAccount().service)
        model.requestDelete()
        model.cancelDelete()
        XCTAssertFalse(model.deleting)
        XCTAssertFalse(model.confirmingDelete)
    }

    func testPrivateBuildsShowTheirBuildAndPR() throws {
        let model = SettingsModel(account: FakeAccount().service)
        XCTAssertEqual(model.isPrivateBuild, !(Bundle.main.object(forInfoDictionaryKey: "PrivateBuildNumber") as? String ?? "").isEmpty)
        XCTAssertTrue(model.buildDescription.hasPrefix("Build "))
        XCTAssertTrue(model.buildDescription.contains(" · PR #"))
    }

    func testWakeLockKeepsTheScreenOn() {
        DPSettingsModel.sharedInstance.wakeLock = true
        WakeLock.apply()
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        DPSettingsModel.sharedInstance.wakeLock = false
        WakeLock.apply()
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
    }
}

/// Settings as every tab opens it.
@MainActor
final class PitchPerfectSettingsPresentationTests: PitchPerfectTestCase {
    func testEveryTabOpensSettingsAndDoneClosesIt() throws {
        let app = try launch()
        for index in 0..<4 {
            app.show(tab: index)
            if index == 3 { XCTAssertEqual(app.ui.label(id: "gearshape"), "Settings") }
            app.ui.tap(id: "gearshape")
            // The sheet's bar lands a beat after the sheet.
            settle { app.topPresented !== app.host && app.navigationTitles.contains("Settings") }
            let sheet = app.sheet
            XCTAssertTrue(app.navigationTitles.contains("Settings"))
            for label in ["Toggle Notes", "Wake Lock", "Tuning", "Sound", "Theme"] {
                XCTAssertTrue(sheet.elements.contains { ($0.accessibilityLabel ?? "").contains(label) }, label)
            }
            // The account and privacy rows start below the fold on a small phone.
            app.scrollSheetToBottom()
            for label in ["Log in", "Privacy choices"] {
                XCTAssertTrue(sheet.elements.contains { ($0.accessibilityLabel ?? "").contains(label) }, label)
            }
            XCTAssertEqual(sheet.label(id: "checkmark"), "Done")
            // All tabs reuse the same sheet and its scroll position. Leave the
            // top rows visible for the next tab on small phones.
            app.resetSettings()
            sheet.tap(id: "checkmark")
            settle { app.topPresented === app.host }
            XCTAssertEqual(app.models.tab, [.pitchPipe, .notes, .keys, .songs][index])
        }
    }

    func testTheSwitchesPersistAndShowTheirStateWhenReopened() throws {
        let app = try launch()
        app.ui.tap(id: "gearshape")
        settle { app.sheet.elements.contains { ($0.accessibilityLabel ?? "").hasPrefix("Wake Lock") } }
        for label in ["Toggle Notes", "Wake Lock"] {
            let toggle = try XCTUnwrap(app.sheet.elements.first { ($0.accessibilityLabel ?? "").hasPrefix(label) })
            XCTAssertEqual(toggle.accessibilityValue, "0")
            XCTAssertTrue(toggle.accessibilityActivate())
        }
        settle { DPSettingsModel.sharedInstance.toggleNotes && DPSettingsModel.sharedInstance.wakeLock }
        XCTAssertTrue(DPSettingsModel.sharedInstance.toggleNotes)
        XCTAssertTrue(DPSettingsModel.sharedInstance.wakeLock)
        app.sheet.tap(id: "checkmark")
        settle { app.topPresented === app.host }
        app.ui.tap(id: "gearshape")
        settle { app.topPresented !== app.host }
        for label in ["Toggle Notes", "Wake Lock"] {
            XCTAssertEqual(app.sheet.elements.first { ($0.accessibilityLabel ?? "").hasPrefix(label) }?.accessibilityValue, "1")
        }
        app.sheet.tap(id: "checkmark")
        settle { app.topPresented === app.host }
    }

    func testPrivacyChoicesOpensFromSettings() throws {
        let app = try launch()
        app.ui.tap(id: "gearshape")
        settle { app.topPresented !== app.host }
        app.scrollSheetToBottom()
        app.sheet.tap(label: "Privacy choices")
        settle { app.navigationTitles.contains("Privacy choices") }
        XCTAssertTrue(app.sheet.exists(label: "Usage analytics"))
        XCTAssertTrue(app.sheet.exists(label: "Crash reports"))
        XCTAssertTrue(app.sheet.exists(label: "Save choices"))
    }

    func testTheLoginScreenOffersSignInAndSkips() throws {
        let app = try launch()
        app.showLogin()
        settle { app.navigationTitles.contains("Log In To Pitch Perfect") }
        XCTAssertTrue(app.sheet.exists(label: "Sign up or log in"))
        let intro = app.topPresented
        app.sheet.tap(label: "Sign up or log in")
        // FirebaseUI's picker, with its email field, over the login screen.
        settle { UIDriver(app.topPresented.view).exists(id: "email-field") }
        XCTAssertTrue(intro.presentedViewController != nil)
        app.topPresented.dismiss(animated: false)
        settle { app.topPresented === intro }
        app.sheet.tap(label: "Skip")
        settle { app.topPresented === app.host }
    }
}

@MainActor
final class PrivacyChoicesModelTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "PrivacyChoicesModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testChoicesStartOffAndSaveWhatWasSet() {
        let model = PrivacyChoicesModel(choices: PrivacyChoices(defaults: defaults), adPrivacyRequired: false)
        XCTAssertFalse(model.analytics)
        XCTAssertFalse(model.crashes)
        XCTAssertFalse(model.showsAdPrivacy)
        model.analytics = true
        model.save()
        let saved = PrivacyChoices(defaults: defaults)
        XCTAssertTrue(saved.hasChosen)
        XCTAssertTrue(saved.analytics)
        XCTAssertFalse(saved.crashes)
    }

    func testDecliningBothRecordsAChoice() {
        defaults.set(true, forKey: "telemetry.chosen")
        defaults.set(true, forKey: "telemetry.analytics")
        defaults.set(true, forKey: "telemetry.crashes")
        let model = PrivacyChoicesModel(choices: PrivacyChoices(defaults: defaults), adPrivacyRequired: true)
        XCTAssertTrue(model.analytics)
        XCTAssertTrue(model.showsAdPrivacy)
        model.declineBoth()
        let saved = PrivacyChoices(defaults: defaults)
        XCTAssertTrue(saved.hasChosen)
        XCTAssertFalse(saved.analytics)
        XCTAssertFalse(saved.crashes)
    }
}

@MainActor
final class SongEditorModelTests: XCTestCase {
    func testANewSongStartsInCMajor() {
        let model = SongEditorModel(title: "", key: nil)
        XCTAssertEqual(model.selectedKey.friendlyName(), "C")
        XCTAssertFalse(model.isMinor)
    }

    func testFlippingTheModeKeepsTheSignature() {
        let majors = DPKey.majorKeys() as! [DPKey]
        let model = SongEditorModel(title: "Blue Skies", key: majors[8])
        XCTAssertEqual(model.selectedKey.numAccidentals, 2)
        model.isMinor = true
        XCTAssertEqual(model.selectedKey.numAccidentals, 2, "the relative minor shares the signature")
        XCTAssertTrue(model.minorKeys.contains { $0.isEqual(model.selectedKey) })
    }

    func testABlankTitleIsRequiredAndTypingClearsTheError() {
        let model = SongEditorModel(title: "   ", key: nil)
        let focus = model.titleFocusRequest
        XCTAssertFalse(model.requireTitle())
        XCTAssertTrue(model.titleErrorVisible)
        XCTAssertEqual(model.titleFocusRequest, focus + 1, "the field is focused")
        model.title = "Blue Skies"
        model.titleChanged()
        XCTAssertFalse(model.titleErrorVisible)
        XCTAssertTrue(model.requireTitle())
        XCTAssertEqual(model.trimmedTitle, "Blue Skies")
    }

    func testTappingTheChosenKeyChangesNothing() {
        let majors = DPKey.majorKeys() as! [DPKey]
        let model = SongEditorModel(title: "", key: majors[6])
        model.tap(majors[6])
        XCTAssertTrue(model.selectedKey.isEqual(majors[6]))
        model.tap(majors[7])
        XCTAssertTrue(model.selectedKey.isEqual(majors[7]))
    }
}
