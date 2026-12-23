package my.trans;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.zip.DataFormatException;
import java.util.zip.Deflater;
import java.util.zip.Inflater;

final class BlockCodec {
  static final int LIMIT = 32 * 1024;

  static byte[] encode(byte[] input, int count) {
    if (count < 256 || count > LIMIT) return null;
    // Include the original size field in the 10% savings target.
    byte[] frame = new byte[count * 9 / 10];
    ByteBuffer.wrap(frame).putInt(count);
    Deflater encoder = new Deflater(5, true);
    try {
      encoder.setInput(input, 0, count);
      encoder.finish();
      int n = encoder.deflate(frame, 4, frame.length - 4);
      return encoder.finished() ? Arrays.copyOf(frame, n + 4) : null;
    } finally {
      encoder.end();
    }
  }

  static byte[] decode(byte[] frame) throws IOException {
    if (frame.length < 5 || frame.length > LIMIT) throw new IOException("压缩块长度异常");
    int size = ByteBuffer.wrap(frame).getInt();
    if (size < 1 || size > LIMIT) throw new IOException("原始块长度异常");
    Inflater decoder = new Inflater(true);
    try {
      decoder.setInput(frame, 4, frame.length - 4);
      byte[] output = new byte[size + 1];
      if (decoder.inflate(output) != size || !decoder.finished() || decoder.getRemaining() != 0)
        throw new IOException("压缩块不完整");
      return Arrays.copyOf(output, size);
    } catch (DataFormatException e) {
      throw new IOException("压缩块无效", e);
    } finally {
      decoder.end();
    }
  }
}
