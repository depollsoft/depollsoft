package depollsoft.lib.util;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStreamReader;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import bolts.Task;

@RunWith(RobolectricTestRunner.class)
public class ContentCacheDownloadTest {
    private static final String FIXED_LENGTH = "Content-Length: 10\r\n\r\n";
    private final AtomicInteger requests = new AtomicInteger();
    private volatile String response;
    private ServerSocket server;
    private FutureTask<Void> responder;
    private String url;
    private ContentCache cache;

    @Before
    public void setUp() throws IOException {
        cache = new ContentCache(RuntimeEnvironment.getApplication());
        server = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"));
        url = "http://127.0.0.1:" + server.getLocalPort() + "/download";
        responder = new FutureTask<>(() -> {
            while (!server.isClosed()) {
                try (Socket socket = server.accept()) {
                    socket.setSoTimeout(5000);
                    BufferedReader request = new BufferedReader(
                            new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
                    String line;
                    while ((line = request.readLine()) != null && !line.isEmpty()) {
                        // Consume the GET headers before closing the connection.
                    }
                    requests.incrementAndGet();
                    String reply = "HTTP/1.1 200 OK\r\nConnection: close\r\n" + response;
                    socket.getOutputStream().write(reply.getBytes(StandardCharsets.US_ASCII));
                } catch (SocketException e) {
                    if (!server.isClosed()) throw e;
                }
            }
            return null;
        });
        new Thread(responder, "ContentCache test server").start();
    }

    @After
    public void tearDown() throws Exception {
        server.close();
        responder.get(5, TimeUnit.SECONDS);
    }

    @Test
    public void interruptedDownloadIsFetchedAgainOnRetry() throws Exception {
        response = FIXED_LENGTH + "part";
        Task<File> interrupted = await(cache.loadContentPublic(url, "txt", false));
        long sizeAfterFailure = cache.getCacheSize();

        response = FIXED_LENGTH + "0123456789";
        File retry = success(cache.loadContentPublic(url, "txt", false));
        assertEquals("0123456789", Files.readString(retry.toPath()));
        assertEquals(2, requests.get());
        assertTrue(interrupted.isFaulted());
        assertEquals(0, sizeAfterFailure);

        assertEquals(retry, success(cache.loadContentPublic(url, "txt", false)));
        assertEquals(2, requests.get());
    }

    @Test
    public void interruptedRefreshKeepsPreviousValueUntilSuccessfulReplacement() throws Exception {
        response = FIXED_LENGTH + "0123456789";
        File original = success(cache.loadContentPrivate(url, "txt", false));

        // A full first chunk followed by a missing terminator makes the stream throw.
        response = "Transfer-Encoding: chunked\r\n\r\n4\r\npart\r\n";
        Task<File> interrupted = await(cache.loadContentPrivate(url, "txt", true));
        File hit = success(cache.loadContentPrivate(url, "txt", false));
        assertEquals(original, hit);
        assertEquals("0123456789", Files.readString(hit.toPath()));
        assertEquals(2, requests.get());
        assertTrue(interrupted.isFaulted());
        assertEquals(10, cache.getCacheSize());

        response = FIXED_LENGTH + "abcdefghij";
        assertEquals(original, success(cache.loadContentPrivate(url, "txt", true)));
        assertEquals("abcdefghij", Files.readString(original.toPath()));
        assertEquals(3, requests.get());
        assertEquals(10, cache.getCacheSize());
    }

    private static Task<File> await(Task<File> task) throws InterruptedException {
        assertTrue("Download timed out", task.waitForCompletion(5, TimeUnit.SECONDS));
        return task;
    }

    private static File success(Task<File> task) throws InterruptedException {
        await(task);
        assertFalse(String.valueOf(task.getError()), task.isFaulted());
        return task.getResult();
    }
}
