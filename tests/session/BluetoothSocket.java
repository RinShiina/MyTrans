package android.bluetooth;

import java.io.*;

// A pair of pipes keeps the RFCOMM lifetime signal open while Session uses Fast.
public class BluetoothSocket implements Closeable {
  private final PipedInputStream in = new PipedInputStream();
  public final PipedOutputStream send = new PipedOutputStream(in);
  public final PipedInputStream receive = new PipedInputStream();
  private final PipedOutputStream out = new PipedOutputStream(receive);

  public BluetoothSocket() throws IOException {}
  public InputStream getInputStream() { return in; }
  public OutputStream getOutputStream() { return out; }
  public void close() throws IOException {
    send.close();
    out.close();
  }
}
