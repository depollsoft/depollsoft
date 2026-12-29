package depollsoft.pitchperfect

import android.os.Handler
import android.os.Looper
import com.google.android.gms.tasks.Task
import com.google.firebase.firestore.DocumentReference
import com.google.firebase.firestore.DocumentSnapshot
import com.google.firebase.firestore.FirebaseFirestoreException
import com.google.firebase.firestore.SetOptions
import com.google.firebase.firestore.getField
import depollsoft.lib.json.JsonSerializer
import depollsoft.lib.state.StateField
import depollsoft.lib.state.StateList
import depollsoft.lib.toMap
import depollsoft.lib.util.Preferences
import depollsoft.pitchperfect.lib.PitchedSong
import org.json.JSONObject
import java.util.Collections
import java.util.IdentityHashMap
import java.util.concurrent.atomic.AtomicReference

/**
 * One set list: its songs in order, its name and its place among the lists.
 *
 * Every change to the name or the songs is stored at once — to the preferences and, when signed
 * in, to the list's Firestore document — unless it arrives from Firestore ([isRestoring]).
 * Mutate the songs through the methods here so that happens; [songs] itself is observable, so
 * composables that read it recompose.
 */
class SongList constructor() {
    private var reference: DocumentReference? = null
    private var homeEdits: HomeEdits? = null
    lateinit var id: String

    private val nameField = StateField("")
    var name: String
        get() = nameField.get()
        set(value) {
            if (nameField.get() == value) return
            nameField.set(value)
            store(Change.NAME)
        }

    private val songsField = StateField(StateList<PitchedSong>())

    /** The songs, in the list's order. Replacing the whole list stores it. */
    var songs: StateList<PitchedSong>
        get() = songsField.get()
        set(value) {
            songsField.set(value)
            changed()
        }

    /**
     * Position among the custom lists, 0-based, or null on a list that has never been ordered.
     *
     * Deliberately not stored on change: a drag rewrites `order` on every custom list, and the
     * design contract commits the new sequence once on drop rather than once per step.
     */
    var order: Long? by StateField(null)

    val isRestoring =
        object : ThreadLocal<Boolean>() {
            override fun initialValue(): Boolean = false
        }

    constructor(id: String) : this() {
        this.id = id
    }

    constructor(snapshot: DocumentSnapshot) : this() {
        this.reference = snapshot.reference
        this.id = snapshot.id
        restore(snapshot)
    }

    fun setParent(userRef: DocumentReference?) {
        homeEdits?.stop()
        reference = userRef?.collection("songLists")?.document(id)
        homeEdits = if (id == SongsModel.DEFAULT_ID && userRef != null) {
            HomeEdits(requireNotNull(reference), userRef.path, ::restoreRejected)
        } else null
    }

    internal fun hasPendingHomeEdits() = homeEdits?.pending?.isNotEmpty() == true

    internal fun resumeHomeEdits() {
        homeEdits?.flush()
    }

    /** A missing home snapshot has neutral defaults for fields this owner hasn't edited. */
    fun restore(snapshot: DocumentSnapshot?, metadataOnly: Boolean = false) {
        val remoteName = snapshot?.getString("name") ?: if (id == SongsModel.DEFAULT_ID) "Default" else id
        val remoteSongs = snapshot?.getField<Any>("songs") ?: emptyList<Any>()
        val edits = homeEdits
        if (edits != null && snapshot?.metadata?.hasPendingWrites() != true) {
            edits.confirmed = mapOf("name" to remoteName, "songs" to remoteSongs)
        }
        if (metadataOnly) return
        order = snapshot?.getLong("order")
        applyFields(edits?.pending?.get("name") as? String ?: remoteName, edits?.pending?.get("songs") ?: remoteSongs)
    }

    /** Roll back only rejected fields. A detached owner must never overwrite the current list. */
    private fun restoreRejected(fields: Map<String, Any?>) {
        if (isDeleted || !SongsModel.isInitialized) return
        val model = SongsModel.get()
        val lists = model.songLists
        if (lists[id] !== this) return
        applyFields(fields["name"] as? String, fields["songs"])
        model.songLists = lists
    }

    private fun applyFields(restoredName: String?, rawSongs: Any?) {
        try {
            isRestoring.set(true)
            if (restoredName != null) name = restoredName
            if (rawSongs == null) return
            restoreSongs((rawSongs as? List<*>).orEmpty().map {
                @Suppress("UNCHECKED_CAST")
                JsonSerializer.deserialize(JSONObject(it as Map<String, Any?>)) as PitchedSong
            })
        } finally {
            isRestoring.set(false)
        }
    }

    /** Applies decoded songs without storing the snapshot back. */
    internal fun restoreSongs(newSongs: List<PitchedSong>) {
        val previous = songs.snapshot()
        if (sameSongs(previous, newSongs)) return
        if (previous.isEmpty()) {
            songs.replaceWith(newSongs)
            return
        }

        // Reuse the first unchanged instance even if an old list contains duplicate IDs.
        val byId = previous.groupBy { it.id }
        val kept = newSongs.map { new -> byId[new.id]?.firstOrNull { sameSong(it, new) } ?: new }

        // Equality only compares IDs. A replacement with the same ID must still silence the
        // old instance, which can no longer be reached from its row.
        val retained = Collections.newSetFromMap(IdentityHashMap<PitchedSong, Boolean>())
        retained.addAll(kept)
        previous.filter { it !in retained && it.isPlaying }.forEach { it.stop() }
        songs.replaceWith(kept)
    }

    private fun sameSong(
        left: PitchedSong,
        right: PitchedSong,
    ): Boolean = left.id == right.id && left.name == right.name && left.key == right.key

    private fun sameSongs(
        left: List<PitchedSong>,
        right: List<PitchedSong>,
    ): Boolean = left.size == right.size && left.indices.all { sameSong(left[it], right[it]) }

    fun sortSongs() {
        val current = songs
        val sorted = current.sortedBy { it.name.lowercase() }
        // PitchedSong equality uses IDs, which legacy songs can share.
        if (sorted.indices.all { sorted[it] === current[it] }) return
        current.replaceWith(sorted)
        changed()
    }

    fun addSong(song: PitchedSong) {
        if (songs.contains(song)) return
        songs.add(song)
        changed()
    }

    /** Appends [added] as one change. */
    fun addSongs(added: List<PitchedSong>) {
        if (added.isEmpty()) return
        songs.transaction { addAll(added) }
        changed()
    }

    fun canMoveDown(s: PitchedSong): Boolean = songs.indexOf(s) < songs.size - 1

    fun canMoveUp(s: PitchedSong): Boolean = songs.indexOf(s) > 0

    fun moveDown(s: PitchedSong) {
        if (!canMoveDown(s)) return
        move(songs.indexOf(s), songs.indexOf(s) + 1)
        changed()
    }

    fun moveUp(s: PitchedSong) {
        if (!canMoveUp(s)) return
        move(songs.indexOf(s), songs.indexOf(s) - 1)
        changed()
    }

    /**
     * Puts the songs in [order] (their ids), any others after them as they were, and stores the
     * list once: a drag's drop.
     */
    fun reorder(order: List<String>) {
        val previous = songs.snapshot()
        val byId = previous.associateBy { it.id }
        val placed = order.mapNotNull { byId[it] }
        val placedIds = order.toHashSet()
        val next = placed + previous.filter { it.id !in placedIds }
        if (next == previous) return
        songs.replaceWith(next)
        changed()
    }

    private fun move(
        from: Int,
        to: Int,
    ) {
        songs.transaction {
            val song = removeAt(from)
            add(to, song)
        }
    }

    fun removeSong(song: PitchedSong) {
        if (song.isPlaying) song.stop()
        if (songs.remove(song)) changed()
    }

    fun resetSongs() {
        stopPlaying()
        songs.clear()
        changed()
    }

    /**
     * Silences this list's sounding songs. A song that leaves the screen (removed, or its whole
     * list deleted or dropped) has no row left to stop it, and in toggle mode it would sound on.
     * Only songs that are playing are stopped: an idle song's note may be sounding for another
     * screen.
     */
    fun stopPlaying() {
        songs.forEach { if (it.isPlaying) it.stop() }
    }

    /** Stores the list after a change made to one of its songs. */
    fun notifyOfChange() = changed()

    private fun changed() = store(Change.SONGS)

    /**
     * Set once the list has been deleted. A stale holder — an editor opened on one of its songs,
     * a screen not yet recomposed — can still mutate it afterwards, and storing that would put
     * the list straight back into the map and recreate its document.
     */
    var isDeleted: Boolean = false
        private set

    /** Removes this list's document and refuses every later write. The local map is the caller's business. */
    fun deleteRemote() {
        isDeleted = true
        stopPlaying()
        reference?.delete()
    }

    /** A pending Undo must not restore one account's songs into another account. */
    internal fun belongsTo(userRef: DocumentReference?): Boolean =
        reference == userRef?.collection("songLists")?.document(id)

    /** Lets an undone delete write again. */
    fun undelete() {
        isDeleted = false
    }

    /** Drops the list from this device without touching the server: it was never there. */
    fun discardLocally() {
        isDeleted = true
        setParent(null)
        stopPlaying()
    }

    private enum class Change { CREATE, NAME, SONGS }

    /** Creation, explicit account seeding and Undo supply all required fields. */
    fun storeValue() = store(Change.CREATE)

    /** The model stores the entire local map once after ordering all the lists. */
    internal fun storeOrder(index: Long) {
        order = index
        if (!isDeleted) reference?.update("order", index)
    }

    private fun serializedSongs() = songs.map { JsonSerializer.serialize(it).toMap() }

    private fun fields() = mutableMapOf<String, Any>("name" to name, "songs" to serializedSongs()).apply {
        order?.let { put("order", it) }
    }

    private fun store(change: Change) {
        if (isRestoring.get() == true || isDeleted || !this::id.isInitialized || !SongsModel.isInitialized) return
        val model = SongsModel.get()
        model.songLists = model.songLists + (id to this)
        val document = reference ?: return
        if (change == Change.CREATE) {
            document.set(fields(), SetOptions.merge())
            return
        }

        // An update preserves independent edits and cannot revive a deleted custom list.
        val patch = if (change == Change.NAME) mapOf("name" to name) else mapOf("songs" to serializedSongs())
        homeEdits?.let { return it.enqueue(patch) }
        document.update(patch)
    }
}

/**
 * Unlike a custom list, My Songs has to work even if its document is missing. Serialize
 * its writes so a slow create cannot race a later edit. Only the fields the user changed
 * are kept until acknowledged, scoped to this owner, including across an offline restart.
 * Firestore delivers these completions on the main thread.
 */
private class HomeEdits(
    private val document: DocumentReference,
    owner: String,
    private val onRejected: (Map<String, Any?>) -> Unit,
) {
    // A local Firestore echo is not a rollback target. This state lives only for this attachment.
    private var confirmationVersion = 0L
    var confirmed: Map<String, Any?> = emptyMap()
        set(value) {
            field = value
            confirmationVersion++
        }
    private val key = "depollsoft.pitchperfect.PendingHome.$owner"
    var pending = Preferences.get<String?>(key)?.let { JSONObject(it).toMap() }.orEmpty()
        private set
    private var busy = false
    private var stopped = false
    private var retryDelay = 1_000L

    fun stop() {
        stopped = true
        // An explicit account disconnect or seed supersedes this queue. A process
        // exit doesn't call stop, so the same owner can resume after a restart.
        if (pending.isNotEmpty()) {
            pending = emptyMap()
            save()
        }
    }

    fun enqueue(patch: Map<String, Any>) {
        pending = pending + patch
        save()
        flush()
    }

    private fun save() {
        Preferences.set(key, if (pending.isEmpty()) null else JSONObject(pending).toString())
    }

    private fun Task<*>.writeError() =
        if (isCanceled) FirebaseFirestoreException.Code.CANCELLED else (exception as? FirebaseFirestoreException)?.code

    fun flush() {
        if (busy || stopped || pending.isEmpty()) return
        busy = true
        val sent = pending
        document.update(sent).addOnCompleteListener { result ->
            if (stopped) return@addOnCompleteListener
            if (result.writeError() != FirebaseFirestoreException.Code.NOT_FOUND) {
                finish(sent, result)
                return@addOnCompleteListener
            }

            // Recheck existence atomically. Another device may have created the document
            // while we were offline. Never seed it with the previous owner's values.
            val latest = pending
            val empty = mapOf("name" to "Default", "songs" to emptyList<Any>())
            val initial = empty + latest
            val version = confirmationVersion
            // Firestore may retry this block on a worker. Only hand its last successful
            // read back to the main thread, even if the subsequent write was denied.
            val observed = AtomicReference<DocumentSnapshot>()
            document.firestore.runTransaction { tx ->
                val snapshot = tx.get(document)
                observed.set(snapshot)
                if (snapshot.exists()) tx.update(document, latest) else tx.set(document, initial)
            }.addOnCompleteListener { completed ->
                if (!stopped && confirmationVersion == version) {
                    observed.get()?.let { confirmed = empty + it.data.orEmpty() }
                }
                finish(latest, completed)
            }
        }
    }

    private fun finish(sent: Map<String, Any?>, result: Task<*>) {
        if (stopped) return
        when (result.writeError()) {
            FirebaseFirestoreException.Code.ABORTED,
            FirebaseFirestoreException.Code.DEADLINE_EXCEEDED,
            FirebaseFirestoreException.Code.UNAVAILABLE,
            FirebaseFirestoreException.Code.RESOURCE_EXHAUSTED,
            FirebaseFirestoreException.Code.INTERNAL,
            FirebaseFirestoreException.Code.UNKNOWN,
            FirebaseFirestoreException.Code.CANCELLED,
            -> {
                Handler(Looper.getMainLooper()).postDelayed({
                    busy = false
                    flush()
                }, retryDelay)
                retryDelay = minOf(retryDelay * 2, 60_000L)
                return
            }
            else -> Unit
        }
        retryDelay = 1_000L
        pending = pending.filter { (field, value) -> sent[field] != value }
        save()
        if (result.isSuccessful) {
            // A newer edit can be queued before this write's server snapshot arrives.
            confirmed = confirmed + sent
        } else {
            val rollback = confirmed.filterKeys { it in sent && it !in pending }
            if (rollback.isNotEmpty()) onRejected(rollback)
        }
        busy = false
        flush()
    }
}
