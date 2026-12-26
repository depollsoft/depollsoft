package depollsoft.lib.util;

import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import android.util.Base64;

import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;

import java.io.File;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import bolts.Task;

import static org.junit.Assert.*;

@RunWith(RobolectricTestRunner.class)
public class ContentCacheFileProviderTest {
    private static final String AUTHORITY = "depollsoft.test.sheets";

    @Rule public final TemporaryFolder sources = new TemporaryFolder(new File("."));

    private Uri sheetUri(String source, String type) {
        String encoded = Base64.encodeToString(source.getBytes(StandardCharsets.UTF_8), Base64.URL_SAFE);
        return Uri.parse("content://" + AUTHORITY + "/" + type + "/" + encoded + "/42." + type);
    }

    @Test
    public void queryAndOpenReuseThePreloadedSheet() throws Exception {
        Context context = RuntimeEnvironment.getApplication();
        File source = sources.newFile("sheet.pdf");
        byte[] original = "original".getBytes(StandardCharsets.UTF_8);
        Files.write(source.toPath(), original);
        String url = "file:" + source.getPath();
        ContentCache cache = new ContentCache(context);
        Task<File> preload = cache.loadContentPublic(url, "pdf", false);
        preload.waitForCompletion();
        assertNull(preload.getError());

        // A second fetch would see different bytes, even without a network connection.
        Files.write(source.toPath(), new byte[] { 0 });
        ContentCacheFileProvider provider =
                Robolectric.buildContentProvider(ContentCacheFileProvider.class).create(AUTHORITY).get();
        Uri uri = sheetUri(url, "pdf");
        try (Cursor cursor = provider.query(uri, null, null, null, null)) {
            assertTrue(cursor.moveToFirst());
            assertEquals("42.pdf", cursor.getString(cursor.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME)));
            assertEquals(original.length, cursor.getLong(cursor.getColumnIndexOrThrow(OpenableColumns.SIZE)));
        }
        try (InputStream stream = new ParcelFileDescriptor.AutoCloseInputStream(provider.openFile(uri, "r"))) {
            assertArrayEquals(original, stream.readAllBytes());
        }
        assertEquals(original.length, cache.getCacheSize());
    }

    @Test
    public void decodedPathSeparatorsAreNeverUsedAsAnExtension() {
        ContentCacheFileProvider provider =
                Robolectric.buildContentProvider(ContentCacheFileProvider.class).create(AUTHORITY).get();
        Uri uri = sheetUri("file:sheet.pdf", "sheet%2Fpdf");
        assertThrows(IllegalArgumentException.class, () -> provider.openFile(uri, "r"));
    }
}
