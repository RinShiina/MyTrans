package my.trans;

import android.content.ContentResolver;
import android.content.Context;
import android.content.SharedPreferences;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.MediaStore;
import android.provider.MediaStore.MediaColumns;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.TimeUnit;

// Only URIs created by this receiver enter the private index. The descriptor, not
// MediaStore's potentially stale SIZE column, determines how much survived a kill.
final class PartialFiles {
  private static final long TTL = TimeUnit.DAYS.toMillis(1);
  private static final String OWNED_PENDING =
      MediaColumns.IS_PENDING + "=1 AND " + MediaColumns.OWNER_PACKAGE_NAME + "=?";
  private final SharedPreferences index;
  private final ContentResolver resolver;
  private final String owner;

  PartialFiles(Context context) {
    index = context.getSharedPreferences("partial-files", Context.MODE_PRIVATE);
    resolver = context.getContentResolver();
    owner = context.getPackageName();
  }

  static String key(String peer, long size, String name) {
    return peer + "\t" + size + "\t" + name;
  }

  void track(Uri uri, String key) throws IOException {
    // Commit before the first write so the next process can recover a partial.
    if (!index.edit().putString(uri.toString(), System.currentTimeMillis() + "\t" + key).commit())
      throw new IOException("无法记录接收进度");
  }

  private boolean owned(Uri uri) {
    String id = uri.getLastPathSegment();
    if (id == null || !id.matches("[0-9]+")) return false;
    String volume = MediaStore.VOLUME_EXTERNAL_PRIMARY;
    if (!uri.equals(Uri.withAppendedPath(MediaStore.Downloads.getContentUri(volume), id))
        && !uri.equals(Uri.withAppendedPath(MediaStore.Images.Media.getContentUri(volume), id)))
      return false;
    String[] columns = {MediaColumns.IS_PENDING, MediaColumns.OWNER_PACKAGE_NAME};
    try (Cursor c = resolver.query(uri, columns, null, null, null)) {
      return c != null && c.moveToFirst() && c.getInt(0) == 1 && owner.equals(c.getString(1));
    }
  }

  void discard(Uri uri) {
    try {
      if (owned(uri)) resolver.delete(uri, OWNED_PENDING, new String[] {owner});
      index.edit().remove(uri.toString()).apply();
    } catch (RuntimeException ignored) {
      // Retry transient provider failures on the next pass.
    }
  }

  private static final class Entry {
    final Uri uri;
    final long created;
    final String key;
    final long bytes;

    Entry(Uri uri, String value, long bytes) {
      String[] fields = value.split("\t", 2);
      this.uri = uri;
      this.created = Long.parseLong(fields[0]);
      this.key = fields[1];
      this.bytes = bytes;
    }
  }

  // Called before a new transfer, after a failed transfer and at service start.
  // The current transfer is never under construction during this pass.
  Uri sweep(String wanted, String completed) {
    ArrayList<Entry> entries = new ArrayList<>();
    long now = System.currentTimeMillis();
    for (Map.Entry<String, ?> pair : index.getAll().entrySet()) {
      Uri uri = Uri.parse(pair.getKey());
      try {
        if (!owned(uri)) {
          index.edit().remove(pair.getKey()).apply();
          continue;
        }
        try (ParcelFileDescriptor fd = resolver.openFileDescriptor(uri, "r")) {
          if (fd == null) continue;
          Entry entry = new Entry(uri, (String) pair.getValue(), fd.getStatSize());
          if (entry.created > now
              || now - entry.created >= TTL
              || entry.key.equals(completed)
              || entry.bytes < Delta.BLOCK_SIZE
              || entry.bytes > Delta.MAX_SIZE) discard(uri);
          else entries.add(entry);
        }
      } catch (IOException | RuntimeException ignored) {
        // Never open or delete an unverified URI.
      }
    }
    // Keep the longest prefix per transfer, then bound idle storage to 16 GiB / 8 files.
    entries.sort(Comparator.comparingLong((Entry e) -> e.bytes).reversed());
    Set<String> seen = new HashSet<>();
    long remaining = Delta.MAX_SIZE;
    Uri result = null;
    for (Entry entry : entries) {
      if (seen.size() >= 8 || entry.bytes > remaining || !seen.add(entry.key)) {
        discard(entry.uri);
      } else {
        remaining -= entry.bytes;
        if (entry.key.equals(wanted)) result = entry.uri;
      }
    }
    return result;
  }
}
