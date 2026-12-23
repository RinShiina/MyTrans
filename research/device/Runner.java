package my.trans.lab;

import android.app.Instrumentation;
import android.bluetooth.*;
import android.content.Context;
import android.os.Bundle;
import java.io.*;
import java.nio.ByteBuffer;
import java.security.MessageDigest;
import java.util.BitSet;

// Test protocol only. The receiver has no file-system access to user documents.
// Keep one 16 MiB assembly buffer; only complete, verified runs count.
public class Runner extends Instrumentation {
  static final int BLOCK = 32768, COUNT = 512;
  final byte[] assembled = new byte[BLOCK * COUNT];
  final BitSet seen = new BitSet(COUNT);
  int id = -1, stall, slowIndex;
  boolean finished, repaired;
  Wire fast;

  public void onCreate(Bundle b) {
    super.onCreate(b);
    start();
  }

  public void onStart() {
    Context c = getTargetContext();
    Bundle result = new Bundle();
    String peer = c.getSharedPreferences("devices", Context.MODE_PRIVATE).getString("peer", "");
    if (peer.isEmpty()) {
      result.putString("error", "Pair in MyTrans first");
      finish(1, result);
      return;
    }
    try (BluetoothServerSocket ss =
            c.getSystemService(BluetoothManager.class)
                .getAdapter()
                .listenUsingRfcommWithServiceRecord("MyTrans Lab", Wire.ID);
        BluetoothSocket s = ss.accept(45000);
        Fast f = new Fast()) {
      BluetoothDevice d = s.getRemoteDevice();
      if (!peer.equals(d.getAddress()) || d.getBondState() != BluetoothDevice.BOND_BONDED)
        throw new IOException("peer");
      Wire bt = new Wire(s.getInputStream(), s.getOutputStream());
      byte[] req = bt.read();
      if (bt.type != 0 || req.length != 2 || req[0] != 1 || req[1] != 2)
        throw new IOException("USB required");
      bt.frame(0, f.offer(c, true));
      byte[] chosen = bt.read();
      if (!f.ready || chosen[1] != 1) throw new IOException("no fast stream");
      fast = f.stream;
      f.socket.setSoTimeout(15000);
      new Thread(
              () -> {
                try {
                  while (true) {
                    byte[] b = bt.read();
                    if (bt.type != 11) throw new IOException();
                    int delay;
                    synchronized (this) {
                      delay = stall;
                    }
                    if (delay > 0) Thread.sleep(delay);
                    acceptBlock(b, true);
                  }
                } catch (Exception e) {
                  f.close();
                }
              },
              "RFCOMM lane")
          .start();
      while (true) {
        byte[] b = fast.read();
        if (fast.type == 16) break;
        if (fast.type == 10) begin(b);
        else if (fast.type == 11) acceptBlock(b, false);
        else if (fast.type == 12) checkTail(b);
        else throw new IOException("unknown frame");
      }
      result.putString("result", "complete");
      finish(0, result);
    } catch (Exception e) {
      result.putString("error", e.toString());
      finish(1, result);
    }
  }

  synchronized void begin(byte[] b) throws IOException {
    ByteBuffer x = ByteBuffer.wrap(b);
    if (id != -1 && !finished) throw new IOException("overlap");
    id = x.getInt();
    slowIndex = x.getInt();
    stall = x.getInt();
    if (stall < 0 || stall > 1000 || slowIndex < -1 || slowIndex >= COUNT)
      throw new IOException("bounds");
    seen.clear();
    finished = false;
    repaired = false;
    fast.frame(10, ByteBuffer.allocate(4).putInt(id).array());
  }

  synchronized void acceptBlock(byte[] b, boolean slow) throws Exception {
    if (b.length != BLOCK + 8) throw new IOException("length");
    ByteBuffer h = ByteBuffer.wrap(b);
    int run = h.getInt(), index = h.getInt();
    if (run != id || index < 0 || index >= COUNT || (slow && index != slowIndex))
      throw new IOException("range");
    if (!seen.get(index)) {
      System.arraycopy(b, 8, assembled, index * BLOCK, BLOCK);
      seen.set(index);
      if (!slow && index == slowIndex) repaired = true;
    }
    if (!finished && seen.cardinality() == COUNT) {
      finished = true;
      byte[] digest = MessageDigest.getInstance("SHA-256").digest(assembled);
      fast.frame(
          13,
          ByteBuffer.allocate(37).putInt(id).put((byte) (repaired ? 1 : 0)).put(digest).array());
    }
    if (slow) fast.frame(15, ByteBuffer.allocate(4).putInt(id).array());
  }

  synchronized void checkTail(byte[] b) throws IOException {
    if (ByteBuffer.wrap(b).getInt() != id) throw new IOException();
    if (!finished && slowIndex >= 0 && !seen.get(slowIndex))
      fast.frame(14, ByteBuffer.allocate(4).putInt(id).array());
  }
}
