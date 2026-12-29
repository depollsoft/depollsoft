package depollsoft.lib.util;

import static org.junit.Assert.*;

import android.app.Application;
import android.content.Context;

import org.junit.Before;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;

import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.Method;
import java.util.concurrent.TimeUnit;

import bolts.Task;

import depollsoft.lib.activity.RichApplication;

/**
 * Unit tests for the ContentCache utility class.
 */
@RunWith(RobolectricTestRunner.class)
public class ContentCacheTest {

    @Rule public final TemporaryFolder sources = new TemporaryFolder();

    private ContentCache cache;
    private Context context;

    @Before
    public void setUp() throws Exception {
        // Ensure RichApplication has a non-null Context
        Application app = RuntimeEnvironment.getApplication();
        RichApplication.setAppContextForTesting(app.getApplicationContext());
        
        context = app.getApplicationContext();
        cache = new ContentCache(context);
    }

    // =====================================================================
    // canonicalizeFileName tests (using reflection to test private method)
    // =====================================================================

    @Test
    public void canonicalizeFileName_replacesSpecialChars() throws Exception {
        Method method = ContentCache.class.getDeclaredMethod("canonicalizeFileName", String.class, String.class);
        method.setAccessible(true);
        
        String result = (String) method.invoke(cache, "http://example.com/path", "png");
        
        assertNotNull(result);
        assertFalse(result.contains("/"));
        assertFalse(result.contains(":"));
        assertTrue(result.endsWith(".png"));
    }

    @Test
    public void canonicalizeFileName_withNullExtension_doesNotAppendExtension() throws Exception {
        Method method = ContentCache.class.getDeclaredMethod("canonicalizeFileName", String.class, String.class);
        method.setAccessible(true);
        
        String result = (String) method.invoke(cache, "http://example.com/test", null);
        
        assertNotNull(result);
        assertFalse(result.endsWith(".null"));
    }

    @Test
    public void canonicalizeFileName_withDotsInUrl_replacesDots() throws Exception {
        Method method = ContentCache.class.getDeclaredMethod("canonicalizeFileName", String.class, String.class);
        method.setAccessible(true);
        
        String result = (String) method.invoke(cache, "http://example.com/file.name.ext", "jpg");
        
        assertNotNull(result);
        // Original dots should be replaced with _d_
        assertTrue(result.contains("_d_"));
    }

    private static File loaded(Task<File> task) throws Exception {
        assertTrue(task.waitForCompletion(5, TimeUnit.SECONDS));
        assertNull(task.getError());
        assertNotNull(task.getResult());
        return task.getResult();
    }

    @Test
    public void publicAndPrivateEntriesShareSizeAndClearAcrossInstances() throws Exception {
        File source = sources.newFile("source.txt");
        try (FileOutputStream stream = new FileOutputStream(source)) {
            stream.write(new byte[]{1, 2, 3});
        }
        String url = source.toURI().toString();
        File privateFile = loaded(cache.loadContentPrivate(url, "txt", false));
        File publicFile = loaded(cache.loadContentPublic(url, "txt", false));
        assertNotEquals(privateFile, publicFile);

        ContentCache other = new ContentCache(context);
        assertEquals(6L, other.getCacheSize());
        cache.clearCache();
        cache.clearCache();
        assertEquals(0L, other.getCacheSize());
        assertFalse(privateFile.exists());
        assertFalse(publicFile.exists());
    }

    @Test
    public void forceRefreshReplacesTheCachedCopy() throws Exception {
        File source = sources.newFile("source.txt");
        String url = source.toURI().toString();
        File entry = loaded(cache.loadContentPrivate(url, "txt", false));
        assertEquals(0L, entry.length());

        try (FileOutputStream stream = new FileOutputStream(source)) {
            stream.write(42);
        }
        assertEquals(0L, loaded(cache.loadContentPrivate(url, "txt", false)).length());
        assertEquals(1L, loaded(cache.loadContentPrivate(url, "txt", true)).length());
    }

    // =====================================================================
    // deletePrivateContent tests
    // =====================================================================

    @Test
    public void deletePrivateContent_nonExistentFile_doesNotThrow() {
        // Should not throw when file doesn't exist
        try {
            cache.deletePrivateContent("http://nonexistent.url/" + System.nanoTime(), "txt");
        } catch (Exception e) {
            fail("deletePrivateContent should not throw for non-existent file: " + e.getMessage());
        }
    }

    // =====================================================================
    // deletePublicContent tests
    // =====================================================================

    @Test
    public void deletePublicContent_nonExistentFile_doesNotThrow() {
        // Should not throw when file doesn't exist
        try {
            cache.deletePublicContent("http://nonexistent.url/" + System.nanoTime(), "txt");
        } catch (Exception e) {
            fail("deletePublicContent should not throw for non-existent file: " + e.getMessage());
        }
    }

    @Test
    public void loadContent_differentExtensions_createsDifferentFiles() throws Exception {
        String baseUrl = "http://example.com/file_" + System.nanoTime();
        
        Method method = ContentCache.class.getDeclaredMethod("canonicalizeFileName", String.class, String.class);
        method.setAccessible(true);
        
        String pngName = (String) method.invoke(cache, baseUrl, "png");
        String jpgName = (String) method.invoke(cache, baseUrl, "jpg");
        
        assertNotEquals("Different extensions should produce different filenames", pngName, jpgName);
    }
}
