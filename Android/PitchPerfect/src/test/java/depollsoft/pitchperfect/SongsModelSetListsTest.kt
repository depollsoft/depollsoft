package depollsoft.pitchperfect

import android.os.Looper
import com.google.android.gms.tasks.TaskCompletionSource
import com.google.android.gms.tasks.Tasks
import com.google.firebase.firestore.CollectionReference
import com.google.firebase.firestore.DocumentReference
import com.google.firebase.firestore.DocumentSnapshot
import com.google.firebase.firestore.EventListener
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.FirebaseFirestoreException
import com.google.firebase.firestore.ListenerRegistration
import com.google.firebase.firestore.QuerySnapshot
import com.google.firebase.firestore.SetOptions
import com.google.firebase.firestore.SnapshotMetadata
import com.google.firebase.firestore.Transaction
import depollsoft.lib.activity.RichApplication
import depollsoft.lib.json.JsonSerializer
import depollsoft.lib.toMap
import depollsoft.lib.util.Preferences
import depollsoft.pitchperfect.lib.Key
import depollsoft.pitchperfect.lib.Note
import depollsoft.pitchperfect.lib.PitchedSong
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import java.util.concurrent.TimeUnit
import org.robolectric.annotation.Config

/**
 * The set list rules from `docs/pitchperfect-set-lists.md`, exercised against the model alone.
 *
 * [SongsModel] is a process-wide singleton, so each test rebuilds the map down to a single
 * `default` list rather than trying to make a second instance.
 */
@RunWith(RobolectricTestRunner::class)
@Config(application = RichApplication::class)
class SongsModelSetListsTest {
    private val model get() = SongsModel.get()

    @Before
    fun setUp() {
        Preferences.setTestMode(true)
        Preferences.clearTestValues()
        val default = SongList(SongsModel.DEFAULT_ID)
        default.name = "Default"
        model.songLists = mapOf(SongsModel.DEFAULT_ID to default)
        model.currentListId = SongsModel.DEFAULT_ID
    }

    @After
    fun tearDown() {
        model.detachFromFirestore()
        val default = SongList(SongsModel.DEFAULT_ID)
        default.name = "Default"
        model.songLists = mapOf(SongsModel.DEFAULT_ID to default)
        Preferences.setTestMode(false)
    }

    private fun song(
        title: String,
        keyIndex: Int = 0,
    ): PitchedSong =
        PitchedSong().apply {
            name = title
            key = Key.getMajorKeys()[keyIndex]
        }

    // ==================== Songs that leave the screen stop sounding ====================

    /** In toggle mode a song sounds until its row is pressed again; these take the row away. */
    private fun playing(
        listId: String,
        title: String,
        keyIndex: Int,
    ): PitchedSong {
        Note.setPlayer(ScreenTestSupport.silentPlayer)
        val song = song(title, keyIndex)
        model.songLists.getValue(listId).addSong(song)
        song.play()
        assertTrue(song.isPlaying)
        return song
    }

    @Test
    fun removingASoundingSongSilencesIt() {
        val song = playing(SongsModel.DEFAULT_ID, "Heart", 2)
        try {
            model.defaultSongList.removeSong(song)
            assertFalse(song.isPlaying)
        } finally {
            song.stop()
            Note.setPlayer(Note.DEFAULT_PLAYER)
        }
    }

    @Test
    fun deletingAListSilencesItsSongs() {
        val id = model.createList("Saturday show")
        val song = playing(id, "Heart", 3)
        try {
            model.deleteList(id)
            assertFalse(song.isPlaying)
        } finally {
            song.stop()
            Note.setPlayer(Note.DEFAULT_PLAYER)
        }
    }

    @Test
    fun aListDroppedBecauseTheAccountLacksItSilencesItsSongs() {
        val id = model.createList("Saturday show")
        val song = playing(id, "Heart", 4)
        try {
            model.localListsAfterRemoteWins(model.songLists, remoteIds = emptySet())
            assertFalse(song.isPlaying)
        } finally {
            song.stop()
            Note.setPlayer(Note.DEFAULT_PLAYER)
        }
    }

    // ==================== Display names ====================

    @Test
    fun theLegacySeedNameReadsAsMySongs() {
        assertEquals("My Songs", model.displayName(model.defaultSongList))
    }

    @Test
    fun aBlankNameReadsAsMySongs() {
        model.defaultSongList.name = "   "
        assertEquals("My Songs", model.displayName(model.defaultSongList))
    }

    @Test
    fun aRenamedDefaultListShowsItsOwnName() {
        model.renameList(SongsModel.DEFAULT_ID, "Chorus book")
        assertEquals("Chorus book", model.displayName(model.defaultSongList))
    }

    // ==================== Name validation ====================

    @Test
    fun anEmptyNameIsRejected() {
        assertEquals(SongsModel.NameError.EMPTY, model.validateName("   "))
    }

    @Test
    fun aNameLongerThanSixtyCharactersIsRejected() {
        assertNull(model.validateName("a".repeat(60)))
        assertEquals(SongsModel.NameError.TOO_LONG, model.validateName("a".repeat(61)))
    }

    @Test
    fun theReservedNameIsRejectedWhateverItsCase() {
        assertEquals(SongsModel.NameError.RESERVED, model.validateName("Default"))
        assertEquals(SongsModel.NameError.RESERVED, model.validateName("  default "))
    }

    @Test
    fun aNameCollidingWithAnotherListsDisplayNameIsRejected() {
        model.createList("Saturday show")
        assertEquals(SongsModel.NameError.DUPLICATE, model.validateName("saturday  SHOW"))
        // "my songs" collides with the default list, whose stored name is the legacy seed.
        assertEquals(SongsModel.NameError.DUPLICATE, model.validateName("my songs"))
    }

    @Test
    fun renamingAListToItsOwnNameIsAllowed() {
        val id = model.createList("Saturday show")
        assertNull(model.validateName("Saturday show", excludingId = id))
        assertEquals(SongsModel.NameError.DUPLICATE, model.validateName("Saturday show"))
    }

    @Test
    fun namesAreNormalizedBeforeUse() {
        val id = model.createList("  Saturday   show  ")
        assertEquals("Saturday show", model.displayName(id))
    }

    // ==================== Ids ====================

    @Test
    fun anIdIsASlugPlusFourBase36Characters() {
        val id = model.createList("Saturday Show!")
        assertTrue(id, Regex("^saturday-show-[a-z0-9]{4}$").matches(id))
    }

    @Test
    fun aNameWithNoSlugSafeCharactersFallsBackToList() {
        val id = model.createList("!!! ???")
        assertTrue(id, Regex("^list-[a-z0-9]{4}$").matches(id))
    }

    @Test
    fun renamingNeverChangesTheId() {
        val id = model.createList("Saturday show")
        model.renameList(id, "Sunday show")
        assertTrue(model.songLists.containsKey(id))
        assertEquals("Sunday show", model.displayName(id))
    }

    // ==================== Persistence ====================

    /** Count map writes directly, since observers can coalesce multiple updates. */
    private fun <T> withLocalWrites(expected: Int, edit: () -> T): T =
        Mockito.mockStatic(Preferences::class.java, Mockito.CALLS_REAL_METHODS).use { preferences ->
            val result = edit()
            preferences.verify(
                { Preferences.set(Mockito.eq("depollsoft.pitchperfect.SongLists"), Mockito.anyMap<String, SongList>()) },
                Mockito.times(expected),
            )
            result
        }

    @Test
    fun localEditsStoreTheMapOncePerChange() {
        val id = withLocalWrites(1) { model.createList("Saturday show") }
        withLocalWrites(1) { model.renameList(id, "Sunday show") }
        withLocalWrites(0) { model.renameList(id, " Sunday  show ") }
        model.songLists.getValue(id).addSong(song("Blue Skies"))
        withLocalWrites(1) { model.duplicateList(id) }
    }

    @Test
    fun aBlankNameStillPersistsANewList() {
        val documents = attachDocuments()
        val id = withLocalWrites(1) { model.createList("  ") }
        assertEquals("", model.songLists.getValue(id).name)
        assertEquals(id, model.displayName(id))
        val document = documents.getValue(id)
        Mockito.verify(document).set(mapOf("name" to "", "songs" to emptyList<Any>(), "order" to 0L), SetOptions.merge())
        Mockito.verifyNoMoreInteractions(document)
    }

    /** Give each id its own document so a write to the source cannot pass for a copy. */
    private fun attachDocuments(): Map<String, DocumentReference> {
        val user = Mockito.mock(DocumentReference::class.java)
        val collection = Mockito.mock(CollectionReference::class.java)
        val documents = mutableMapOf<String, DocumentReference>()
        Mockito.`when`(user.path).thenReturn("users/owner")
        Mockito.`when`(user.collection("songLists")).thenReturn(collection)
        Mockito.`when`(collection.document(Mockito.anyString())).thenAnswer {
            documents.getOrPut(it.getArgument(0)) { Mockito.mock(DocumentReference::class.java) }
        }
        model.attachToFirestore(user, "owner", store = false)
        return documents
    }

    @Test
    fun createStoresTheWholeListAndRenameUpdatesOnlyItsName() {
        val documents = attachDocuments()
        val id = model.createList(" Saturday   show ")
        val document = documents.getValue(id)
        val fields = mapOf("name" to "Saturday show", "songs" to emptyList<Any>(), "order" to 0L)
        Mockito.verify(document).set(fields, SetOptions.merge())

        model.renameList(id, " Sunday   show ")
        Mockito.verify(document).update(mapOf("name" to "Sunday show"))
        model.renameList(id, "Sunday show")
        Mockito.verifyNoMoreInteractions(document)
    }

    @Test
    fun reorderUpdatesOnlyPositionEvenIfAnotherDeviceHasChangedTheSongs() {
        val documents = attachDocuments()
        val first = model.createList("First")
        val second = model.createList("Second")
        val a = documents.getValue(first)
        val b = documents.getValue(second)
        Mockito.clearInvocations(a, b)

        withLocalWrites(1) { model.reorderLists(listOf(second, first)) }

        Mockito.verify(a).update("order", 1L)
        Mockito.verify(b).update("order", 0L)
        Mockito.verifyNoMoreInteractions(a, b)
    }

    @Test
    fun detachSeversOldReferencesIncludingAnOutstandingUndo() {
        val documents = attachDocuments()
        val id = model.createList("Local")
        val removed = model.createList("Removed")
        val deleted = model.songLists.getValue(removed)
        model.deleteList(removed)
        val previous = documents.values.toTypedArray()
        Mockito.clearInvocations(*previous)

        model.detachFromFirestore()
        model.renameList(id, "Offline")
        model.defaultSongList.addSong(song("One"))
        model.restoreList(deleted)
        Mockito.verifyNoInteractions(*previous)

        val rebound = attachDocuments()
        model.renameList(id, "Reattached")
        Mockito.verify(rebound.getValue(id)).update(mapOf("name" to "Reattached"))
        Mockito.verifyNoInteractions(*previous)
    }

    @Test
    fun undoCannotUploadListsFromAnotherAccount() {
        attachDocuments()
        val id = model.createList("Private list")
        val list = model.songLists.getValue(id)
        model.deleteList(id)
        model.detachFromFirestore()
        val next = attachDocuments()
        model.restoreList(list)
        assertFalse(model.songLists.containsKey(id))
        next[id]?.let { Mockito.verifyNoInteractions(it) }
    }

    @Test
    fun rejectedHomeFieldDoesNotHideTheNextRemoteValueOrDiscardANewerEdit() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val failure = FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED)
        val first = TaskCompletionSource<Void>()
        Mockito.doReturn(first.task, Tasks.forResult<Void>(null)).`when`(doc).update(Mockito.anyMap<String, Any>())
        model.defaultSongList.name = "Rejected"
        model.defaultSongList.name = "Newer"
        first.setException(failure)
        shadowOf(Looper.getMainLooper()).idle()
        Mockito.verify(doc).update(mapOf("name" to "Newer"))
        assertFalse(model.defaultSongList.hasPendingHomeEdits())

        Mockito.doReturn(Tasks.forException<Void>(failure)).`when`(doc).update(Mockito.anyMap<String, Any>())
        model.defaultSongList.name = "Rejected again"
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(model.defaultSongList.hasPendingHomeEdits())
        assertNull(Preferences.get<String?>("depollsoft.pitchperfect.PendingHome.users/owner"))
        Mockito.verify(doc).update(mapOf("name" to "Rejected again"))
    }

    private fun homeSnapshot(name: String, title: String, echo: Boolean = false): DocumentSnapshot {
        val snapshot = Mockito.mock(DocumentSnapshot::class.java)
        val metadata = Mockito.mock(SnapshotMetadata::class.java)
        Mockito.`when`(snapshot.metadata).thenReturn(metadata)
        Mockito.`when`(snapshot.exists()).thenReturn(true)
        Mockito.`when`(metadata.hasPendingWrites()).thenReturn(echo)
        Mockito.`when`(snapshot.getString("name")).thenReturn(name)
        val songs = listOf(JsonSerializer.serialize(song(title)).toMap())
        Mockito.`when`(snapshot.get("songs", Any::class.java)).thenReturn(songs)
        Mockito.`when`(snapshot.data).thenReturn(mapOf("name" to name, "songs" to songs))
        return snapshot
    }

    @Test
    fun deniedRenameRestoresTheLatestServerNameOnScreenAndDiskWithoutEchoing() {
        PitchPerfectApplication.registerStorageAliases()
        Preferences.setTestMode(false)
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val result = TaskCompletionSource<Void>()
        Mockito.doReturn(result.task).`when`(doc).update(Mockito.anyMap<String, Any>())
        val home = model.defaultSongList
        home.name = "Denied"
        home.restore(homeSnapshot("Older", "Old"))
        home.restore(homeSnapshot("Newest", "Keep"))
        home.restore(homeSnapshot("Denied", "Keep", echo = true))
        model.songLists = model.songLists // Persist the overlaid snapshot, as the listener does.
        assertEquals("Denied", home.name)
        val retained = home.songs.single()

        result.setException(FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Newest", home.name)
        assertTrue(retained === home.songs.single())
        val saved = Preferences.get<Map<String, SongList>>("depollsoft.pitchperfect.SongLists").getValue(SongsModel.DEFAULT_ID)
        assertEquals("Newest", saved.name)
        assertEquals("Keep", saved.songs.single().name)
        Mockito.verify(doc).update(mapOf("name" to "Denied"))
        Mockito.verifyNoMoreInteractions(doc)
    }

    @Test
    fun deniedSongEditHonorsMissingHomeAndLeavesANewerRenamePending() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val result = TaskCompletionSource<Void>()
        val rename = TaskCompletionSource<Void>()
        Mockito.doReturn(result.task, rename.task).`when`(doc).update(Mockito.anyMap<String, Any>())
        val home = model.defaultSongList
        home.addSong(song("Denied"))
        home.name = "Newer"
        home.restore(homeSnapshot("Older", "Old"))
        home.restore(null)
        assertEquals("Denied", home.songs.single().name)

        result.setException(FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED))
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(home.songs.isEmpty())
        assertEquals("Newer", home.name)
        assertTrue(home.hasPendingHomeEdits())
        Mockito.verify(doc).update(mapOf("name" to "Newer"))
    }

    @Test
    fun aLaterRejectionRestoresTheAcknowledgedNameInsteadOfAnOlderSnapshot() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val first = TaskCompletionSource<Void>()
        val second = TaskCompletionSource<Void>()
        Mockito.doReturn(first.task, second.task).`when`(doc).update(Mockito.anyMap<String, Any>())
        val home = model.defaultSongList
        home.name = "Accepted"
        home.restore(homeSnapshot("Older", "Keep"))
        home.name = "Rejected"
        first.setResult(null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Rejected", home.name)
        second.setException(FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Accepted", home.name)
    }

    /** Run transaction attempts explicitly. Delay completion so edits and snapshots can interleave. */
    private fun pendingHomeRename(vararg reads: DocumentSnapshot): TaskCompletionSource<Void> {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val completion = TaskCompletionSource<Void>()
        val denied = FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED)
        val missing = FirebaseFirestoreException("Missing", FirebaseFirestoreException.Code.NOT_FOUND)
        val firestore = Mockito.mock(FirebaseFirestore::class.java) { call ->
            if (call.method.name == "runTransaction") {
                val block = call.getArgument<Transaction.Function<*>>(0)
                for (read in reads) {
                    val tx = Mockito.mock(Transaction::class.java, Mockito.RETURNS_SELF)
                    Mockito.`when`(tx.get(doc)).thenReturn(read)
                    block.apply(tx)
                    if (read.exists()) {
                        Mockito.verify(tx).update(doc, mapOf("name" to "Created"))
                    } else {
                        Mockito.verify(tx).set(doc, mapOf("name" to "Created", "songs" to emptyList<Any>()))
                    }
                }
                completion.task
            } else {
                Mockito.RETURNS_DEFAULTS.answer(call)
            }
        }
        Mockito.`when`(doc.firestore).thenReturn(firestore)
        Mockito.doReturn(Tasks.forException<Void>(missing), Tasks.forException<Void>(denied))
            .`when`(doc).update(Mockito.anyMap<String, Any>())
        val home = model.defaultSongList
        home.restore(homeSnapshot("Previous", "Old song"))
        home.name = "Created"
        shadowOf(Looper.getMainLooper()).idle()
        return completion
    }

    @Test
    fun successfulFallbackCreateConfirmsEmptySongsBeforeALaterSongRejection() {
        val completion = pendingHomeRename(Mockito.mock(DocumentSnapshot::class.java))
        val home = model.defaultSongList
        home.addSong(song("Rejected"))
        completion.setResult(null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Created", home.name)
        assertTrue(home.songs.isEmpty())
    }

    @Test
    fun deniedFallbackCreationUsesTheMissingDocumentRead() {
        val completion = pendingHomeRename(Mockito.mock(DocumentSnapshot::class.java))
        completion.setException(FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Default", model.defaultSongList.name)
    }

    @Test
    fun retriedFallbackUsesTheLastReadOfTheRecreatedHome() {
        val completion = pendingHomeRename(
            Mockito.mock(DocumentSnapshot::class.java),
            homeSnapshot("Other device", "Remote song"),
        )
        val home = model.defaultSongList
        home.addSong(song("Rejected"))
        completion.setResult(null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Created", home.name)
        assertEquals("Remote song", home.songs.single().name)
    }

    @Test
    fun newerSnapshotSupersedesTheFallbackRead() {
        val completion = pendingHomeRename(homeSnapshot("Other device", "Remote song"))
        val home = model.defaultSongList
        home.addSong(song("Rejected"))
        home.restore(homeSnapshot("Newer", "Newer song"))
        completion.setResult(null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Created", home.name)
        assertEquals("Newer song", home.songs.single().name)
    }

    @Test
    fun failureBeforeATransactionReadDoesNotAssumeAMissingHome() {
        val completion = pendingHomeRename()
        completion.setException(FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Previous", model.defaultSongList.name)
    }

    @Test
    fun firstRejectedRenameAfterAConfirmedRemovalRestoresTheEmptyHome() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val failure = FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED)
        Mockito.doReturn(Tasks.forException<Void>(failure)).`when`(doc).update(Mockito.anyMap<String, Any>())
        val previous = model.defaultSongList
        model.songLists = model.replaceMissingHome(model.songLists)
        assertTrue(previous.isDeleted)
        model.defaultSongList.name = "Rejected"
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Default", model.defaultSongList.name)
        assertTrue(model.defaultSongList.songs.isEmpty())
        Mockito.verify(doc).update(mapOf("name" to "Rejected"))
        Mockito.verifyNoMoreInteractions(doc)
    }

    @Test
    fun rejectedWriteFromADetachedOwnerCannotRestoreThatOwnersSnapshot() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val oldWrite = TaskCompletionSource<Void>()
        Mockito.doReturn(oldWrite.task).`when`(doc).update(Mockito.anyMap<String, Any>())
        val home = model.defaultSongList
        home.name = "Rejected"
        home.restore(homeSnapshot("Previous owner", "Old song"))
        model.detachFromFirestore()
        attachDocuments()
        home.restore(homeSnapshot("Next owner", "New song"))
        oldWrite.setException(FirebaseFirestoreException("Denied", FirebaseFirestoreException.Code.PERMISSION_DENIED))
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals("Next owner", home.name)
        assertEquals("New song", home.songs.single().name)
    }

    @Test
    fun cancelledHomeWriteRemainsPendingUntilADelayedRetrySucceeds() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        Mockito.doReturn(Tasks.forCanceled<Void>(), Tasks.forResult<Void>(null))
            .`when`(doc).update(Mockito.anyMap<String, Any>())
        model.defaultSongList.name = "Cancelled"
        val looper = shadowOf(Looper.getMainLooper())
        looper.idle()
        assertTrue(model.defaultSongList.hasPendingHomeEdits())
        looper.idleFor(2, TimeUnit.SECONDS)
        Mockito.verify(doc, Mockito.times(2)).update(mapOf("name" to "Cancelled"))
        assertFalse(model.defaultSongList.hasPendingHomeEdits())
    }

    @Test
    fun aPendingNameAloneDoesNotRetainAnotherOwnersSongsOnAMissingHome() {
        model.defaultSongList.addSong(song("Previous owner"))
        Preferences.set("depollsoft.pitchperfect.PendingHome.users/owner", """{"name":"Pending"}""")
        val owner = Mockito.mock(DocumentReference::class.java)
        val lists = Mockito.mock(CollectionReference::class.java)
        Mockito.`when`(owner.path).thenReturn("users/owner")
        Mockito.`when`(owner.collection("songLists")).thenReturn(lists)
        Mockito.`when`(lists.document("default")).thenReturn(Mockito.mock(DocumentReference::class.java))
        model.defaultSongList.setParent(owner)
        model.defaultSongList.restore(null)
        assertEquals("Pending", model.defaultSongList.name)
        assertTrue(model.defaultSongList.songs.isEmpty())
    }

    @Test
    fun transientHomeFailuresBackOffAndRecoverWithoutAnotherEdit() {
        val doc = attachDocuments().getValue(SongsModel.DEFAULT_ID)
        val failure = Tasks.forException<Void>(
            FirebaseFirestoreException("Offline", FirebaseFirestoreException.Code.UNAVAILABLE),
        )
        Mockito.doReturn(failure, failure, Tasks.forResult<Void>(null)).`when`(doc).update(Mockito.anyMap<String, Any>())
        model.defaultSongList.name = "Queued"
        val looper = shadowOf(Looper.getMainLooper())
        looper.idle()
        Mockito.verify(doc).update(mapOf("name" to "Queued"))
        looper.idleFor(10, TimeUnit.SECONDS)
        Mockito.verify(doc, Mockito.times(3)).update(mapOf("name" to "Queued"))
        assertFalse(model.defaultSongList.hasPendingHomeEdits())
    }

    @Test
    fun queuedSnapshotFromAnEarlierAttachmentIsIgnoredEvenWithTheSameDocument() {
        val callbacks = mutableListOf<EventListener<QuerySnapshot>>()
        val collection = Mockito.mock(CollectionReference::class.java) { call ->
            when (call.method.name) {
                "addSnapshotListener" -> {
                    callbacks.add(call.getArgument(1))
                    Mockito.mock(ListenerRegistration::class.java)
                }
                "document" -> Mockito.mock(DocumentReference::class.java)
                else -> Mockito.RETURNS_DEFAULTS.answer(call)
            }
        }
        val owner = Mockito.mock(DocumentReference::class.java)
        Mockito.`when`(owner.path).thenReturn("users/owner")
        Mockito.`when`(owner.collection("songLists")).thenReturn(collection)
        model.attachToFirestore(owner, "owner", store = false)
        model.detachFromFirestore()
        model.attachToFirestore(owner, "owner", store = false)
        assertEquals(2, callbacks.size)

        val stale = Mockito.mock(QuerySnapshot::class.java)
        callbacks.first().onEvent(stale, null)
        Mockito.verifyNoInteractions(stale)
    }

    @Test
    fun storedCustomListsWithoutTheDefaultStillOpenToMySongs() {
        val custom = SongList("custom")
        Preferences.set("depollsoft.pitchperfect.SongLists", mapOf(custom.id to custom))
        val reloaded = SongsModel::class.java.getDeclaredConstructor().apply { isAccessible = true }.newInstance()

        assertEquals(SongsModel.DEFAULT_ID, reloaded.currentList.id)
        assertEquals(listOf(SongsModel.DEFAULT_ID, "custom"), reloaded.orderedLists.map { it.id })
    }

    @Test
    fun duplicatingSendsOnlyTheCompleteCopy() {
        model.defaultSongList.addSongs(listOf(song("Blue Skies"), song("Shenandoah", 3)))
        val documents = attachDocuments()
        val id = model.duplicateList(SongsModel.DEFAULT_ID)!!
        val document = documents.getValue(id)
        val songs = model.songLists.getValue(id).songs.map { JsonSerializer.serialize(it).toMap() }
        assertEquals(2, songs.size)
        val fields = mapOf("name" to "My Songs copy", "songs" to songs, "order" to 0L)
        Mockito.verify(document).set(fields, SetOptions.merge())
        Mockito.verifyNoMoreInteractions(document)
        Mockito.verifyNoInteractions(documents.getValue(SongsModel.DEFAULT_ID))
    }

    // ==================== Ordering ====================

    @Test
    fun createWritesTheNextOrderAndDefaultStaysPinnedFirst() {
        val first = model.createList("Alpha")
        val second = model.createList("Beta")
        assertEquals(0L, model.songLists[first]!!.order)
        assertEquals(1L, model.songLists[second]!!.order)
        assertEquals(
            listOf(SongsModel.DEFAULT_ID, first, second),
            model.orderedLists.map { it.id },
        )
    }

    @Test
    fun unorderedListsSortAfterOrderedOnesByDisplayName() {
        val ordered = model.createList("Zulu")
        val legacyB = model.createList("Bravo")
        val legacyA = model.createList("Alpha")
        model.songLists[legacyA]!!.order = null
        model.songLists[legacyB]!!.order = null
        model.songLists[ordered]!!.order = 0L
        assertEquals(
            listOf(SongsModel.DEFAULT_ID, ordered, legacyA, legacyB),
            model.orderedLists.map { it.id },
        )
    }

    @Test
    fun reorderRewritesOrderDenselyOverEveryCustomList() {
        val a = model.createList("Alpha")
        val b = model.createList("Bravo")
        val c = model.createList("Charlie")
        model.reorderLists(listOf(c, a, b))
        assertEquals(0L, model.songLists[c]!!.order)
        assertEquals(1L, model.songLists[a]!!.order)
        assertEquals(2L, model.songLists[b]!!.order)
        assertEquals(
            listOf(SongsModel.DEFAULT_ID, c, a, b),
            model.orderedLists.map { it.id },
        )
    }

    // ==================== Duplicate ====================

    @Test
    fun duplicateNamesCountUp() {
        val source = model.createList("Saturday show")
        val first = model.duplicateList(source)!!
        assertEquals("Saturday show copy", model.displayName(first))
        val second = model.duplicateList(source)!!
        assertEquals("Saturday show copy 2", model.displayName(second))
        val third = model.duplicateList(source)!!
        assertEquals("Saturday show copy 3", model.displayName(third))
    }

    @Test
    fun duplicateDeepCopiesEverySongWithAFreshId() {
        val source = model.createList("Saturday show")
        model.songLists[source]!!.addSong(song("Blue Skies"))
        model.songLists[source]!!.addSong(song("Shenandoah", 3))

        val copyId = model.duplicateList(source)!!
        val original = model.songLists[source]!!.songs
        val copy = model.songLists[copyId]!!.songs

        assertEquals(listOf("Blue Skies", "Shenandoah"), copy.map { it.name })
        assertEquals(original.map { it.key }, copy.map { it.key })
        original.zip(copy).forEach { (left, right) ->
            assertNotEquals("copies are independent songs", left.id, right.id)
        }
        // Editing the copy must leave the source alone.
        copy[0].name = "Renamed"
        assertEquals("Blue Skies", original[0].name)
    }

    @Test
    fun duplicateOrdersAfterEveryExistingList() {
        val source = model.createList("Saturday show")
        model.createList("Afterglow")
        val copyId = model.duplicateList(source)!!
        assertEquals(2L, model.songLists[copyId]!!.order)
    }

    // ==================== Delete ====================

    @Test
    fun deletingTheCurrentListFallsBackToDefault() {
        val id = model.createList("Saturday show")
        model.currentListId = id
        assertEquals(id, model.currentListId)

        model.deleteList(id)
        assertEquals(SongsModel.DEFAULT_ID, model.currentListId)
        assertFalse(model.songLists.containsKey(id))
    }

    @Test
    fun theDefaultListCannotBeDeleted() {
        model.deleteList(SongsModel.DEFAULT_ID)
        assertTrue(model.songLists.containsKey(SongsModel.DEFAULT_ID))
    }

    @Test
    fun aCurrentListThatVanishesReadsAsDefault() {
        val id = model.createList("Saturday show")
        model.currentListId = id
        // As a remote REMOVED change would leave it.
        model.songLists = model.songLists - id
        assertEquals(SongsModel.DEFAULT_ID, model.currentListId)
        assertEquals(SongsModel.DEFAULT_ID, model.currentList.id)
    }

    // ==================== Clear all ====================

    @Test
    fun clearAllEmptiesMySongsAndDeletesEveryOtherList() {
        model.defaultSongList.addSong(song("Blue Skies"))
        val id = model.createList("Saturday show")
        model.songLists[id]!!.addSong(song("Shenandoah"))
        model.currentListId = id

        model.clearAll()

        assertEquals(setOf(SongsModel.DEFAULT_ID), model.songLists.keys)
        assertEquals(0, model.defaultSongList.songs.size)
        assertEquals(SongsModel.DEFAULT_ID, model.currentListId)
    }

    @Test
    fun aCopyOfAMaximumLengthNameStillFitsTheLimit() {
        val longest = "S".repeat(60)
        val id = model.createList(longest)
        val copy = model.duplicateList(id)!!
        val copyName = model.displayName(copy)
        assertEquals(60, copyName.length)
        assertTrue(copyName.endsWith(" copy"))
        assertNull("a generated name passes the same validation as a typed one", model.validateName(copyName, copy))

        val second = model.duplicateList(id)!!
        val secondName = model.displayName(second)
        assertEquals(60, secondName.length)
        assertTrue(secondName.endsWith(" copy 2"))
    }

    // ==================== Signing in ====================

    @Test
    fun remoteWinsKeepsMySongsAndTheAccountsListsOnly() {
        val kept = model.createList("Saturday show")
        val dropped = model.createList("Made offline")
        val droppedList = model.songLists[dropped]!!
        model.currentListId = dropped

        val survivors = model.localListsAfterRemoteWins(model.songLists, setOf(kept, "unknown-elsewhere"))

        assertEquals(setOf(SongsModel.DEFAULT_ID, kept), survivors.keys)
        assertTrue("a discarded list can never write itself back", droppedList.isDeleted)
        assertFalse(model.songLists[kept]!!.isDeleted)
    }

    @Test
    fun anAccountCreatedByThisSignInIsNew() {
        assertTrue(model.isNewAccount(createdAt = 1_000L, lastSignInAt = 1_800L))
        assertFalse(model.isNewAccount(createdAt = 1_000L, lastSignInAt = 1_000L + 120_000L))
        assertFalse("unknown stamps never count as new", model.isNewAccount(null, 5L))
    }

    // ==================== Addable songs ====================

    @Test
    fun addableSongsOmitsTitleAndKeyMatchesInTheTarget() {
        val target = model.createList("Saturday show")
        model.defaultSongList.addSong(song("Blue Skies"))
        model.defaultSongList.addSong(song("Shenandoah", 3))
        // Same title in a different case, same key: already there.
        model.songLists[target]!!.addSong(song("blue skies"))

        val addable = model.addableSongs(target)
        assertEquals(1, addable.size)
        assertEquals(SongsModel.DEFAULT_ID, addable[0].first.id)
        assertEquals(listOf("Shenandoah"), addable[0].second.map { it.name })
    }

    @Test
    fun addableSongsMatchKeysByValueNotByInstance() {
        // Every song restored from Firestore or preferences carries its own Key instance, and
        // Key defines equals without hashCode, so a match must not depend on identity.
        val target = model.createList("Saturday show")
        val shared = Key.getMajorKeys()[2]
        model.defaultSongList.addSong(song("Blue Skies", 2))
        model.songLists[target]!!.addSong(
            PitchedSong().apply {
                name = "Blue Skies"
                key = Key(shared.note, shared.keyType, shared.numAccidentals)
            },
        )
        assertEquals(emptyList<Any>(), model.addableSongs(target))
    }

    @Test
    fun aDeletedListNeverWritesItselfBack() {
        val id = model.createList("Saturday show")
        val stale = model.songLists[id]!!
        stale.addSong(song("Blue Skies"))
        model.currentListId = id

        model.deleteList(id)
        // An editor that was open on one of its songs saves after the delete landed.
        stale.addSong(song("Shenandoah"))
        stale.name = "Renamed too late"
        stale.storeValue()

        assertTrue(stale.isDeleted)
        assertNull(model.songLists[id])
        assertEquals(SongsModel.DEFAULT_ID, model.currentListId)
    }

    @Test
    fun aSameTitledSongInAnotherKeyIsStillAddable() {
        val target = model.createList("Saturday show")
        model.defaultSongList.addSong(song("Blue Skies", 0))
        model.songLists[target]!!.addSong(song("Blue Skies", 4))
        assertEquals(1, model.addableSongs(target).size)
        assertTrue(model.hasAddableSongs(target))
    }

    @Test
    fun aListWithNothingToOfferIsNotASection() {
        val target = model.createList("Saturday show")
        assertEquals(emptyList<Any>(), model.addableSongs(target))
        assertFalse(model.hasAddableSongs(target))
    }

    @Test
    fun copySongsAppendsDeepCopiesWithFreshIds() {
        val target = model.createList("Saturday show")
        model.defaultSongList.addSong(song("Blue Skies"))
        model.defaultSongList.addSong(song("Shenandoah", 3))

        val sources = model.defaultSongList.songs.toList()
        model.copySongs(sources, target)

        val copied = model.songLists[target]!!.songs
        assertEquals(listOf("Blue Skies", "Shenandoah"), copied.map { it.name })
        sources.zip(copied).forEach { (left, right) ->
            assertNotEquals(left.id, right.id)
            assertEquals(left.key, right.key)
        }
    }

    // ==================== Tracking ====================

    @Test
    fun creatingAListNotifiesListTrackers() {
        var updates = 0
        val watch = depollsoft.lib.state.watchState(read = { model.trackLists() }) { updates++ }
        fun settle() {
            depollsoft.lib.state.SnapshotNotifications.flush()
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        }
        settle()
        val before = updates
        model.createList("Saturday show")
        settle()
        assertTrue("creating a list re-renders the list UI", updates > before)

        val after = updates
        model.renameList(model.orderedLists.last().id, "Sunday show")
        settle()
        assertTrue("renaming a list re-renders the list UI", updates > after)
        watch.stop()
    }
}
