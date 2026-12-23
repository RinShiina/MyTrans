package my.trans;

import android.bluetooth.BluetoothSocket;
import java.io.IOException;
import java.util.Arrays;
import java.util.concurrent.*;

final class Check {
  static final byte[] YES = {1}, NO = {0}, EMPTY = {};
  static final int UPGRADE = 0x20, IDLE = 0x10, DELTA = 0x40;
  private Wire mac;
  private byte[] hello;

  private Session connect(int request, int route) throws Exception {
    BluetoothSocket socket = new BluetoothSocket();
    Session session = new Session(new Link(), socket);
    mac = new Wire(socket.receive, socket.send);
    mac.frame(0, new byte[] {1, (byte) request});
    mac.frame(0, new byte[] {1, (byte) route});
    session.negotiate();
    hello = mac.read();
    assert mac.type == 0;
    return session;
  }

  private void handshake(int mode, int delta) throws Exception {
    try (Session s = connect(mode | delta, mode == 0 ? 0 : 1)) {
      assert hello.length == (mode == 0 ? 1 : 39) + (delta == 0 ? 0 : 1);
      assert !s.directCapable && !s.wire.largeEnabled && s.wire.deltaEnabled == (delta != 0);
      assert s.mode() == (mode == 0 ? Link.Mode.BLUETOOTH : mode == 1 ? Link.Mode.WIRELESS : Link.Mode.USB);
    }
    int[] sizes = {mode == 2 ? 39 : 1, mode == 0 ? 1 : 39, mode == 0 ? 1 : 51};
    for (int route = 0; route <= 3; route++) {
      if (route != 0 && sizes[route - 1] == 1) continue;
      try (Session s = connect(mode | delta | UPGRADE | IDLE, route)) {
        assert s.directCapable && s.idleMac && s.wire.largeEnabled && s.wire.deltaEnabled == (delta != 0);
        assert hello[0] == 1 && hello[1] == 2 && hello[2] == (delta == 0 ? 2 : 3);
        int pos = 3;
        for (int size : sizes) {
          assert hello[pos] == size;
          pos += size + 1;
        }
        assert pos == hello.length;
        assert s.mode() == (route == 0 ? Link.Mode.BLUETOOTH : route == 1 ? Link.Mode.USB : Link.Mode.WIRELESS);
      }
    }
  }

  private FutureTask<Wire> request(Session s) throws Exception {
    assert s.reserve() && !s.reserve();
    FutureTask<Wire> decision = new FutureTask<>(() -> s.beginSend(Session.ALLOW_SWITCH));
    new Thread(decision).start();
    assert Arrays.equals(mac.read(), YES) && mac.type == 11;
    assert s.temporary && s.sending;
    return decision;
  }

  private void begin(Session s, boolean allowed) throws Exception {
    s.control(10, YES);
    assert mac.read().length == (allowed ? 1 : 0) && mac.type == 12;
  }

  private void fallback() throws Exception {
    try (Session s = connect(UPGRADE | DELTA, 0)) {
      s.beginReceive();
      begin(s, false);
      s.endReceive();
      assert s.reserve();
      begin(s, false);
      s.beginSend(Session.NORMAL);
      begin(s, false);
      s.finishSend();

      for (boolean afterOffer : new boolean[] {true, false}) {
        FutureTask<Wire> decision = request(s);
        if (afterOffer) {
          begin(s, true);
          s.control(13, NO);
        } else s.control(10, NO);
        assert decision.get(2, TimeUnit.SECONDS) == s.wire;
        assert !s.temporary && !s.isClosing() && s.mode() == Link.Mode.BLUETOOTH;
        s.finishSend();
      }
    }
  }

  private void rejectFinish(Session s) throws Exception {
    try {
      s.receivedFinish(EMPTY);
      throw new AssertionError("unexpected FINISH accepted");
    } catch (IOException expected) {}
  }

  private void direct(byte route) throws Exception {
    try (Session s = connect(UPGRADE | DELTA, 0)) {
      Wire bt = s.wire;
      FutureTask<Wire> decision = request(s);
      begin(s, true);
      s.control(13, new byte[] {route});
      assert decision.get(2, TimeUnit.SECONDS) != bt && s.wire.largeEnabled && !s.reserve();
      rejectFinish(s); // Only the sender emits FINISH.
      CompletableFuture<Void> ack = s.expectAck();
      s.confirm(EMPTY);
      ack.get(2, TimeUnit.SECONDS);
      s.finishSend();
      assert s.finished;
      assert Arrays.equals(DirectGroup.selected.output.toByteArray(), new byte[] {14, 0, 0, 0, 0});
    }
    try (Session s = connect(UPGRADE | DELTA, 0)) {
      begin(s, true);
      s.control(13, new byte[] {route});
      rejectFinish(s);
      s.beginReceive();
      rejectFinish(s);
      s.endReceive();
      s.receivedFinish(EMPTY);
      assert s.finished;
    }
  }

  private void disconnect() throws Exception {
    try (Session s = connect(UPGRADE | DELTA, 0)) {
      FutureTask<Wire> decision = request(s);
      begin(s, true);
      s.disconnect();
      s.control(13, NO); // A late fallback must not restart a cancelled transfer.
      try {
        decision.get(2, TimeUnit.SECONDS);
        throw new AssertionError("cancelled transfer resumed");
      } catch (ExecutionException expected) {
        Throwable cause = expected;
        while (cause instanceof ExecutionException) cause = cause.getCause();
        assert cause instanceof IOException : cause;
      }
    }

    CompletableFuture<Void> ack;
    try (Session s = connect(UPGRADE | DELTA, 0)) {
      ack = s.expectAck();
    }
    assert ack.isCompletedExceptionally();

    DirectGroup.enabled = false;
    try (Session s = connect(UPGRADE | DELTA, 0)) {
      assert !s.directCapable && hello[2] == 1;
      DirectGroup.enabled = true;
      s.refreshCapability();
      assert s.isClosing();
    }
  }

  public static void main(String[] args) throws Exception {
    Check test = new Check();
    for (int mode = 0; mode <= 2; mode++) {
      test.handshake(mode, 0);
      test.handshake(mode, DELTA);
    }
    test.fallback();
    test.direct((byte) 1);
    test.direct((byte) 2);
    test.disconnect();
    System.out.println("Session negotiation, Bluetooth fallback, Direct and disconnect checks passed");
  }
}
