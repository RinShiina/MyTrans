package my.trans;

import java.io.EOFException;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;

final class Delta {
  static final int BLOCK_SIZE = 256 * 1024;
  static final long LEGACY_MAX = 1L << 30;
  static final long MAX_SIZE = 16L << 30;
  static final int MAX_MANIFEST = 128 * 1024;
  private static final int DIGEST_SIZE = 32;

  // Match Swift's block size using the full advertised length, not the length
  // of an older copy or a partial download. At most 4096 digests fit in a frame.
  static int blockFor(long total) {
    int block = BLOCK_SIZE;
    while (total > (long) block * (MAX_MANIFEST / DIGEST_SIZE) && block < 4 << 20) block *= 2;
    return block;
  }

  private static MessageDigest sha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException e) {
      throw new AssertionError(e);
    }
  }

  static byte[] manifest(FileChannel file, long size, long total, BooleanSupplier cancelled)
      throws IOException {
    if (size < 0 || size > total || total > MAX_SIZE) throw new IOException("文件大小超出增量传输范围");
    int block = blockFor(total);
    int blocks = (int) ((size + block - 1) / block);
    byte[] result = new byte[blocks * DIGEST_SIZE];
    if (blocks == 0) return result;
    MessageDigest hash = sha256();
    ByteBuffer buffer = ByteBuffer.allocate(block);
    long start = System.nanoTime();
    for (int i = 0; i < blocks; i++) {
      // Keep the scanned prefix if storage is slow. The sender waits 45 seconds.
      if (cancelled.getAsBoolean() || System.nanoTime() - start >= TimeUnit.SECONDS.toNanos(30))
        return Arrays.copyOf(result, i * DIGEST_SIZE);
      long offset = (long) i * block;
      int count = (int) Math.min(block, size - offset);
      buffer.clear();
      buffer.limit(count);
      while (buffer.hasRemaining()) {
        if (file.read(buffer, offset + buffer.position()) <= 0) throw new EOFException("旧文件读取不完整");
      }
      hash.update(buffer.array(), 0, count);
      System.arraycopy(hash.digest(), 0, result, i * DIGEST_SIZE, DIGEST_SIZE);
    }
    return result;
  }

  static boolean matches(byte[] manifest, long offset, byte[] data, int count, long total) {
    int block = blockFor(total);
    if (total > MAX_SIZE || offset < 0 || offset >= total || offset % block != 0
        || count != Math.min(block, total - offset) || count > data.length
        || manifest.length > MAX_MANIFEST || manifest.length % DIGEST_SIZE != 0) return false;
    int start = (int) (offset / block) * DIGEST_SIZE;
    if (start + DIGEST_SIZE > manifest.length) return false;
    MessageDigest hash = sha256();
    hash.update(data, 0, count);
    byte[] digest = hash.digest();
    for (int i = 0; i < DIGEST_SIZE; i++) {
      if (manifest[start + i] != digest[i]) return false;
    }
    return true;
  }
}
