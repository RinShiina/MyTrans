package my.trans;

import android.content.ContentUris;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.MediaStore.MediaColumns;
import java.io.Closeable;
import java.io.FileInputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.util.function.BooleanSupplier;

// Hold the same descriptor from the manifest through the final reference.
final class PreviousFile implements Closeable {
  private FileInputStream file;
  private long size;
  private int block;

  byte[] find(Context context, Uri collection, String folder, String name, Uri partial,
      long total, BooleanSupplier cancelled) {
    block = Delta.blockFor(total);
    if (partial != null) {
      byte[] prefix = load(context, partial, true, total, cancelled);
      if (prefix.length > 0 || cancelled.getAsBoolean()) return prefix;
    }
    String owner = context.getPackageName();
    String[] fields = {
      MediaColumns._ID,
      MediaColumns.DISPLAY_NAME,
      MediaColumns.RELATIVE_PATH,
      MediaColumns.OWNER_PACKAGE_NAME
    };
    String where =
        MediaColumns.DISPLAY_NAME
            + "=? AND "
            + MediaColumns.RELATIVE_PATH
            + "=? AND "
            + MediaColumns.OWNER_PACKAGE_NAME
            + "=? AND "
            + MediaColumns.IS_PENDING
            + "=0 AND "
            + MediaColumns.IS_TRASHED
            + "=0";
    try {
      Uri uri;
      try (Cursor c =
          context
              .getContentResolver()
              .query(collection, fields, where, new String[] {name, folder, owner}, null)) {
        // MediaStore may use case-insensitive matching. Require exact strings here.
        if (c == null
            || !c.moveToFirst()
            || !name.equals(c.getString(1))
            || !folder.equals(c.getString(2))
            || !owner.equals(c.getString(3))) return new byte[0];
        uri = ContentUris.withAppendedId(collection, c.getLong(0));
      }
      return load(context, uri, false, total, cancelled);
    } catch (RuntimeException ignored) {
      return new byte[0];
    }
  }

  private byte[] load(Context context, Uri uri, boolean partial, long total,
      BooleanSupplier cancelled) {
    try {
      ParcelFileDescriptor fd = context.getContentResolver().openFileDescriptor(uri, "r");
      if (fd == null) return new byte[0];
      file = new ParcelFileDescriptor.AutoCloseInputStream(fd);
      FileChannel channel = file.getChannel();
      size = Math.min(channel.size(), total);
      if (partial) size -= size % block;
      if (size > 0) return Delta.manifest(channel, size, total, cancelled);
    } catch (IOException | RuntimeException ignored) {
      // Unavailable files and unseekable providers fall back to a full transfer.
    }
    close();
    return new byte[0];
  }

  byte[] read(long offset, int length) throws IOException {
    if (file == null
        || offset < 0
        || offset % block != 0
        || length <= 0
        || length != Math.min(block, size - offset)) throw new IOException("无效的文件引用");
    ByteBuffer data = ByteBuffer.allocate(length);
    while (data.hasRemaining()) {
      if (file.getChannel().read(data, offset + data.position()) <= 0)
        throw new IOException("旧文件已发生变化");
    }
    return data.array();
  }

  @Override
  public void close() {
    if (file == null) return;
    try {
      file.close();
    } catch (IOException ignored) {
    }
    file = null;
  }
}
