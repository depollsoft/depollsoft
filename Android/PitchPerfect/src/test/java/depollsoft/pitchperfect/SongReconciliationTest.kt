package depollsoft.pitchperfect

import depollsoft.pitchperfect.lib.Key
import depollsoft.pitchperfect.lib.KeyType
import depollsoft.pitchperfect.lib.PitchedSong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class SongReconciliationTest {
    private class Song(
        id: String,
        name: String,
        private val playing: Boolean = false,
    ) : PitchedSong() {
        var stops = 0
        var idReads = 0

        init {
            this.id = id
            this.name = name
            key = Key()
        }

        override fun getId(): String {
            idReads++
            return super.getId()
        }

        override fun getIsPlaying(): Boolean = playing

        override fun stop() {
            stops++
        }
    }

    @Test
    fun restoreKeepsOnlyUnchangedInstancesAndStopsDisplacedPlayingSongs() {
        val list = SongList()
        val kept = Song("a", "One", true)
        val renamed = Song("b", "Two", true)
        val removed = Song("c", "Three", true)
        val idle = Song("d", "Four")
        list.addSongs(listOf(kept, renamed, removed, idle))

        val replacement = Song("b", "New name")
        val added = Song("e", "Five")
        list.restoreSongs(listOf(replacement, Song("a", "One"), added))

        assertSame(replacement, list.songs[0])
        assertSame(kept, list.songs[1])
        assertSame(added, list.songs[2])
        assertEquals(listOf(0, 1, 1, 0), listOf(kept, renamed, removed, idle).map { it.stops })
    }

    @Test
    fun unchangedSnapshotKeepsPlaybackUntilTheKeyChanges() {
        val list = SongList()
        val original = Song("a", "One", true)
        list.restoreSongs(listOf(original))
        list.restoreSongs(listOf(Song("a", "One")))
        assertSame(original, list.songs.single())
        assertEquals(0, original.stops)

        val changed = Song("a", "One").apply { key.keyType = KeyType.Minor }
        list.restoreSongs(listOf(changed))
        assertSame(changed, list.songs.single())
        assertEquals(1, original.stops)
    }

    @Test
    fun duplicateIdsStillUseTheFirstMatchingInstance() {
        val list = SongList()
        val first = Song("a", "One")
        val second = Song("a", "Two")
        val third = Song("a", "One", true)
        list.addSongs(listOf(first, second, third))

        list.restoreSongs(listOf(Song("a", "Two"), Song("a", "One")))

        assertSame(second, list.songs[0])
        assertSame(first, list.songs[1])
        assertEquals(1, third.stops)
    }

    @Test
    fun largeRestoreAndDropDoNotScanAllSongsForEachId() {
        val list = SongList()
        val songs = List(500) { Song("id-$it", "Song $it") }
        val ids = songs.map { it.id }
        list.addSongs(songs)
        val remote = songs.reversed().map { Song(it.id, it.name) }
        songs.forEach { it.idReads = 0 }

        list.restoreSongs(remote)
        songs.forEachIndexed { i, song -> assertSame(song, list.songs[songs.lastIndex - i]) }
        assertTrue(songs.sumOf { it.idReads } < 10 * songs.size)

        songs.forEach { it.idReads = 0 }
        list.reorder(ids)
        songs.forEachIndexed { i, song -> assertSame(song, list.songs[i]) }
        assertTrue(songs.sumOf { it.idReads } < 10 * songs.size)
    }
}
