package my.trans;

import android.bluetooth.BluetoothSocket;
import android.os.SystemClock;
import java.io.*;
import java.util.Arrays;
import java.util.concurrent.*;

// Each connection has one reader. Only a completed Bluetooth negotiation can switch
// that reader to an authenticated socket. The sender waits for the reader's decision.
final class Session implements AutoCloseable {
  static final int BEGIN = 10, REQUEST = 11, OFFER = 12, SELECT = 13, FINISH = 14;
  static final int NORMAL = -1, IF_IDLE = 0, ALLOW_SWITCH = 1;
  private final Link service;
  private final BluetoothSocket socket;
  private final Wire bt;
  private final Fast[] paths = {null, new Fast(), new Fast(), new Fast()};
  private volatile Fast chosen;
  private DirectGroup group;
  private volatile CompletableFuture<Wire> waiting;
  private volatile CompletableFuture<Void> ack;
  private boolean upgraded, delta;
  private volatile boolean closing;
  private final Runnable timeout = this::disconnect;
  private volatile long activity;
  private final Runnable watchdog = new Runnable() {
    public void run() {
      if (closing) return;
      long remaining = activity + 300000 - SystemClock.elapsedRealtime();
      if (remaining > 0) service.main.postDelayed(this, remaining);
      else disconnect();
    }
  };
  final String id = java.util.UUID.randomUUID().toString();
  volatile Wire wire;
  volatile boolean temporary, sending, receiving, queued, cancelled, finished;
  private boolean outgoing, receivedFile;
  boolean directCapable, idleMac;

  Session(Link service, BluetoothSocket socket) throws IOException {
    this.service = service;
    this.socket = socket;
    bt = new Wire(socket.getInputStream(), socket.getOutputStream());
  }

  private int hello() throws IOException {
    byte[] reply = bt.read();
    if (bt.type != Wire.HELLO || reply.length != 2 || reply[0] != 1) throw new IOException();
    return reply[1] & 255;
  }

  void negotiate() throws IOException {
    service.main.postDelayed(timeout, 18000);
    int request = hello();
    delta = (request & Wire.CAP_DELTA) != 0;
    upgraded = (request & 0x20) != 0;
    idleMac = upgraded && (request & 0x10) != 0;
    int channel = request & (upgraded ? 0x0f : ~Wire.CAP_DELTA);
    boolean usb = channel == 2;
    boolean wifi = (channel == 1 || (upgraded && usb)) && Link.prefs(service).getBoolean("fast", true);
    byte[] none = {1};
    int route;
    if (upgraded) {
      directCapable = DirectGroup.available(service);
      ByteArrayOutputStream offers = new ByteArrayOutputStream();
      offers.write(1);
      offers.write(2);
      offers.write((delta ? 1 : 0) | (directCapable ? 2 : 0));
      for (byte[] path : new byte[][] {
          usb ? paths[1].offer(service, true) : none,
          wifi ? paths[2].offer(service, false) : none,
          wifi ? paths[3].offerV6(service) : none}) {
        offers.write(path.length);
        offers.write(path);
      }
      bt.frame(Wire.HELLO, offers.toByteArray());
      route = hello();
    } else {
      int index = usb ? 1 : 2;
      byte[] offer = usb || wifi ? paths[index].offer(service, usb) : none;
      if (delta) {
        offer = Arrays.copyOf(offer, offer.length + 1);
        offer[offer.length - 1] = 1;
      }
      bt.frame(Wire.HELLO, offer);
      int selection = hello();
      if (selection > 1) throw new IOException();
      route = selection == 1 ? index : 0;
    }
    if (route >= paths.length || (route != 0 && !paths[route].ready)) throw new IOException();
    for (int i = 1; i < paths.length; i++) if (route != i) paths[i].close();
    install(paths[route]);
    service.main.removeCallbacks(timeout);
  }

  private void install(Fast fast) throws IOException {
    if (closing || service.stopped) throw new IOException();
    Wire data = fast == null ? bt : fast.stream;
    data.deltaEnabled = delta;
    data.largeEnabled = upgraded;
    chosen = fast;
    wire = data;
    if (fast == null) return;
    // Once accelerated, RFCOMM is exclusively a lifetime signal, including cancellation.
    new Thread(() -> {
      try {
        bt.in.read();
      } catch (IOException ignored) {
      } finally {
        disconnect();
      }
    }, "Bluetooth monitor").start();
  }

  Link.Mode mode() {
    return closing || wire == null ? Link.Mode.OFFLINE : wire == bt ? Link.Mode.BLUETOOTH
        : chosen == paths[1] ? Link.Mode.USB : Link.Mode.WIRELESS;
  }

  synchronized boolean busy() { return queued || sending || receiving || temporary; }

  boolean isClosing() { return closing; }

  void refreshCapability() {
    if (upgraded && wire == bt && !directCapable && !busy() && DirectGroup.available(service))
      disconnect();
  }

  synchronized boolean reserve() {
    if (closing || temporary || sending || queued) return false;
    queued = true;
    return true;
  }

  void touch() { activity = SystemClock.elapsedRealtime(); }

  CompletableFuture<Void> expectAck() throws IOException {
    CompletableFuture<Void> next = new CompletableFuture<>();
    ack = next;
    if (closing) throw new IOException();
    touch();
    return next;
  }

  void confirm(byte[] data) throws IOException {
    CompletableFuture<Void> next = ack;
    if (data.length != 0 || next == null || !next.complete(null)) throw new IOException();
  }

  synchronized void beginReceive() throws IOException {
    if (temporary && (outgoing || wire == bt && group != null)) throw new IOException();
    receiving = true;
  }

  void endReceive() {
    receivedFile = true;
    receiving = false;
  }

  void receivedFinish(byte[] data) throws IOException {
    if (!temporary || outgoing || wire == bt || receiving || !receivedFile || data.length != 0)
      throw new IOException();
    finished = true;
  }

  Wire beginSend(int choice) throws Exception {
    CompletableFuture<Wire> decision;
    synchronized (this) {
      if (closing || temporary || sending) throw new IOException();
      sending = true;
      queued = false;
      if (choice == NORMAL || wire != bt || receiving || !directCapable
          || !DirectGroup.available(service)) return wire;
      temporary = true;
      waiting = decision = new CompletableFuture<>();
    }
    service.show("正在请求无线加速");
    bt.frame(REQUEST, new byte[] {(byte) choice});
    return decision.get(30, TimeUnit.SECONDS);
  }

  void finishSend() throws IOException {
    if (temporary && wire != bt) {
      finished = true; // Every file has already been acknowledged.
      wire.frame(FINISH, new byte[0]);
      if (!closing) service.main.postDelayed(timeout, 2500);
    }
    sending = false;
  }

  private void fallback() {
    service.main.removeCallbacks(timeout);
    if (group != null) group.close();
    group = null;
    CompletableFuture<Wire> future = waiting;
    waiting = null;
    if (closing || service.stopped) {
      if (future != null) future.completeExceptionally(new IOException());
      return;
    }
    temporary = false;
    if (future == null) service.show("加速未成功，仍用蓝牙");
    else {
      service.feedback("加速未成功，继续用蓝牙发送");
      future.complete(bt);
    }
  }

  // Called only between files, never after the data stream has switched to TCP.
  void control(int type, byte[] data) throws Exception {
    if (!upgraded || wire != bt || data.length != 1) throw new IOException();
    int value = data[0] & 255;
    if (type == SELECT) {
      if (group == null) {
        if (value == 0) return;
        throw new IOException();
      }
      if (value == 0) { fallback(); return; }
      Fast route = group.choose(value);
      outgoing = waiting != null;
      receivedFile = false;
      install(route);
      service.main.removeCallbacks(timeout);
      // A sender may not read any data until the very last ACK. Measure progress
      // in either direction and allow disk work when reusing large files.
      touch();
      service.main.postDelayed(watchdog, 300000);
      service.connected(this);
      if (waiting != null) waiting.complete(wire);
      waiting = null;
      return;
    }
    if (value > 1 || group != null) throw new IOException();
    if (value == 0) {
      if (waiting != null) fallback();
      return;
    }
    boolean allow;
    synchronized (this) {
      allow = directCapable && !closing && !queued && !receiving && (!sending || waiting != null)
          && DirectGroup.available(service);
      if (allow) temporary = true;
    }
    if (!allow) {
      bt.frame(OFFER, new byte[0]);
      if (waiting != null) fallback();
      return;
    }
    service.show("正在建立临时无线连接");
    service.main.postDelayed(timeout, 24000);
    byte[] credentials;
    try {
      group = new DirectGroup(service);
      credentials = group.create(service, () -> closing || service.stopped);
    } catch (Exception e) {
      bt.frame(OFFER, new byte[0]);
      fallback();
      return;
    }
    if (closing || service.stopped) throw new IOException();
    bt.frame(OFFER, credentials);
  }

  void disconnect() {
    closing = true;
    try { socket.close(); } catch (IOException ignored) {}
    Fast fast = chosen;
    if (fast != null) fast.close();
  }

  public void close() {
    disconnect();
    service.main.removeCallbacks(timeout);
    service.main.removeCallbacks(watchdog);
    if (wire != null) wire.disconnected();
    CompletableFuture<Void> next = ack;
    if (next != null) next.completeExceptionally(new IOException());
    if (waiting != null) waiting.completeExceptionally(new IOException());
    for (int i = 1; i < paths.length; i++) paths[i].close();
    if (group != null) group.close();
  }
}
