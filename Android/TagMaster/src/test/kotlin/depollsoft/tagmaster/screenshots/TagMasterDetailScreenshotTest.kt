package depollsoft.tagmaster.screenshots

import android.content.Intent
import android.net.Uri
import bolts.Task
import bolts.TaskCompletionSource
import depollsoft.tagmaster.ScreenTestSupport
import depollsoft.tagmaster.SettingsActivity
import depollsoft.tagmaster.SheetMusicActivity
import depollsoft.tagmaster.SignInActivity
import depollsoft.tagmaster.TagDetailActivity
import depollsoft.tagmaster.barbershop.Tag
import depollsoft.tagmaster.screenshots.ScreenshotFixtures.HEART
import org.junit.Test
import org.robolectric.annotation.Config
import java.io.IOException

/** Pixel goldens for Tag detail, Sheet music, Settings and Sign-in screens. */
class TagMasterDetailScreenshotTest : TagMasterScreenshotTestBase() {
    // ==================== Tag detail ====================

    @Test
    fun detailSummary() {
        ScreenshotFixtures.populateLists()
        detail(0, "detail_summary")
    }

    @Test
    fun detailSummarySparse() = detail(0, "detail_summary_sparse", ScreenshotFixtures.SUNSHINE)

    @Test
    fun detailDetails() = detail(1, "detail_details")

    @Test
    fun detailTracks() = detail(2, "detail_tracks")

    @Test
    fun detailTracksEmpty() = detail(2, "detail_tracks_empty", ScreenshotFixtures.SUNSHINE)

    @Test
    fun detailVideos() = detail(3, "detail_videos")

    @Test
    fun detailVideosEmpty() = detail(3, "detail_videos_empty", ScreenshotFixtures.SUNSHINE)

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun detailSummaryNight() {
        ScreenshotFixtures.populateLists()
        detail(0, "detail_summary_night")
    }

    @Test
    @Config(qualifiers = LANDSCAPE)
    fun detailSummaryLandscape() = detail(0, "detail_summary_land")

    @Test
    @Config(qualifiers = LANDSCAPE)
    fun detailTracksLandscape() = detail(2, "detail_tracks_land")

    @Test
    fun detailLoading() =
        withCatalog {
            val pending = TaskCompletionSource<Tag>()
            val activity =
                launch(TagDetailActivity::class.java, detailIntent()) {
                    it.tagLoader = { _, _ -> pending.task }
                }
            capture(activity, "detail_loading")
        }

    @Test
    fun detailFailed() =
        withCatalog {
            val activity =
                launch(TagDetailActivity::class.java, detailIntent()) {
                    it.tagLoader = { _, _ -> Task.forError(IOException("offline")) }
                }
            capture(activity, "detail_failed")
        }

    @Test
    fun detailListPicker() =
        withCatalog {
            ScreenshotFixtures.populateLists()
            val activity = launch(TagDetailActivity::class.java, detailIntent())
            driver.showListPicker()
            captureScreen("dialog_list_picker")
        }

    @Test
    fun detailRatingDialog() =
        withCatalog {
            val activity = launch(TagDetailActivity::class.java, detailIntent())
            driver.showRatingDialog()
            captureScreen("dialog_rating")
        }

    // ==================== Sheet music and settings ====================

    @Test
    fun sheetMusic() =
        withCatalog {
            val app = org.robolectric.RuntimeEnvironment.getApplication()
            val intent =
                Intent(Intent.ACTION_VIEW)
                    .setClass(app, SheetMusicActivity::class.java)
                    .setDataAndType(Uri.fromFile(ScreenshotFixtures.sheetImage()), "image/png")
                    .putExtra("tagId", HEART)
            capture(launch(SheetMusicActivity::class.java, intent), "sheet_music")
        }

    @Test
    fun settingsSignedOut() =
        withCatalog {
            capture(launch(SettingsActivity::class.java), "settings")
        }

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun settingsNight() =
        withCatalog {
            capture(launch(SettingsActivity::class.java), "settings_night")
        }

    // FirebaseUI's provider choice, hosted in the app's colors by SignInActivity.
    private fun signIn(name: String) {
        ScreenTestSupport.ensureSyntheticFirebaseApp()
        ScreenTestSupport.ensureFacebookSdk()
        capture(launch(SignInActivity::class.java), name)
    }

    @Test
    fun signInProviders() = signIn("sign_in_providers")

    @Test
    @Config(qualifiers = PHONE_NIGHT)
    fun signInProvidersNight() = signIn("sign_in_providers_night")
}
