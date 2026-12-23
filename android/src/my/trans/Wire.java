package my.trans;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import javax.crypto.*;
import javax.crypto.spec.*;

final class Wire {
  static final UUID ID = UUID.fromString("2bd1d644-f348-4c66-b002-4ece51c32b4d");
  static final int HELLO = 0, FILE = 1, TEXT = 2, CHUNK = 3, END = 4, ACK = 5;
  static final int PACKED = 6, DELTA = 7, MANIFEST = 8, REFERENCE = 9;
  static final int CAP_DELTA = 0x40;
  boolean deltaEnabled;
  boolean largeEnabled;
  // Only a broken data write is replayable. After END an ACK may have been lost.
  boolean interruptedWrite;
  private boolean resumable;
  private volatile CompletableFuture<byte[]> expectedManifest;
  static final int LIMIT = 262144, TEXT_LIMIT = 512 * 1024;
  final DataInputStream in;
  final DataOutputStream out;
  final byte[] key;
  long tx, rx;
  Cipher encrypt, decrypt;

  Wire(InputStream i, OutputStream o) {
    this(i, o, null);
  }

  Wire(InputStream i, OutputStream o, byte[] k) {
    key = k;
    in = new DataInputStream(new BufferedInputStream(i));
    out = new DataOutputStream(new BufferedOutputStream(o));
  }

  // One fresh session key per Bluetooth connection. Direction + counter form the nonce.
  byte[] crypt(int mode, byte[] input) throws IOException {
    try {
      boolean send = mode == Cipher.ENCRYPT_MODE;
      byte[] nonce =
          ByteBuffer.allocate(12).putInt(send ? 1 : 0).putLong(send ? tx++ : rx++).array();
      Cipher c = send ? encrypt : decrypt;
      if (c == null) {
        c = Cipher.getInstance("AES/GCM/NoPadding");
        if (send) encrypt = c;
        else decrypt = c;
      }
      c.init(mode, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
      return c.doFinal(input);
    } catch (Exception ex) {
      throw new IOException("安全连接已断开", ex);
    }
  }

  synchronized void write(int type, byte[] bytes, int count) throws IOException {
    try {
      emit(type, bytes, count);
    } catch (IOException e) {
      if (resumable && (type == CHUNK || type == PACKED || type == REFERENCE))
        interruptedWrite = true;
      throw e;
    }
  }

  private void emit(int type, byte[] bytes, int count) throws IOException {
    if (key != null) {
      byte[] encrypted =
          crypt(
              Cipher.ENCRYPT_MODE,
              ByteBuffer.allocate(count + 1).put((byte) type).put(bytes, 0, count).array());
      out.writeInt(encrypted.length);
      out.write(encrypted);
      out.flush();
      return;
    }
    out.writeByte(type);
    out.writeInt(count);
    out.write(bytes, 0, count);
    out.flush();
  }

  void frame(int type, byte[] bytes) throws IOException {
    write(type, bytes, bytes.length);
  }

  int type;

  byte[] read() throws IOException {
    if (key != null) {
      int n = in.readInt();
      if (n < 17 || n > LIMIT + 17) throw new IOException("数据长度异常");
      byte[] buf = new byte[n];
      in.readFully(buf);
      byte[] plain = crypt(Cipher.DECRYPT_MODE, buf);
      type = plain[0];
      return java.util.Arrays.copyOfRange(plain, 1, plain.length);
    }
    type = in.readUnsignedByte();
    int length = in.readInt();
    if (length < 0 || length > LIMIT) throw new IOException("数据长度异常");
    byte[] b = new byte[length];
    in.readFully(b);
    return b;
  }

  interface Progress {
    void update(long n);
  }

  // References can finish crossing the wire long before the receiver has
  // copied the promised bytes on disk. Keep the original timeout for normal sends.
  static int ackWait(long reused) {
    long extra = Math.max(0L, Math.min(reused, Delta.MAX_SIZE) - Delta.LEGACY_MAX);
    return 45 + (int) (extra / (64L << 20));
  }

  boolean canDelta(long size) {
    return deltaEnabled && size >= (1 << 20)
        && size <= (largeEnabled ? Delta.MAX_SIZE : Delta.LEGACY_MAX);
  }

  // Only the sender waits here. The receive loop remains free to dispatch inbound frames.
  private byte[] requestManifest(byte[] header) throws Exception {
    CompletableFuture<byte[]> pending = new CompletableFuture<>();
    expectedManifest = pending;
    try {
      frame(DELTA, header);
      return pending.get(45, TimeUnit.SECONDS);
    } finally {
      expectedManifest = null;
    }
  }

  void acceptManifest(byte[] data) throws IOException {
    CompletableFuture<byte[]> pending = expectedManifest;
    if (data.length > Delta.MAX_MANIFEST
        || data.length % 32 != 0
        || pending == null
        || !pending.complete(data)) throw new IOException("无效的文件摘要");
  }

  void disconnected() {
    CompletableFuture<byte[]> pending = expectedManifest;
    if (pending != null) pending.completeExceptionally(new IOException("连接已断开"));
  }

  long send(String name, long size, InputStream src, Progress progress) throws Exception {
    interruptedWrite = false;
    resumable = name != null && canDelta(size);
    ByteArrayOutputStream header = new ByteArrayOutputStream();
    new DataOutputStream(header).writeLong(size);
    if (name != null) header.write(name.getBytes(StandardCharsets.UTF_8));
    if (header.size() > 1024) throw new IOException("文件名太长");
    byte[] manifest = null;
    if (resumable) manifest = requestManifest(header.toByteArray());
    else frame(name == null ? TEXT : FILE, header.toByteArray());

    boolean compare = manifest != null && manifest.length > 0;
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    int frameSize = key == null ? 32768 : LIMIT;
    byte[] buf = new byte[compare ? Delta.blockFor(size) : frameSize];
    byte[] part = buf.length > frameSize ? new byte[frameSize] : buf;
    long n = 0, reused = 0;
    for (int count; (count = src.read(buf)) != -1; ) {
      if (count == 0) continue;
      // Providers may split one logical block into several short reads.
      while (compare && count < buf.length) {
        int more = src.read(buf, count, buf.length - count);
        if (more == -1) break;
        if (more == 0) throw new IOException("读取文件失败");
        count += more;
      }
      if (size >= 0 && n + count > size) throw new IOException("文件大小发生变化");
      hash.update(buf, 0, count);
      if (compare && Delta.matches(manifest, n, buf, count, size)) {
        frame(REFERENCE, ByteBuffer.allocate(4).putInt(count).array());
        reused += count;
        progress.update(n += count);
      } else {
        for (int off = 0; off < count; off += part.length) {
          int len = Math.min(part.length, count - off);
          if (part != buf) System.arraycopy(buf, off, part, 0, len);
          byte[] packed = key == null ? BlockCodec.encode(part, len) : null;
          if (packed == null) write(CHUNK, part, len);
          else frame(PACKED, packed);
          progress.update(n += len);
        }
      }
    }
    if (size >= 0 && size != n) throw new IOException("文件大小发生变化");
    frame(END, hash.digest());
    return reused;
  }
}
