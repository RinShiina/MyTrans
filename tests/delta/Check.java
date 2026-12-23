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
      manifest = Delta.manifest(file, bytes.length);
      assert file.position() == 7;
      assert Arrays.equals(manifest, Files.readAllBytes(Paths.get(args[0] + ".sha")));
      for (long size : new long[] {-1, bytes.length + 1, Delta.MAX_SIZE + 1, Long.MAX_VALUE}) {
        try {
          Delta.manifest(file, size);
          throw new AssertionError(size);
        } catch (IOException expected) {}
      }
    }
    byte[] chunk = new byte[block];
    for (int off = 0; off < bytes.length; off += block) {
      int n = Math.min(block, bytes.length - off);
      System.arraycopy(bytes, off, chunk, 0, n);
      assert Delta.matches(manifest, off, chunk, n);
      assert !Delta.matches(manifest, off + 1, chunk, n);
      assert !Delta.matches(Arrays.copyOf(manifest, manifest.length - 1), off, chunk, n);
      assert !Delta.matches(manifest, off, chunk, n - 1);
      chunk[0] ^= 0x80;
      assert !Delta.matches(manifest, off, chunk, n);
    }
    for (long off : new long[] {Long.MIN_VALUE, -1, Delta.MAX_SIZE, Long.MAX_VALUE}) {
      assert !Delta.matches(manifest, off, bytes, block);
    }
    assert !Delta.matches(manifest, 0, chunk, 0);
    assert !Delta.matches(manifest, 0, chunk, block + 1);
    if (bytes.length >= block) {
      long last = Delta.MAX_SIZE - block;
      byte[] maxList = new byte[(int) (Delta.MAX_SIZE / block) * 32];
      System.arraycopy(manifest, 0, maxList, maxList.length - 32, 32);
      assert Delta.matches(maxList, last, bytes, block);
      assert !Delta.matches(Arrays.copyOf(maxList, maxList.length + 32), last, bytes, block);
    }
  }
}
