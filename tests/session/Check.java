package my.trans;

import android.bluetooth.BluetoothSocket;
import java.io.IOException;
import java.util.Arrays;
import java.util.concurrent.*;

final class Check {
  static final byte[] YES = {1}, NO = {0}, EMPTY = {};
  static final int UPGRADE = 0x20, IDLE = 0x10, DELTA = 0x40, EXTENDED = UPGRADE | DELTA | 0x80;
  private Link service;
  private Wire mac;
  private byte[] hello;

  private Session connect(int request, int route) throws Exception {
    BluetoothSocket socket = new BluetoothSocket();
    service = new Link();
    Session session = new Session(service, socket);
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
    return request(s, Session.ALLOW_SWITCH);
  }

  private FutureTask<Wire> request(Session s, int choice) throws Exception {
    assert s.reserve() && !s.reserve();
    FutureTask<Wire> decision = new FutureTask<>(() -> s.beginSend(choice));
    new Thread(decision).start();
    assert Arrays.equals(mac.read(), new byte[] {(byte) choice}) && mac.type == 11;
    assert service.delay == 40000;
    assert s.temporary && s.sending;
    return decision;
  }

  private void begin(Session s, boolean allowed) throws Exception {
    s.control(10, YES);
    assert mac.read().length == (allowed ? 2 : 0) && mac.type == 12;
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

  private void endpoints(byte[] offer, int flags, int... lengths) {
    assert offer[0] == 1 && offer[1] == 2 && offer[2] == flags;
    int offset = 3;
    for (int n : lengths) {
      assert offer[offset] == n;
      offset += 1 + n;
    }
    assert offset == offer.length;
  }

  private void probe(Session s) throws Exception {
    Runnable previous = service.timer;
    s.control(10, new byte[] {2});
    endpoints(mac.read(), DirectGroup.enabled ? 7 : 5, 1, 39, 51, 51);
    assert mac.type == 12 && s.temporary && service.delay == 33000;
    if (previous != null) previous.run();
    assert !s.isClosing();
  }

  private void wireless() throws Exception {
    try (Session s = connect(EXTENDED | 2, 4)) {
      endpoints(hello, 7, 39, 39, 51, 51);
      assert s.extended && s.peerActive && !s.temporary && s.mode() == Link.Mode.WIRELESS;
    }
    Link.wifi = false;
    try (Session s = connect(EXTENDED | 1, 0)) {
      endpoints(hello, 5, 1, 1, 1, 1);
      assert !s.peerActive;
    }
    Link.wifi = true;
    DirectGroup.enabled = false;
    for (byte route = 3; route <= 5; route++) {
      try (Session s = connect(EXTENDED | 1, 0)) {
        assert !s.directCapable;
        FutureTask<Wire> decision = request(s, Session.IF_IDLE);
        probe(s);
        s.control(13, new byte[] {route});
        assert decision.get(2, TimeUnit.SECONDS) == s.wire;
        assert s.mode() == Link.Mode.WIRELESS && !s.temporary && s.peerActive == (route == 5);
        s.finishSend();
        assert !s.finished && service.timer == null;
      }
    }
    try (Session s = connect(EXTENDED, 0)) {
      FutureTask<Wire> decision = request(s);
      probe(s);
      s.control(10, YES);
      assert Arrays.equals(mac.read(), new byte[] {2}) && mac.type == 12;
      assert decision.get(2, TimeUnit.SECONDS) == null && s.accelerationCode == 2;
    }
    DirectGroup.enabled = true;
    try (Session s = connect(EXTENDED, 0)) {
      probe(s);
      Runnable old = service.timer;
      begin(s, true);
      old.run();
      assert !s.isClosing() && service.delay == 33000;
      s.control(13, YES);
      assert s.temporary && !s.peerActive && s.mode() == Link.Mode.WIRELESS;
    }
  }

  private void panel() throws Exception {
    try (Session s = connect(EXTENDED, 0)) {
      assert !s.panelSupported;
      service.supportPanel = true;
      s.control(Session.BEGIN, new byte[] {2});
      endpoints(mac.read(), 15, 1, 39, 51, 51);
      assert s.panelSupported;
      s.control(Session.SELECT, new byte[] {6});
      FutureTask<Wire> pending = request(s, Session.KEEP_WIFI);
      s.control(Session.BEGIN, new byte[] {3});
      endpoints(mac.read(), 15, 1, 39, 51, 51);
      s.control(Session.SELECT, new byte[] {8});
      assert pending.get(2, TimeUnit.SECONDS) == null && s.accelerationCode == 8;
      assert !s.busy() && !s.accelerated && !s.peerActive;

      pending = request(s, Session.KEEP_WIFI);
      s.control(Session.BEGIN, new byte[] {3});
      endpoints(mac.read(), 15, 1, 39, 51, 51);
      s.control(Session.SELECT, new byte[] {5});
      assert pending.get(2, TimeUnit.SECONDS) == s.wire;
      assert s.accelerated && s.peerActive && !s.temporary;
      s.finishSend();
    }
  }

  private void decline() throws Exception {
    try (Session s = connect(EXTENDED, 0)) {
      FutureTask<Wire> pending = request(s, Session.IF_IDLE);
      probe(s);
      begin(s, true);
      probe(s); // Auto-join changed the LAN before the Mac joined the group.
      assert !pending.isDone() && s.temporary;
      s.control(13, new byte[] {6});
      assert pending.get(2, TimeUnit.SECONDS) == null && s.accelerationCode == 6;
      for (byte reason : new byte[] {6, 7, 0}) {
        FutureTask<Wire> decision = request(s, Session.IF_IDLE);
        assert s.accelerationCode == -1 && s.accelerationError.isEmpty();
        probe(s);
        s.control(13, new byte[] {reason});
        assert decision.get(2, TimeUnit.SECONDS) == null && !s.busy() && !s.isClosing();
        assert s.accelerationCode == reason && service.shown.equals(s.accelerationError);
        assert service.feedbacks == (reason == 0 ? 1 : 0);
      }
      FutureTask<Wire> decision = request(s);
      s.control(10, NO);
      assert decision.get(2, TimeUnit.SECONDS) == null && s.accelerationCode == 0 && !s.busy();
      probe(s);
      s.control(13, new byte[] {6});
      assert !s.busy() && s.accelerationCode == -1 && s.accelerationError.isEmpty();
      assert s.reserve();
      s.control(10, new byte[] {2});
      assert Arrays.equals(mac.read(), YES) && s.queued;
      s.beginSend(Session.NORMAL);
      s.control(10, new byte[] {2});
      assert Arrays.equals(mac.read(), YES) && s.sending && !s.temporary && !s.isClosing();
      s.finishSend();
      s.beginReceive();
      assert s.beginSend(Session.IF_IDLE) == null && s.accelerationCode == 1 && !s.sending;
      s.endReceive();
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
    test.wireless();
    test.decline();
    test.panel();
    test.disconnect();
    System.out.println("Session negotiation, Bluetooth fallback, Direct and disconnect checks passed");
  }
}
