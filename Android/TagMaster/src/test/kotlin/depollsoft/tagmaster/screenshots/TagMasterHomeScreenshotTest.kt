package depollsoft.tagmaster.screenshots

import depollsoft.tagmaster.MeActivity
import depollsoft.tagmaster.TagBrowserActivity
import depollsoft.tagmaster.TagListActivity
import depollsoft.tagmaster.TagSearchActivity
import depollsoft.tagmaster.TagSearchResultsActivity
import depollsoft.tagmaster.TeachableTagsActivity
import org.junit.Test
import org.robolectric.annotation.Config
import java.io.IOException

/** Pixel goldens for Home, Lists, Browse, Search and Results screens. */
class TagMasterHomeScreenshotTest : TagMasterScreenshotTestBase() {
    // ==================== Home ====================

    @Test
    fun homeEmpty() =
        withCatalog {
            capture(launch(MeActivity::class.java), "home_empty")
        }

    @Test
    fun homePopulated() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            capture(launch(MeActivity::class.java), "home_populated")
        }

    @Test
    fun homeEditing() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            val activity = launch(MeActivity::class.java)
            driver.startEditing(activity)
            capture(activity, "home_editing")
        }

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun homePopulatedNight() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            capture(launch(MeActivity::class.java), "home_populated_night")
        }

    @Test
    fun homeNewListDialog() =
        withCatalog {
            val activity = launch(MeActivity::class.java)
            driver.showNewListDialog()
            captureScreen("dialog_new_list")
        }

    @Test
    fun homeRenameListDialog() =
        withCatalog {
            val (afterglow, _) = ScreenshotFixtures.populateLists()
            val activity = launch(MeActivity::class.java)
            driver.showRenameListDialog(afterglow)
            captureScreen("dialog_rename_list")
        }

    @Test
    fun homeDeleteListDialog() =
        withCatalog {
            val (afterglow, _) = ScreenshotFixtures.populateLists()
            val activity = launch(MeActivity::class.java)
            driver.showDeleteListDialog(afterglow)
            captureScreen("dialog_delete_list")
        }

    @Test
    fun homeOpenTagDialog() =
        withCatalog {
            val activity = launch(MeActivity::class.java)
            driver.showOpenTagDialog()
            captureScreen("dialog_open_tag")
        }

    // ==================== Lists ====================

    @Test
    fun teachableEmpty() =
        withCatalog {
            capture(launch(TeachableTagsActivity::class.java), "teachable_empty")
        }

    @Test
    fun teachablePopulated() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            capture(launch(TeachableTagsActivity::class.java), "teachable_populated")
        }

    @Test
    fun customListPopulated() =
        withCatalog {
            val (afterglow, _) = ScreenshotFixtures.populateLists()
            val app = org.robolectric.RuntimeEnvironment.getApplication()
            capture(launch(TagListActivity::class.java, TagListActivity.intent(app, afterglow)), "list_populated")
        }

    @Test
    fun customListEditing() =
        withCatalog {
            val (afterglow, _) = ScreenshotFixtures.populateLists()
            val app = org.robolectric.RuntimeEnvironment.getApplication()
            val activity = launch(TagListActivity::class.java, TagListActivity.intent(app, afterglow))
            driver.startEditing(activity)
            capture(activity, "list_editing")
        }

    @Test
    fun customListEmpty() =
        withCatalog {
            val (_, easy) = ScreenshotFixtures.populateLists()
            val app = org.robolectric.RuntimeEnvironment.getApplication()
            capture(launch(TagListActivity::class.java, TagListActivity.intent(app, easy)), "list_empty")
        }

    // ==================== Browse, search and results ====================

    @Test
    fun browse() =
        withCatalog {
            capture(launch(TagBrowserActivity::class.java), "browse")
        }

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun browseNight() =
        withCatalog {
            capture(launch(TagBrowserActivity::class.java), "browse_night")
        }

    @Test
    fun search() =
        withCatalog {
            capture(launch(TagSearchActivity::class.java), "search")
        }

    @Test
    fun results() =
        withCatalog {
            capture(launch(TagSearchResultsActivity::class.java, resultsIntent("heart")), "results")
        }

    @Test
    fun resultsEmpty() {
        catalog = { ScreenshotFixtures.catalogPage(it, available = 0) }
        withCatalog {
            capture(launch(TagSearchResultsActivity::class.java, resultsIntent("zzz")), "results_empty")
        }
    }

    @Test
    fun resultsFailed() {
        catalog = { throw IOException("The connection was interrupted.") }
        withCatalog {
            capture(launch(TagSearchResultsActivity::class.java, resultsIntent("heart")), "results_failed")
        }
    }
}
