//
//  DPSongListSyncEmulatorTests.swift
//  pitchperfectTests
//
//  The real sync path against the Firestore and Auth emulators: the set list
//  documents `users/{uid}/songLists/{listId}` that `DPSongsModel` writes, and
//  the changes that come back the other way.
//
//  Start the emulators with `scripts/firestore-emulator.sh pitchperfect` (other
//  ports: see `firestorePort`).
//  Without them the whole class skips rather than fails, so an ordinary
//  `xcodebuild test` run is unaffected.
//
//  Two clients are used: this device, and a second app signed in as the same
//  user, which stands in for the user's other device. Both are built from
//  synthetic options for the reserved `demo-pitchperfect` project, so nothing
//  here can address a real Firebase project, and neither touches the process's
//  default `FirebaseApp`.
//

import XCTest
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore
@testable import pitchperfect

final class DPSongListSyncEmulatorTests: XCTestCase {

    private static let host = "localhost"
    /// The emulators' ports: firebase.json's, unless the run names others
    /// (TEST_RUNNER_FIRESTORE_EMULATOR_PORT / TEST_RUNNER_AUTH_EMULATOR_PORT),
    /// for a machine where something else already holds 8080.
    private static let firestorePort = port("FIRESTORE_EMULATOR_PORT", otherwise: 8080)
    private static let authPort = port("AUTH_EMULATOR_PORT", otherwise: 9099)

    private static func port(_ variable: String, otherwise port: Int) -> Int {
        ProcessInfo.processInfo.environment[variable].flatMap(Int.init) ?? port
    }
    private static let projectID = "demo-pitchperfect"
    private static var configured: (local: FirebaseApp, remote: FirebaseApp)?

    private var uid = ""
    private var model: DPSongsModel!
    private var localDoc: DocumentReference!
    private var remoteDoc: DocumentReference!
    private var savedDefaults: [String: Any] = [:]

    // MARK: - Rig

    override func setUpWithError() throws {
        try XCTSkipUnless(
            DPSongListSyncEmulatorTests.isListening(DPSongListSyncEmulatorTests.firestorePort)
                && DPSongListSyncEmulatorTests.isListening(DPSongListSyncEmulatorTests.authPort),
            "the Firestore emulator is not listening on \(DPSongListSyncEmulatorTests.host):"
                + "\(DPSongListSyncEmulatorTests.firestorePort) "
                + "(start it with scripts/firestore-emulator.sh pitchperfect)"
        )
        saveAndClearDefaults()

        let apps = DPSongListSyncEmulatorTests.emulatorApps()

        // A fresh account per test, and two clients signed in as it: the rules
        // (`request.auth.uid == uid`) only let the second client touch these
        // documents if it is the same user.
        let email = "set-lists-\(UUID().uuidString)@example.invalid"
        let password = "emulator-password"
        let created: AuthDataResult = try signIn("create the emulator user") {
            Auth.auth(app: apps.local).createUser(withEmail: email, password: password, completion: $0)
        }
        uid = created.user.uid
        let signedIn: AuthDataResult = try signIn("sign the second device in") {
            Auth.auth(app: apps.remote).signIn(withEmail: email, password: password, completion: $0)
        }
        XCTAssertEqual(signedIn.user.uid, uid, "both clients must be the same user")

        localDoc = Firestore.firestore(app: apps.local).document("users/\(uid)")
        remoteDoc = Firestore.firestore(app: apps.remote).document("users/\(uid)")

        model = DPSongsModel()
        model.attachToFirestore(userDoc: localDoc, store: true)
        // The attachment uploads this device's home list; let that land first.
        awaitList("default") { $0.exists }
    }

    override func tearDown() {
        model?.detachFromFirestore()
        model = nil
        if let remoteDoc {
            let listed: QuerySnapshot? = awaitCallback("list the set lists to delete") {
                remoteDoc.collection("songLists").getDocuments(completion: $0)
            }
            for document in listed?.documents ?? [] {
                awaitError("delete \(document.documentID)") { document.reference.delete(completion: $0) }
            }
        }
        if let apps = DPSongListSyncEmulatorTests.configured {
            try? Auth.auth(app: apps.local).signOut()
            try? Auth.auth(app: apps.remote).signOut()
        }
        localDoc = nil
        remoteDoc = nil
        restoreDefaults()
        super.tearDown()
    }

    /// Firebase Auth stores its session in the keychain, which an unsigned test
    /// build (CI passes `CODE_SIGNING_ALLOWED=NO`) cannot reach. That is an
    /// environment limit, not a failure of the code under test, so it skips.
    private func signIn<T>(_ description: String,
                           _ work: (@escaping (T?, Error?) -> Void) -> Void) throws -> T {
        let done = expectation(description: description)
        var value: T?
        var failure: Error?
        work { result, error in
            value = result
            failure = error
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        if let failure = failure as NSError?,
           failure.domain == AuthErrorDomain,
           failure.code == AuthErrorCode.keychainError.rawValue {
            throw XCTSkip("Firebase Auth cannot reach the simulator keychain. Build this suite "
                          + "with code signing enabled (drop CODE_SIGNING_ALLOWED=NO).")
        }
        return try XCTUnwrap(value, "\(description) failed: \(failure.map(String.init(describing:)) ?? "no result")")
    }

    private static let defaultsKeys = [DPSongsModel.legacySongsKey, DPSongsModel.songListsKey,
                                       DPSongsModel.currentListKey, wakeLockKey, toggleNoteKey]

    private func saveAndClearDefaults() {
        let defaults = UserDefaults.standard
        for key in Self.defaultsKeys {
            if let value = defaults.object(forKey: key) { savedDefaults[key] = value }
            defaults.removeObject(forKey: key)
        }
    }

    private func restoreDefaults() {
        let defaults = UserDefaults.standard
        for key in Self.defaultsKeys {
            if let value = savedDefaults[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
    }

    private func song(_ name: String) -> DPPitchedSong {
        let song = DPPitchedSong()
        song.name = name
        song.key = DPKey.majorKeys()[6] as? DPKey
        return song
    }

    // MARK: - Tests

    func testSigningInToAnExistingAccountDropsListsTheAccountDoesNotHave() throws {
        // The account already has a list of its own …
        write("remote-set", ["name": "Remote set", "songs": [], "order": 0])
        awaitList("remote-set") { $0.exists }
        // … and this device made one while signed out.
        model.detachFromFirestore()
        let localOnly = try XCTUnwrap(model.createList(named: "Made offline"))
        model.currentListId = localOnly.id

        model.attachToFirestore(userDoc: localDoc, store: false, remoteWins: true)

        spinUntil("the account's list to arrive and the local-only one to go", timeout: 30) {
            self.model.songLists["remote-set"] != nil && self.model.songLists[localOnly.id] == nil
        }
        XCTAssertEqual(model.currentListId, DPSongsModel.defaultListId, "the tab falls back to My Songs")
        XCTAssertTrue(localOnly.isDeleted)
        // The discarded list was never uploaded.
        let listed: QuerySnapshot? = awaitCallback("list the account's set lists") {
            self.remoteDoc.collection("songLists").getDocuments(source: .server, completion: $0)
        }
        XCTAssertFalse((listed?.documents ?? []).contains { $0.documentID == localOnly.id })
    }

    func testLocalEditsProduceTheDocumentedDocuments() {
        guard model != nil else { return }
        let list = try! XCTUnwrap(model.createList(named: "Saturday show"))
        list.songs = [song("Blue Skies"), song("Shenandoah")]
        list.storeValue()

        var snapshot = awaitList(list.id) {
            self.titles($0) == ["Blue Skies", "Shenandoah"]
        }
        XCTAssertEqual(snapshot?.get("name") as? String, "Saturday show")
        XCTAssertEqual(order(snapshot), 0)
        XCTAssertEqual(Set(snapshot?.data()?.keys ?? [:].keys), ["name", "songs", "order"])

        // Renaming touches the name only; the songs keep their ids.
        let ids = songIds(snapshot)
        XCTAssertTrue(model.renameList(list, to: "Sunday show"))
        snapshot = awaitList(list.id) { ($0.get("name") as? String) == "Sunday show" }
        XCTAssertEqual(songIds(snapshot), ids, "a rename never moves songs")

        // Reordering rewrites `order` for every custom list.
        let second = try! XCTUnwrap(model.createList(named: "Afterglow"))
        awaitList(second.id) { $0.exists }
        XCTAssertTrue(model.reorderLists([second.id, list.id]))
        XCTAssertEqual(order(awaitList(second.id) { self.order($0) == 0 }), 0)
        XCTAssertEqual(order(awaitList(list.id) { self.order($0) == 1 }), 1)

        // A duplicate is its own document with fresh song ids.
        let copy = try! XCTUnwrap(model.duplicateList(list))
        let copySnapshot = awaitList(copy.id) { self.titles($0) == ["Blue Skies", "Shenandoah"] }
        XCTAssertEqual(copySnapshot?.get("name") as? String, "Sunday show copy")
        XCTAssertEqual(order(copySnapshot), 2)
        XCTAssertTrue(Set(songIds(copySnapshot)).isDisjoint(with: Set(ids)),
                      "copies across lists are independent songs")

        // Songs copied into another list travel the same way.
        model.copySongs(list.songs, to: second)
        let secondSnapshot = awaitList(second.id) { self.titles($0) == ["Blue Skies", "Shenandoah"] }
        XCTAssertTrue(Set(songIds(secondSnapshot)).isDisjoint(with: Set(ids)))

        // Deleting takes the document with it and leaves the others alone.
        XCTAssertTrue(model.deleteList(copy))
        awaitList(copy.id) { !$0.exists }
        XCTAssertEqual(order(awaitList(list.id) { $0.exists }), 1)
    }

    func testOfflineRenameReorderAndSongEditPreserveOtherDevicesFields() throws {
        let first = try XCTUnwrap(model.createList(named: "First"))
        let second = try XCTUnwrap(model.createList(named: "Second"))
        awaitList(first.id) { $0.exists }
        awaitList(second.id) { $0.exists }
        let store = localDoc.firestore
        awaitError("pause sync") { store.disableNetwork(completion: $0) }
        write(first.id, ["songs": [DPJsonSerializer.serialize(song("Remote"))]])
        write(second.id, ["name": "Remote name"])
        XCTAssertTrue(model.renameList(first, to: "Renamed"))
        XCTAssertTrue(model.reorderLists([second.id, first.id]))
        second.songs = [song("Local")]
        second.storeValue()
        awaitError("resume sync") { store.enableNetwork(completion: $0) }
        awaitError("flush offline edits") { store.waitForPendingWrites(completion: $0) }

        let a = awaitList(first.id) { $0.exists }
        let b = awaitList(second.id) { $0.exists }
        XCTAssertEqual(titles(a), ["Remote"])
        XCTAssertEqual(a?.get("name") as? String, "Renamed")
        XCTAssertEqual(order(a), 1)
        XCTAssertEqual(b?.get("name") as? String, "Remote name")
        XCTAssertEqual(titles(b), ["Local"])
        XCTAssertEqual(order(b), 0)
    }

    func testStaleEditsDoNotRecreateADeletedList() throws {
        let list = try XCTUnwrap(model.createList(named: "Going away"))
        awaitList(list.id) { $0.exists }
        let store = localDoc.firestore
        awaitError("pause sync") { store.disableNetwork(completion: $0) }
        awaitError("delete on the other device") {
            self.remoteDoc.collection("songLists").document(list.id).delete(completion: $0)
        }
        XCTAssertTrue(model.renameList(list, to: "Stale"))
        XCTAssertTrue(model.reorderLists([list.id]))
        list.songs = [song("Late")]
        list.storeValue()
        awaitError("resume sync") { store.enableNetwork(completion: $0) }
        awaitError("flush offline edits") { store.waitForPendingWrites(completion: $0) }

        let stored = awaitList(list.id) { _ in true }
        XCTAssertFalse(try XCTUnwrap(stored).exists)
        spinUntil("the deleted list to go away") { self.model.songLists[list.id] == nil }
    }

    func testDeletedDefaultIsReplacedLocallyUntilEdited() throws {
        let other = try XCTUnwrap(model.createList(named: "Keep me"))
        let old = model.defaultSongList
        old.songs = [song("Old")]
        old.storeValue()
        awaitList(old.id) { self.titles($0) == ["Old"] }
        awaitError("remove the home document from the other device") {
            self.remoteDoc.collection("songLists").document(old.id).delete(completion: $0)
        }
        spinUntil("discard the original home list") { old.isDeleted }
        let replacement = try XCTUnwrap(model.songLists[DPSongsModel.defaultListId])
        XCTAssertTrue(model.currentList === replacement)
        XCTAssertTrue(replacement.songs.isEmpty)
        XCTAssertTrue(model.songLists[other.id] === other)
        old.storeValue()
        awaitError("flush local changes") { self.localDoc.firestore.waitForPendingWrites(completion: $0) }
        XCTAssertFalse(try XCTUnwrap(awaitList(old.id) { _ in true }).exists)

        replacement.songs = [song("New")]
        replacement.storeValue()
        let restored = awaitList(replacement.id) { self.titles($0) == ["New"] }
        XCTAssertEqual(restored?.get("name") as? String, "Default")
    }

    func testRapidSignOutCannotReplayAnEditOverANewerRemoteSong() {
        let home = model.defaultSongList
        home.addSong(song("First"))
        home.storeValue()
        model.detachFromFirestore() // The completion is still enqueued on the main thread.
        awaitError("let the original write land") { self.localDoc.firestore.waitForPendingWrites(completion: $0) }
        write(home.id, ["songs": [DPJsonSerializer.serialize(song("Newer"))]])
        model.attachToFirestore(userDoc: localDoc, store: false)
        awaitError("flush local writes") { self.localDoc.firestore.waitForPendingWrites(completion: $0) }
        XCTAssertEqual(titles(awaitList(home.id) { $0.exists }), ["Newer"])
        spinUntil("receive the other device's song", timeout: 3) { self.model.defaultSongList.songs.first?.name == "Newer" }
    }

    func testExplicitSeedSupersedesAnOldQueue() {
        model.detachFromFirestore()
        let key = "depollsoft.pitchperfect.PendingHome.\(localDoc.path)"
        UserDefaults.standard.set(["name": "Stale"], forKey: key)
        model.defaultSongList.name = "Explicit"
        model.attachToFirestore(userDoc: localDoc, store: true)
        awaitError("flush explicit seed") { self.localDoc.firestore.waitForPendingWrites(completion: $0) }
        XCTAssertEqual(awaitList("default") { $0.exists }?.get("name") as? String, "Explicit")
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    func testMetadataOnlySeedAcknowledgementEnablesRollbackWithoutRepublishingTheList() {
        let store = localDoc.firestore
        model.detachFromFirestore()
        awaitError("pause sync") { store.disableNetwork(completion: $0) }
        let home = model.defaultSongList
        home.name = "Seed"
        model.attachToFirestore(userDoc: localDoc, store: true)
        // Keep the real seed listener, but send the next edit to a denied emulator path.
        let denied = store.document("denied/fixture")
        home.setParent(userRef: denied)

        var sawPending = false
        var acknowledged = false
        let listener = localDoc.collection("songLists").addSnapshotListener(includeMetadataChanges: true) { snapshot, _ in
            guard let snapshot, let seed = snapshot.documentChanges(includeMetadataChanges: true).first(where: {
                $0.document.get("name") as? String == "Seed"
            }) else { return }
            if seed.document.metadata.hasPendingWrites {
                sawPending = true
            } else if sawPending, snapshot.documentChanges.isEmpty {
                acknowledged = true
            }
        }
        defer { listener.remove() }
        spinUntil("the pending seed") { sawPending }
        UserDefaults.standard.removeObject(forKey: DPSongsModel.songListsKey)
        let observer = NotificationCenter.default.addObserver(forName: .songsChanged, object: model, queue: nil) { _ in
            XCTFail("a metadata-only acknowledgement should not republish the list")
        }
        awaitError("resume sync") { store.enableNetwork(completion: $0) }
        spinUntil("a metadata-only acknowledgement") { acknowledged }
        NotificationCenter.default.removeObserver(observer)
        XCTAssertNil(UserDefaults.standard.object(forKey: DPSongsModel.songListsKey))

        XCTAssertTrue(model.renameList(home, to: "Rejected"))
        spinUntil("the rejected edit to clear", timeout: 3) {
            UserDefaults.standard.object(forKey: "depollsoft.pitchperfect.PendingHome.\(denied.path)") == nil
        }
        XCTAssertEqual(home.name, "Seed")
        XCTAssertEqual(DPSongsModel().defaultSongList.name, "Seed")
    }

    func testPermanentlyRejectedWriteStopsMaskingRemoteFields() {
        // This demo-only path is intentionally outside the emulator's allowed user tree.
        let denied = localDoc.firestore.document("denied/fixture")
        let key = "depollsoft.pitchperfect.PendingHome.\(denied.path)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        model.defaultSongList.setParent(userRef: denied)
        XCTAssertTrue(model.renameList(model.defaultSongList, to: "Rejected"))
        spinUntil("discard a denied write", timeout: 3) { UserDefaults.standard.object(forKey: key) == nil }
        write("default", ["name": "Remote"])
        spinUntil("accept the remote name", timeout: 3) { self.model.defaultSongList.name == "Remote" }
    }

    func testRejectedRenameRestoresTheLastSnapshotToMemoryAndDisk() throws {
        let before = try XCTUnwrap(awaitList("default") { $0.exists })
        write("default", ["name": "Remote", "songs": [DPJsonSerializer.serialize(song("Encore"))]])
        let latest = try XCTUnwrap(awaitList("default") { $0.get("name") as? String == "Remote" })
        // Drive the order explicitly. The emulator rejects this write while no live
        // listener can deliver another snapshot to accidentally repair the list.
        model.detachFromFirestore()
        let denied = localDoc.firestore.document("denied/fixture")
        let home = model.defaultSongList
        home.setParent(userRef: denied)
        XCTAssertTrue(model.renameList(home, to: "Rejected"))
        home.restore(snapshot: before)
        home.restore(snapshot: latest)
        XCTAssertEqual(home.name, "Rejected")
        XCTAssertEqual(home.songs.map(\.name), ["Encore"])

        spinUntil("the rejected overlay to clear", timeout: 3) {
            UserDefaults.standard.object(forKey: "depollsoft.pitchperfect.PendingHome.\(denied.path)") == nil
        }
        XCTAssertEqual(home.name, "Remote")
        let saved = DPSongsModel().defaultSongList
        XCTAssertEqual(saved.name, "Remote")
        XCTAssertEqual(saved.songs.map(\.name), ["Encore"])
    }

    func testRejectedSongEditRestoresTheSnapshotEvenIfHomeWasRemoved() throws {
        let before = try XCTUnwrap(awaitList("default") { $0.exists })
        model.detachFromFirestore()
        let denied = localDoc.firestore.document("denied/fixture")
        let home = model.defaultSongList
        home.setParent(userRef: denied)
        home.addSong(song("Rejected song"))
        home.storeValue()
        home.restore(snapshot: before)
        home.restore(snapshot: nil)
        XCTAssertEqual(home.songs.map(\.name), ["Rejected song"])

        spinUntil("the rejected overlay to clear", timeout: 3) {
            UserDefaults.standard.object(forKey: "depollsoft.pitchperfect.PendingHome.\(denied.path)") == nil
        }
        XCTAssertTrue(home.songs.isEmpty)
        XCTAssertTrue(DPSongsModel().defaultSongList.songs.isEmpty)
    }

    func testFallbackCreationConfirmsTheFieldsNotInThePatchWithoutAListener() throws {
        let owner = localDoc.collection("profiles").document("standalone")
        let document = owner.collection("songLists").document("default")
        defer { awaitError("clean up the standalone home") { document.delete(completion: $0) } }
        let edits = HomeEdits(document: document, owner: owner.path) { _ in
            XCTFail("The emulator permits creation under this owner")
        }
        // With no snapshot listener, only the transaction can replace this stale baseline.
        edits.confirmed = ["name": "Before", "songs": [DPJsonSerializer.serialize(song("Old"))]]
        edits.enqueue(["name": "Created"])
        spinUntil("the fallback transaction to commit") { edits.pending.isEmpty }
        XCTAssertEqual(edits.confirmed["name"] as? String, "Created")
        XCTAssertTrue(try XCTUnwrap(edits.confirmed["songs"] as? [Any]).isEmpty)
    }

    func testFirstRejectedRenameAfterAConfirmedRemovalRestoresTheEmptyHome() {
        let old = model.defaultSongList
        let denied = localDoc.firestore.document("denied/fixture")
        model.attachToFirestore(userDoc: denied, store: false)
        model.replaceMissingHome()
        XCTAssertTrue(old.isDeleted)
        XCTAssertTrue(model.renameList(model.defaultSongList, to: "Rejected"))
        spinUntil("the rejected overlay to clear", timeout: 3) {
            UserDefaults.standard.object(forKey: "depollsoft.pitchperfect.PendingHome.\(denied.path)") == nil
        }
        XCTAssertEqual(model.defaultSongList.name, "Default")
        XCTAssertEqual(DPSongsModel().defaultSongList.name, "Default")
    }

    func testFirstRenameAfterSigningInWithNoHomeDocumentCreatesACompleteOne() throws {
        model.detachFromFirestore()
        let home = model.defaultSongList
        awaitError("clear the home document") {
            self.remoteDoc.collection("songLists").document(home.id).delete(completion: $0)
        }
        let unsynced = try XCTUnwrap(model.createList(named: "Unsynced"))
        model.attachToFirestore(userDoc: localDoc, store: false)
        spinUntil("the first server snapshot") { self.model.songLists[unsynced.id] == nil }
        XCTAssertFalse(try XCTUnwrap(awaitList(home.id) { _ in true }).exists)
        XCTAssertTrue(model.renameList(model.defaultSongList, to: "Home"))
        let updated = awaitList(home.id) { ($0.get("name") as? String) == "Home" }
        XCTAssertEqual((updated?.get("songs") as? [Any])?.count, 0)
    }

    func testHomeDocumentRecreatedElsewhereKeepsSongsDuringAnOfflineRename() throws {
        let original = model.defaultSongList
        awaitError("clear the home document") {
            self.remoteDoc.collection("songLists").document(original.id).delete(completion: $0)
        }
        spinUntil("the default to be removed") { original.isDeleted }
        let store = localDoc.firestore
        awaitError("pause sync") { store.disableNetwork(completion: $0) }
        write(original.id, ["name": "Default", "songs": [DPJsonSerializer.serialize(song("New elsewhere"))]])
        XCTAssertTrue(model.renameList(model.defaultSongList, to: "Updated name"))
        awaitError("resume sync") { store.enableNetwork(completion: $0) }
        awaitError("flush offline edits") { store.waitForPendingWrites(completion: $0) }
        let updated = awaitList(original.id) { $0.exists }
        XCTAssertEqual(updated?.get("name") as? String, "Updated name")
        XCTAssertEqual(titles(updated), ["New elsewhere"])
    }

    func testPendingNameOnAMissingHomeDoesNotKeepAnotherOwnersSongs() {
        model.detachFromFirestore()
        let key = "depollsoft.pitchperfect.PendingHome.\(localDoc.path)"
        UserDefaults.standard.set(["name": "Pending"], forKey: key)
        let home = model.defaultSongList
        home.addSong(song("Previous owner"))
        home.setParent(userRef: localDoc)
        home.restore(snapshot: nil)
        XCTAssertEqual(home.name, "Pending")
        XCTAssertTrue(home.songs.isEmpty)
    }

    func testExistingOwnerWithoutMySongsGetsNoPreviousOwnersSongsOrName() throws {
        model.detachFromFirestore()
        let previous = model.defaultSongList
        previous.name = "Private"
        previous.songs = [song("Private")]
        previous.storeValue()
        let local = try XCTUnwrap(model.createList(named: "Unsynced"))
        let owner = localDoc.collection("profiles").document("other")
        let home = remoteDoc.collection("profiles").document("other").collection("songLists").document("default")
        defer { awaitError("remove test home") { home.delete(completion: $0) } }
        model.attachToFirestore(userDoc: owner, store: false)
        spinUntil("receive the new owner's first snapshot") { self.model.songLists[local.id] == nil }
        XCTAssertTrue(previous.isDeleted)
        XCTAssertEqual(model.defaultSongList.name, "Default")
        XCTAssertTrue(model.defaultSongList.songs.isEmpty)
        XCTAssertTrue(model.renameList(model.defaultSongList, to: "Home"))
        spinUntil("the new owner's home to be stored") {
            let stored: DocumentSnapshot? = self.awaitCallback("read home") { home.getDocument(source: .server, completion: $0) }
            return (stored?.get("name") as? String) == "Home" && (stored?.get("songs") as? [Any])?.isEmpty == true
        }
    }

    func testOfflineHomeEditsKeepTheNewestNameAndSongsAfterReconnect() throws {
        try exerciseOfflineHomeEdits(reopen: false)
    }

    func testMissingHomeKeepsPendingChangesAcrossRelaunch() throws {
        try exerciseOfflineHomeEdits(reopen: true)
    }

    private func exerciseOfflineHomeEdits(reopen: Bool) throws {
        let original = model.defaultSongList
        awaitError("remove home document") {
            self.remoteDoc.collection("songLists").document(original.id).delete(completion: $0)
        }
        spinUntil("the original home to be discarded") { original.isDeleted }
        let store = localDoc.firestore
        awaitError("pause sync") { store.disableNetwork(completion: $0) }
        let home = model.defaultSongList
        XCTAssertTrue(model.renameList(home, to: "First"))
        home.addSong(song("A"))
        home.storeValue()
        XCTAssertTrue(model.renameList(home, to: "Second"))
        home.addSong(song("B"))
        home.storeValue()
        let pending = "depollsoft.pitchperfect.PendingHome.\(localDoc.path)"
        if reopen {
            // Restore the on-disk queue that would remain after a process exit without sign-out.
            let onDisk = try XCTUnwrap(UserDefaults.standard.dictionary(forKey: pending))
            model.detachFromFirestore()
            UserDefaults.standard.set(onDisk, forKey: pending)
            model = DPSongsModel()
        }
        // A repeated attachment for this owner must also preserve the in-flight edit.
        model.attachToFirestore(userDoc: localDoc, store: false)
        awaitError("resume sync") { store.enableNetwork(completion: $0) }
        let doc = awaitList(home.id) { ($0.get("name") as? String) == "Second" && self.titles($0) == ["A", "B"] }
        XCTAssertTrue(try XCTUnwrap(doc).exists)
        spinUntil("home edits to be acknowledged") { UserDefaults.standard.object(forKey: pending) == nil }
        XCTAssertEqual(model.defaultSongList.songs.map(\.name), ["A", "B"])
    }

    func testReattachingStopsThePreviousOwnersSnapshotStream() {
        // A second document tree under this test's uid simulates switching owners without
        // querying any account outside the emulator user's security rules.
        let nextOwner = localDoc.collection("profiles").document("next")
        let marker = remoteDoc.collection("profiles").document("next").collection("songLists").document("marker")
        defer { awaitError("clean up marker") { marker.delete(completion: $0) } }
        model.attachToFirestore(userDoc: nextOwner, store: false)
        write("old-owner", ["name": "Old owner", "songs": []])
        awaitError("publish the new owner's list") {
            marker.setData(["name": "Marker", "songs": []], completion: $0)
        }
        spinUntil("receive the new owner's list") { self.model.songLists["marker"] != nil }
        XCTAssertNil(model.songLists["old-owner"])
        XCTAssertNil(DPSongsModel().songLists["old-owner"])
    }

    func testDetachedListKeepsEditsLocal() throws {
        let list = try XCTUnwrap(model.createList(named: "Local"))
        awaitList(list.id) { $0.exists }
        model.detachFromFirestore()
        XCTAssertTrue(model.renameList(list, to: "Offline"))
        awaitError("flush local changes") { self.localDoc.firestore.waitForPendingWrites(completion: $0) }
        XCTAssertEqual(awaitList(list.id) { $0.exists }?.get("name") as? String, "Local")
        XCTAssertEqual(DPSongsModel().songLists[list.id]?.name, "Offline")
    }

    func testRemoteChangesUpdateTheLocalModel() {
        guard model != nil else { return }
        let local = try! XCTUnwrap(model.createList(named: "Saturday show"))
        awaitList(local.id) { $0.exists }

        // The user's other device adds a set list of its own.
        write("remote-show-k3f9", ["name": "Remote show", "songs": [], "order": 1])
        spinUntil("the remote list to reach this device") {
            self.model.songLists["remote-show-k3f9"] != nil
        }
        XCTAssertEqual(model.songLists["remote-show-k3f9"]?.name, "Remote show")
        XCTAssertEqual(model.songLists["remote-show-k3f9"]?.order, 1)

        // …renames it, and moves it ahead of this device's list.
        write("remote-show-k3f9", ["name": "Remote encore", "order": 0])
        spinUntil("the remote rename to reach this device") {
            self.model.songLists["remote-show-k3f9"]?.name == "Remote encore"
        }
        write(local.id, ["order": 1])
        spinUntil("the remote reorder to reach this device") {
            self.model.songLists["remote-show-k3f9"]?.order == 0 && self.model.songLists[local.id]?.order == 1
        }
        XCTAssertEqual(model.orderedLists.map(\.id), ["default", "remote-show-k3f9", local.id])

        // Deleting the current list elsewhere falls this device back to My Songs
        // without taking the Songs tab anywhere.
        model.currentListId = local.id
        XCTAssertEqual(model.currentListId, local.id)
        let removed = model.songLists[local.id]
        awaitError("the other device to delete its list") {
            self.remoteDoc.collection("songLists").document(local.id).delete(completion: $0)
        }
        spinUntil("the remote deletion to reach this device") {
            self.model.songLists[local.id] == nil
        }
        XCTAssertTrue(removed?.isDeleted == true, "a list deleted elsewhere can never be stored back from here")
        XCTAssertEqual(model.currentListId, "default")
        XCTAssertTrue(model.currentList === model.defaultSongList)
        let stored = UserDefaults.standard.dictionary(forKey: DPSongsModel.songListsKey)
        XCTAssertNil(stored?[local.id], "a remote delete drops the local entry too")
        XCTAssertNotNil(stored?["remote-show-k3f9"], "and never resurrects what it deleted")
    }

    // MARK: - Settings

    /// Toggle Notes and Wake Lock follow the account both ways, and a value that
    /// arrives from the account is not written back to it. The classic pitch pipe
    /// is how this device lays out the tab, and never reaches the account.
    func testSettingsFollowTheAccountBothWays() {
        let settings = DPSettingsModel()
        settings.attachToFirestore(userDoc: localDoc)
        defer { settings.detachFromFirestore() }

        // The other device turns Toggle Notes on; this one only reads it.
        awaitError("the other device turns Toggle Notes on") {
            self.remoteDoc.setData(["toggleNotes": true], merge: true, completion: $0)
        }
        spinUntil("Toggle Notes to arrive", timeout: 30) { settings.toggleNotes }
        // Give any write this device would make time to reach the server.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
        let afterRead: DocumentSnapshot? = awaitCallback("read the account") {
            self.remoteDoc.getDocument(source: .server, completion: $0)
        }
        XCTAssertNil(afterRead?.get("wakeLock"), "a value read from the account is not echoed, nor others filled in")

        // This device turns Wake Lock on; the account has it.
        settings.classicPitchPipe = true
        defer { settings.classicPitchPipe = false }
        settings.wakeLock = true
        var afterWrite: DocumentSnapshot?
        let deadline = Date(timeIntervalSinceNow: 30)
        repeat {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            afterWrite = awaitCallback("read the account") { self.remoteDoc.getDocument(source: .server, completion: $0) }
        } while afterWrite?.get("wakeLock") as? Bool != true && Date() < deadline
        XCTAssertEqual(afterWrite?.get("wakeLock") as? Bool, true)
        XCTAssertEqual(afterWrite?.get("toggleNotes") as? Bool, true)
        XCTAssertNil(afterWrite?.get("classicPitchPipe"), "the classic pitch pipe stays on this device")
    }

    // MARK: - Reading and writing from the second client

    private func write(_ listId: String, _ value: [String: Any]) {
        awaitError("the other device to write \(listId)") {
            self.remoteDoc.collection("songLists").document(listId)
                .setData(value, merge: true, completion: $0)
        }
    }

    private func titles(_ snapshot: DocumentSnapshot?) -> [String] {
        songField(snapshot, "Name")
    }

    private func songIds(_ snapshot: DocumentSnapshot?) -> [String] {
        songField(snapshot, "Id")
    }

    private func songField(_ snapshot: DocumentSnapshot?, _ key: String) -> [String] {
        let raw = snapshot?.get("songs") as? [[String: Any]] ?? []
        return raw.compactMap { $0[key] as? String }
    }

    private func order(_ snapshot: DocumentSnapshot?) -> Int? {
        (snapshot?.get("order") as? NSNumber)?.intValue
    }

    /// Re-reads one set list document from the second client, straight from the
    /// server, until it matches.
    @discardableResult
    private func awaitList(_ listId: String,
                           timeout: TimeInterval = 30,
                           file: StaticString = #filePath,
                           line: UInt = #line,
                           _ matches: @escaping (DocumentSnapshot) -> Bool) -> DocumentSnapshot? {
        let reference = remoteDoc.collection("songLists").document(listId)
        let deadline = Date(timeIntervalSinceNow: timeout)
        var latest: DocumentSnapshot?
        repeat {
            latest = awaitCallback("read \(listId)", timeout: timeout) {
                reference.getDocument(source: .server, completion: $0)
            }
            if let latest, matches(latest) { return latest }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        } while Date() < deadline
        XCTFail("Timed out waiting for \(listId); document was \(latest?.data() ?? [:])",
                file: file, line: line)
        return latest
    }

    // MARK: - Waiting

    private func spinUntil(_ description: String,
                           timeout: TimeInterval = 30,
                           file: StaticString = #filePath,
                           line: UInt = #line,
                           _ condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertTrue(condition(), "Timed out waiting for \(description)", file: file, line: line)
    }

    @discardableResult
    private func awaitCallback<T>(_ description: String,
                                  timeout: TimeInterval = 30,
                                  file: StaticString = #filePath,
                                  line: UInt = #line,
                                  _ work: (@escaping (T?, Error?) -> Void) -> Void) -> T? {
        let done = expectation(description: description)
        var value: T?
        var failure: Error?
        work { result, error in
            value = result
            failure = error
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        if let failure { XCTFail("\(description) failed: \(failure)", file: file, line: line) }
        return value
    }

    private func awaitError(_ description: String,
                            timeout: TimeInterval = 30,
                            file: StaticString = #filePath,
                            line: UInt = #line,
                            _ work: (@escaping (Error?) -> Void) -> Void) {
        let done = expectation(description: description)
        var failure: Error?
        work { error in
            failure = error
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        if let failure { XCTFail("\(description) failed: \(failure)", file: file, line: line) }
    }

    // MARK: - Emulator plumbing

    /// Two Firebase apps pointed at the emulators, configured once for the whole process.
    private static func emulatorApps() -> (local: FirebaseApp, remote: FirebaseApp) {
        if let configured { return configured }
        let apps = (local: configure(named: "pitchperfectEmulatorDevice"),
                    remote: configure(named: "pitchperfectEmulatorOtherDevice"))
        configured = apps
        return apps
    }

    private static func configure(named name: String) -> FirebaseApp {
        if let existing = FirebaseApp.app(name: name) { return existing }
        // Well-formed but meaningless credentials: they belong to no Firebase project at all.
        // `FirebaseApp.configure` validates the shape of the app id (`1:<number>:ios:<hex>`) and
        // refuses to register the app otherwise, so this one is shaped like a real id.
        let options = FirebaseOptions(googleAppID: "1:1:ios:0000000000000001", gcmSenderID: "1")
        options.projectID = projectID
        // Firebase Installations refuses an app whose key is not shaped like a real one (`A`
        // plus 38 characters), and refusing takes Firestore's auth provider down with it.
        options.apiKey = "AIzaSyEmulatorOnlyEmulatorOnlyEmulator0"
        FirebaseApp.configure(name: name, options: options)
        let app = FirebaseApp.app(name: name)!
        Auth.auth(app: app).useEmulator(withHost: host, port: authPort)
        let firestore = Firestore.firestore(app: app)
        let settings = firestore.settings
        settings.host = "\(host):\(firestorePort)"
        settings.isSSLEnabled = false
        settings.cacheSettings = MemoryCacheSettings()
        firestore.settings = settings
        return app
    }

    private static func isListening(_ port: Int) -> Bool {
        guard let socket = try? Socket(host: host, port: port) else { return false }
        socket.close()
        return true
    }

    /// A one-shot TCP connect, so a missing emulator skips the suite instead of timing out in it.
    private final class Socket {
        private let descriptor: Int32

        init(host: String, port: Int) throws {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                                 ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil,
                                 ai_addr: nil, ai_next: nil)
            var info: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &info) == 0, let first = info else {
                throw CocoaError(.fileNoSuchFile)
            }
            defer { freeaddrinfo(info) }
            descriptor = socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
            guard descriptor >= 0 else { throw CocoaError(.fileNoSuchFile) }
            guard connect(descriptor, first.pointee.ai_addr, first.pointee.ai_addrlen) == 0 else {
                Darwin.close(descriptor)
                throw CocoaError(.fileNoSuchFile)
            }
        }

        func close() { Darwin.close(descriptor) }
    }
}
