package my.trans;

import java.io.IOException;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;

public class Check {
  public static void main(String[] args) throws Exception {
    int block = Delta.BLOCK_SIZE;
    byte[] bytes = Files.readAllBytes(Paths.get(args[0]));
    byte[] manifest;
    try (FileChannel file = FileChannel.open(Paths.get(args[0]))) {
      file.position(7);
      manifest = Delta.manifest(file, bytes.length, bytes.length, () -> false);
      assert file.position() == 7;
      assert Arrays.equals(manifest, Files.readAllBytes(Paths.get(args[0] + ".sha")));
      for (long size : new long[] {-1, bytes.length + 1, Delta.MAX_SIZE + 1, Long.MAX_VALUE}) {
        try {
          Delta.manifest(file, size, size, () -> false);
          throw new AssertionError(size);
        } catch (IOException expected) {}
      }
    }
    byte[] chunk = new byte[block];
    for (int off = 0; off < bytes.length; off += block) {
      int n = Math.min(block, bytes.length - off);
      System.arraycopy(bytes, off, chunk, 0, n);
      assert Delta.matches(manifest, off, chunk, n, bytes.length);
      assert !Delta.matches(manifest, off + 1, chunk, n, bytes.length);
      assert !Delta.matches(Arrays.copyOf(manifest, manifest.length - 1), off, chunk, n, bytes.length);
      assert !Delta.matches(manifest, off, chunk, n - 1, bytes.length);
      chunk[0] ^= 0x80;
      assert !Delta.matches(manifest, off, chunk, n, bytes.length);
    }
    for (long off : new long[] {Long.MIN_VALUE, -1, Delta.MAX_SIZE, Long.MAX_VALUE}) {
      assert !Delta.matches(manifest, off, bytes, block, bytes.length);
    }
    assert !Delta.matches(manifest, 0, chunk, 0, bytes.length);
    assert !Delta.matches(manifest, 0, chunk, block + 1, bytes.length);
    if (bytes.length == 0) {
      for (int power = 0; power <= 4; power++) {
        long total = Delta.LEGACY_MAX << power;
        int length = block << power;
        assert Delta.blockFor(total) == length;
        if (power > 0) assert Delta.blockFor(total / 2 + 1) == length;
        byte[] data = new byte[length];
        long last = total - length;
        byte[] maxList = new byte[Delta.MAX_MANIFEST];
        byte[] digest = java.security.MessageDigest.getInstance("SHA-256").digest(data);
        System.arraycopy(digest, 0, maxList, maxList.length - 32, 32);
        assert Delta.matches(maxList, last, data, length, total);
        assert !Delta.matches(Arrays.copyOf(maxList, maxList.length + 32), last, data, length, total);
        assert !Delta.matches(maxList, last + 1, data, length, total);
      }
    }
  }
}
