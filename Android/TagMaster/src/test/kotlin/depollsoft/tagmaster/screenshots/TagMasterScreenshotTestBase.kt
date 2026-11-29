package depollsoft.tagmaster.screenshots

import android.app.Activity
import android.app.Application
import android.content.Intent
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import depollsoft.lib.json.JsonSerializer
import depollsoft.lib.testing.GOLDEN_TOLERANCE
import depollsoft.tagmaster.AuthState
import depollsoft.tagmaster.QueryModel
import depollsoft.tagmaster.ScreenTestSupport
import depollsoft.tagmaster.TagDetailActivity
import depollsoft.tagmaster.TagSearchResultsActivity
import depollsoft.tagmaster.screenshots.ScreenshotFixtures.HEART
import depollsoft.tagmaster.screenshots.ScreenshotFixtures.settle
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.net.URL
import java.util.TimeZone

internal const val RTL = "iw-ldrtl-w411dp-h891dp-xxhdpi"
internal const val PHONE = "w411dp-h891dp-xxhdpi"
internal const val PHONE_420 = "w411dp-h891dp-420dpi"
internal const val LANDSCAPE = "w891dp-h411dp-land-xxhdpi"
internal const val TABLET = "w1280dp-h800dp-land-xhdpi"
internal const val PHONE_NIGHT = "w411dp-h891dp-night-xxhdpi"
internal const val TABLET_NIGHT = "w1280dp-h800dp-land-night-xhdpi"

/**
 * Shared setup and capture helpers for the Tag Master pixel golden suites.
 *
 * The goldens in `src/test/screenshots` were first recorded from the View implementation and the
 * Compose port was diffed against them (`./gradlew :TagMaster:compareRoborazziDebug`). State is
 * set up through the models, intents, disk cache and network transport; the few steps that depend
 * on the UI toolkit live in [ScreenshotDriver].
 */
@OptIn(ExperimentalRoborazziApi::class)
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = Application::class, qualifiers = PHONE)
abstract class TagMasterScreenshotTestBase {
    @get:Rule
    val compose = createEmptyComposeRule()

    internal val driver by lazy { ScreenshotDriver(compose) }
    private var controller: ActivityController<*>? = null
    protected var catalog: (URL) -> java.io.InputStream = { ScreenshotFixtures.catalogPage(it) }
    private val defaultZone = TimeZone.getDefault()

    @Before
    fun setUp() {
        // Details prints Last Refreshed in the default zone, and the goldens were recorded in
        // Pacific time while CI runs in UTC. Pin it before the tags are cached: a cached Date
        // keeps its local-time fields and reapplies them in the zone it is loaded in.
        TimeZone.setDefault(TimeZone.getTimeZone("America/Los_Angeles"))
        ScreenTestSupport.startClean()
        ScreenTestSupport.clearTagCaches()
        ScreenshotFixtures.clearPrivacyChoices()
        ScreenshotFixtures.cacheTags()
        ScreenshotFixtures.pinVersion()
        // The Home footer's copyright year: the goldens show 2026 whatever year they verify in.
        depollsoft.tagmaster.ui.FooterYear.pinned = 2026
        AuthState.setTestSource { false }
    }

    @After
    fun tearDown() {
        AuthState.setTestSource(null)
        depollsoft.tagmaster.ui.FooterYear.pinned = null
        TimeZone.setDefault(defaultZone)
        ScreenTestSupport.finish(controller)
        ScreenTestSupport.clearTagCaches()
    }

    protected fun <A : Activity> launch(
        clazz: Class<A>,
        intent: Intent? = null,
        before: (A) -> Unit = {},
    ): A {
        val created = ScreenTestSupport.build(clazz, intent)
        before(created.get())
        controller = created
        created.setup()
        settle()
        ScreenshotFixtures.dismissStartupDialogs()
        settle()
        return created.get()
    }

    /** Lets background loads report back and Compose recompose until both are quiet. */
    protected fun settleAll() {
        repeat(3) {
            settle()
            compose.waitForIdle()
        }
    }

    protected fun capture(
        activity: Activity,
        name: String,
    ) {
        settleAll()
        activity.window.decorView.captureRoboImage("src/test/screenshots/$name.png", roborazziOptions = GOLDEN_TOLERANCE)
    }

    protected fun captureScreen(name: String) {
        settleAll()
        captureScreenRoboImage("src/test/screenshots/$name.png", roborazziOptions = GOLDEN_TOLERANCE)
    }

    protected fun <T> withCatalog(block: () -> T): T = ScreenTestSupport.withTransport({ catalog(it) }, block)

    protected fun detailIntent(id: Int = HEART) =
        Intent(org.robolectric.RuntimeEnvironment.getApplication(), TagDetailActivity::class.java)
            .putExtra(TagDetailActivity.TAG_ID_EXTRA, id)

    protected fun detail(
        page: Int,
        name: String,
        id: Int = HEART,
    ) = withCatalog {
        val activity = launch(TagDetailActivity::class.java, detailIntent(id))
        driver.selectDetailPage(activity, page)
        capture(activity, name)
    }

    protected fun resultsIntent(query: String) =
        Intent(org.robolectric.RuntimeEnvironment.getApplication(), TagSearchResultsActivity::class.java)
            .putExtra(
                TagSearchResultsActivity.QUERY_MODEL,
                JsonSerializer
                    .serialize(
                        QueryModel().apply {
                            this.query = query
                            resultSetSize = 20
                            maxResults = 50
                        },
                    ).toString(),
            )
}
