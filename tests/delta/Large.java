package my.trans;

import java.io.*;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.Arrays;

// A sparse source makes the 1 GiB boundary inexpensive. The old prefix was
// interrupted exactly at that boundary and must use the NEW file's block size.
final class Large {
  public static void main(String[] args) throws Exception {
    Path path = Paths.get(args[0]);
    long total = Files.size(path);
    byte[] prefix;
    try (FileChannel file = FileChannel.open(path)) {
      assert Delta.manifest(file, Delta.LEGACY_MAX, total, () -> true).length == 0;
      prefix = Delta.manifest(file, Delta.LEGACY_MAX, total, () -> false);
    }
    assert Arrays.equals(prefix, Files.readAllBytes(Paths.get(args[0] + ".sha")));

    class Reply extends ByteArrayOutputStream {
      Wire sender;
      int packets;
      public void flush() throws IOException {
        if (++packets == 1) sender.acceptManifest(prefix);
      }
    }
    Reply output = new Reply();
    Wire sender = new Wire(new ByteArrayInputStream(new byte[0]), output, new byte[32]);
    output.sender = sender;
    assert Wire.ackWait(0) == 45 && Wire.ackWait(Delta.LEGACY_MAX) == 45;
    assert Wire.ackWait(Delta.MAX_SIZE) == 285;
    sender.deltaEnabled = true;
    assert sender.canDelta(Delta.LEGACY_MAX) && !sender.canDelta(total);
    sender.largeEnabled = true;
    assert sender.canDelta(total) && sender.canDelta(Delta.MAX_SIZE);
    assert !sender.canDelta(Delta.MAX_SIZE + 1);
    try (InputStream src = new BufferedInputStream(Files.newInputStream(path))) {
      long reused = sender.send("video.bin", total, src, n -> {});
      assert reused == Delta.LEGACY_MAX;
    }
    // Header + references + two full-sized chunks + one-byte tail + END.
    assert output.packets == 1 + prefix.length / 32 + 3 + 1;
    DataInputStream frames = new DataInputStream(new ByteArrayInputStream(output.toByteArray()));
    for (int i = 0; i < output.packets; i++) {
      int size = frames.readInt();
      assert size >= 17 && size <= Wire.LIMIT + 17;
      frames.skipNBytes(size);
    }
    assert frames.read() == -1;
  }
}
