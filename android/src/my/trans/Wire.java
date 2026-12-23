package my.trans;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.UUID;
import javax.crypto.*;
import javax.crypto.spec.*;

final class Wire {
  static final UUID ID = UUID.fromString("2bd1d644-f348-4c66-b002-4ece51c32b4d");
  static final int HELLO = 0, FILE = 1, TEXT = 2, CHUNK = 3, END = 4, ACK = 5;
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

  void send(String name, long size, InputStream src, Progress progress) throws Exception {
    ByteArrayOutputStream header = new ByteArrayOutputStream();
    new DataOutputStream(header).writeLong(size);
    if (name != null) header.write(name.getBytes(StandardCharsets.UTF_8));
    if (header.size() > 1024) throw new IOException("文件名太长");
    frame(name == null ? TEXT : FILE, header.toByteArray());
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    byte[] buf = new byte[key == null ? 32768 : LIMIT];
    long n = 0;
    for (int count; (count = src.read(buf)) != -1; ) {
      if (count == 0) continue;
      hash.update(buf, 0, count);
      byte[] packed = key == null ? BlockCodec.encode(buf, count) : null;
      if (packed == null) write(CHUNK, buf, count);
      else frame(6, packed);
      progress.update(n += count);
    }
    if (size >= 0 && size != n) throw new IOException("文件大小发生变化");
    frame(END, hash.digest());
  }
}
