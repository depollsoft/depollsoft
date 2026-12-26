package depollsoft.lib.util;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.URL;
import java.util.Stack;
import java.util.concurrent.Callable;

import android.content.Context;
import android.util.Log;

import bolts.Task;
import bolts.TaskCompletionSource;

public class ContentCache {
  private File privateDir;
  private File publicDir;

  public ContentCache(Context context) {
    Context context1 = context;
    this.privateDir = context1.getDir("depollsoft_lib_private",
            Context.MODE_PRIVATE);
    this.publicDir = context1.getDir("depollsoft_lib_public_1",
            Context.MODE_PRIVATE);
  }

  private String canonicalizeFileName(String url, String extension) {
    return url.replaceAll("\\.|/|:", "_d_")
            + (extension != null ? "." + extension : "");
  }

  public void clearCache() {
    Stack<File> files = new Stack<File>();
    files.add(this.privateDir);
    files.add(this.publicDir);
    while (!files.isEmpty()) {
      File cur = files.pop();
      if (cur.isDirectory()) {
        if (cur.listFiles().length == 0)
          cur.delete();
        else {
          files.push(cur);
          for (File f : cur.listFiles())
            files.push(f);
          continue;
        }
      }
      cur.delete();
    }
  }

  public void deletePrivateContent(String url, String extension) {
    File f = new File(this.privateDir,
            this.canonicalizeFileName(url, extension));
    if (f.exists())
      f.delete();
  }

  public void deletePublicContent(String url, String extension) {
    File f = new File(this.publicDir, this.canonicalizeFileName(url, extension));
    if (f.exists())
      f.delete();
  }

  public long getCacheSize() {
    Stack<File> files = new Stack<File>();
    long totalSize = 0;
    files.add(this.privateDir);
    files.add(this.publicDir);
    while (!files.isEmpty()) {
      File cur = files.pop();
      if (cur.isDirectory()) {
        for (File f : cur.listFiles())
          files.push(f);
        continue;
      }
      totalSize += cur.length();
    }
    return totalSize;
  }

  private Task<File> loadContent(final String url, String extension,
                                 final File baseDir, boolean forceRefresh) {
    final String fileName = this.canonicalizeFileName(url, extension);
    final File filePath = new File(baseDir, fileName);
    if (!forceRefresh && filePath.exists()) {
      return Task.forResult(filePath);
    }
    return Task.callInBackground(new Callable<File>() {
      @Override
      public File call() throws Exception {
        // The final path is a cache hit as soon as it exists, even during a refresh.
        File download = File.createTempFile("download-", ".tmp", baseDir);
        boolean published = false;
        try {
          java.net.URLConnection connection = new URL(url).openConnection();
          int expectedLength;
          try (InputStream is = connection.getInputStream();
               FileOutputStream fos = new FileOutputStream(download)) {
            expectedLength = connection.getContentLength();
            byte[] buffer = new byte[1024];
            int numRead;
            while ((numRead = is.read(buffer)) != -1) {
              fos.write(buffer, 0, numRead);
            }
          }
          // Some streams report EOF without throwing on a truncated response.
          if (expectedLength >= 0 && download.length() != expectedLength) {
            throw new java.io.IOException("Incomplete cache download");
          }
          published = download.renameTo(filePath);
          if (!published) {
            throw new java.io.IOException("Could not publish cache download");
          }
          return filePath;
        } finally {
          if (!published) {
            download.delete();
          }
        }
      }
    });
  }

  public Task<File> loadContentPrivate(String url, String extension,
                                       boolean forceRefresh) {
    return this.loadContent(url, extension, this.privateDir, forceRefresh);
  }

  public Task<File> loadContentPublic(String url, String extension,
                                      boolean forceRefresh) {
    return this.loadContent(url, extension, this.publicDir, forceRefresh);
  }
}
