package my.trans;

import java.io.EOFException;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

final class Delta {
  static final int BLOCK_SIZE = 256 * 1024;
  static final long MAX_SIZE = 4L << 30;
  private static final int DIGEST_SIZE = 32;
  private static final int MAX_MANIFEST = (int) (MAX_SIZE / BLOCK_SIZE) * DIGEST_SIZE;

  private static MessageDigest sha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException e) {
      throw new AssertionError(e);
    }
  }

  // The final digest covers only bytes present in the file, with no padding.
  static byte[] manifest(FileChannel file, long size) throws IOException {
    if (size < 0 || size > MAX_SIZE) throw new IOException("文件大小超出增量传输范围");
    int blocks = (int) ((size + BLOCK_SIZE - 1) / BLOCK_SIZE);
    byte[] result = new byte[blocks * DIGEST_SIZE];
    if (blocks == 0) return result;
    MessageDigest hash = sha256();
    ByteBuffer buffer = ByteBuffer.allocate(BLOCK_SIZE);
    for (int i = 0; i < blocks; i++) {
      long offset = (long) i * BLOCK_SIZE;
      int count = (int) Math.min(BLOCK_SIZE, size - offset);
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

  static boolean matches(byte[] manifest, long offset, byte[] data, int count) {
    if (offset < 0 || offset >= MAX_SIZE || offset % BLOCK_SIZE != 0
        || count <= 0 || count > BLOCK_SIZE || count > data.length
        || manifest.length > MAX_MANIFEST || manifest.length % DIGEST_SIZE != 0) return false;
    int start = (int) (offset / BLOCK_SIZE) * DIGEST_SIZE;
    if (start + DIGEST_SIZE > manifest.length
        || (count < BLOCK_SIZE && start + DIGEST_SIZE != manifest.length)) return false;
    MessageDigest hash = sha256();
    hash.update(data, 0, count);
    byte[] digest = hash.digest();
    for (int i = 0; i < DIGEST_SIZE; i++) {
      if (manifest[start + i] != digest[i]) return false;
    }
    return true;
  }
}
