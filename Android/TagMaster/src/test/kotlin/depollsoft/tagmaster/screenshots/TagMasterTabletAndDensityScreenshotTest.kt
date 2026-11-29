package depollsoft.tagmaster.screenshots

import depollsoft.tagmaster.MeActivity
import depollsoft.tagmaster.SettingsActivity
import depollsoft.tagmaster.TagBrowserActivity
import depollsoft.tagmaster.TagListActivity
import depollsoft.tagmaster.TagSearchActivity
import depollsoft.tagmaster.TagSearchResultsActivity
import depollsoft.tagmaster.TeachableTagsActivity
import depollsoft.tagmaster.screenshots.ScreenshotFixtures.HEART
import depollsoft.tagmaster.screenshots.ScreenshotFixtures.settle
import org.junit.Test
import org.robolectric.annotation.Config

/** Pixel goldens for 420dpi fractional density, Tablet list-detail and Night variants. */
class TagMasterTabletAndDensityScreenshotTest : TagMasterScreenshotTestBase() {
    // ==================== A fractional density ====================

    // A 420dpi phone, whose density is not a whole number: text and View-style dimensions round
    // differently there than at xxhdpi, so these keep that rounding matched.
    @Test
    @Config(qualifiers = PHONE_420)
    fun homePopulated420() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            capture(launch(MeActivity::class.java), "dpi420_home_populated")
        }

    @Test
    @Config(qualifiers = PHONE_420)
    fun results420() =
        withCatalog {
            capture(launch(TagSearchResultsActivity::class.java, resultsIntent("heart")), "dpi420_results")
        }

    @Test
    @Config(qualifiers = PHONE_420)
    fun detailSummary420() {
        ScreenshotFixtures.populateLists()
        detail(0, "dpi420_detail_summary")
    }

    @Test
    @Config(qualifiers = PHONE_420)
    fun settings420() =
        withCatalog {
            capture(launch(SettingsActivity::class.java), "dpi420_settings")
        }

    // ==================== Tablet list and detail ====================

    @Test
    @Config(qualifiers = TABLET)
    fun tabletHomeNothingChosen() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            capture(launch(MeActivity::class.java), "tablet_home")
        }

    @Test
    @Config(qualifiers = TABLET)
    fun tabletHomeWithTag() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            val activity = launch(MeActivity::class.java)
            driver.showTag(activity, HEART)
            capture(activity, "tablet_home_tag")
        }

    @Test
    @Config(qualifiers = TABLET)
    fun tabletBrowseWithTag() =
        withCatalog {
            val activity = launch(TagBrowserActivity::class.java)
            driver.showTag(activity, 2147483200)
            capture(activity, "tablet_browse_tag")
        }

    @Test
    @Config(qualifiers = TABLET)
    fun tabletListWithTagDetails() =
        withCatalog {
            val (afterglow, _) = ScreenshotFixtures.populateLists()
            val app = org.robolectric.RuntimeEnvironment.getApplication()
            val activity = launch(TagListActivity::class.java, TagListActivity.intent(app, afterglow))
            driver.showTag(activity, HEART)
            settle()
            driver.selectDetailPage(activity, 1)
            capture(activity, "tablet_list_tag_details")
        }

    @Test
    @Config(qualifiers = TABLET_NIGHT)
    fun tabletTeachableNight() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            val activity = launch(TeachableTagsActivity::class.java)
            driver.showTag(activity, HEART)
            capture(activity, "tablet_teachable_tag_night")
        }

    // ==================== Dark mode variants ====================

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun searchNight() = withCatalog { capture(launch(TagSearchActivity::class.java), "search_night") }

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun detailTracksNight() = detail(2, "detail_tracks_night")

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun resultsNight() =
        withCatalog {
            capture(launch(TagSearchResultsActivity::class.java, resultsIntent("heart")), "results_night")
        }
}
