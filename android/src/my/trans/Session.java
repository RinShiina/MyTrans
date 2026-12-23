package my.trans;

import android.bluetooth.BluetoothSocket;
import android.os.SystemClock;
import android.util.Log;
import java.io.*;
import java.util.Arrays;
import java.util.concurrent.*;

// Each connection has one reader. Only a completed Bluetooth negotiation can switch
// that reader to an authenticated socket. The sender waits for the reader's decision.
final class Session implements AutoCloseable {
  static final int BEGIN = 10, REQUEST = 11, OFFER = 12, SELECT = 13, FINISH = 14;
  static final int NORMAL = -1, IF_IDLE = 0, ALLOW_SWITCH = 1, KEEP_WIFI = 2;
  private final Link service;
  private final BluetoothSocket socket;
  private final Wire bt;
  // HELLO indexes: 0 Bluetooth, 1 USB, 2 LAN v4, 3 LAN v6, 4 nearby v6.
  private final Fast[] paths = {null, new Fast(), new Fast(), new Fast(), new Fast()};
  volatile boolean probing, waitingForPanel, panelSupported, accelerated;
  private volatile Fast chosen;
  private DirectGroup group;
  private volatile CompletableFuture<Wire> waiting;
  private volatile CompletableFuture<Void> ack;
  private boolean upgraded, delta;
  private volatile boolean closing;
  private Runnable timeout;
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
  boolean extended, idleMac;
  volatile boolean peerActive, directCapable;
  volatile int accelerationCode = -1;
  volatile String accelerationError = "";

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

  private synchronized void clearTimeout() {
    if (timeout != null) service.main.removeCallbacks(timeout);
    timeout = null;
  }

  private synchronized void arm(int seconds) {
    clearTimeout();
    timeout = new Runnable() {
      public void run() {
        synchronized (Session.this) {
          if (timeout != this || closing) return;
          closing = true;
          timeout = null;
        }
        Log.i("MyTrans", "Connection timeout");
        disconnect();
      }
    };
    service.main.postDelayed(timeout, seconds * 1000L);
  }

  private byte[] offers(boolean usb, boolean wifi) throws IOException {
    directCapable = DirectGroup.available(service);
    ByteArrayOutputStream result = new ByteArrayOutputStream();
    result.write(1);
    result.write(2);
    panelSupported = extended && service.canOpenPeer();
    result.write((delta ? 1 : 0) | (directCapable ? 2 : 0) | (extended ? 4 : 0)
        | (panelSupported ? 8 : 0));
    for (int i = 1; i <= (extended ? 4 : 3); i++) {
      byte[] endpoint = {1};
      if (i == 1 && usb) endpoint = paths[i].offer(service, true);
      if (i == 2 && wifi) endpoint = paths[i].offer(service, false);
      if (i == 3 && wifi) endpoint = paths[i].offerV6(service);
      if (i == 4 && wifi) endpoint = paths[i].offerPeer();
      result.write(endpoint.length);
      result.write(endpoint);
    }
    return result.toByteArray();
  }

  private void closeExcept(Fast selected) {
    for (int i = 1; i < paths.length; i++) if (paths[i] != selected) paths[i].close();
  }

  private void selectPath(int route) throws IOException {
    if (route >= paths.length || (route != 0 && !paths[route].ready)) throw new IOException();
    closeExcept(paths[route]);
    install(paths[route]);
  }

  void negotiate() throws IOException {
    arm(18);
    int request = hello();
    delta = (request & Wire.CAP_DELTA) != 0;
    upgraded = (request & 0x20) != 0;
    extended = upgraded && (request & 0x80) != 0;
    idleMac = upgraded && (request & 0x10) != 0;
    int channel = request & (upgraded ? 0x0f : ~Wire.CAP_DELTA);
    boolean usb = channel == 2;
    boolean wifi = (channel == 1 || (upgraded && usb)) && Link.prefs(service).getBoolean("fast", true);
    byte[] none = {1};
    int route;
    if (upgraded) {
      bt.frame(Wire.HELLO, offers(usb, wifi));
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
    selectPath(route);
    clearTimeout();
  }

  private void install(Fast fast) throws IOException {
    if (closing || service.stopped) throw new IOException();
    Wire data = fast == null ? bt : fast.stream;
    data.deltaEnabled = delta;
    data.largeEnabled = upgraded;
    chosen = fast;
    peerActive = fast == paths[4];
    if (peerActive) Log.i("MyTrans", "Peer wireless selected");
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
    setError(-1, "");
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
    if (temporary && (probing || outgoing || wire == bt && group != null)) throw new IOException();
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
      queued = false;
      setError(-1, "");
      if (choice == NORMAL || wire != bt
          || (!extended && (receiving || !directCapable || !DirectGroup.available(service)))) {
        sending = true;
        return wire;
      }
      if (receiving) {
        setError(1, "正在接收，请稍后重试");
        service.show(accelerationError);
        return null;
      }
      sending = temporary = true;
      waiting = decision = new CompletableFuture<>();
      arm(40);
    }
    service.show("正在请求无线加速");
    bt.frame(REQUEST, new byte[] {(byte) choice});
    // Each BEGIN resets the phase timer. A delayed reply must not shorten setup.
    return decision.get();
  }

  void finishSend() throws IOException {
    if (temporary && wire != bt) {
      finished = true; // Every file has already been acknowledged.
      wire.frame(FINISH, new byte[0]);
      if (!closing) arm(3);
    }
    sending = false;
  }

  private void setError(int code, String message) {
    accelerationError = message;
    accelerationCode = code;
  }

  private static String failure(int reason) {
    switch (reason) {
      case 1: return "无线连接正忙，请稍后重试";
      case 2: return "请允许附近设备权限";
      case 3: return "请开启手机 Wi-Fi";
      case 4: return "临时连接未建立，可重试或改用蓝牙";
      case 5: return "临时网络地址未就绪，请重试";
      case 6: return "需要选择传输方式";
      case 7: return "当前仅可用蓝牙";
      case 8: return "快速分享链路未就绪，请检查是否已开启与 Apple 设备共享";
      default: return "加速未成功，可重试或改用蓝牙";
    }
  }

  private void stopProbe() {
    if (probing) closeExcept(null);
    probing = false;
  }

  private void fallback(int reason) {
    clearTimeout();
    stopProbe();
    if (group != null) group.close();
    group = null;
    CompletableFuture<Wire> future = waiting;
    waiting = null;
    if (closing || service.stopped) {
      if (future != null) future.completeExceptionally(new IOException());
      return;
    }
    if (extended) {
      boolean prompt = reason == 6 || reason == 7;
      if (prompt && future == null) setError(-1, "");
      else setError(reason, failure(reason));
      if (future != null) sending = false;
      temporary = false;
      if (prompt || future == null) service.show(accelerationError.isEmpty() ? "已连接" : accelerationError);
      else service.feedback(accelerationError);
      if (future != null) future.complete(null);
      return;
    }
    temporary = false;
    if (future == null) service.show("加速未成功，仍用蓝牙");
    else {
      service.feedback("加速未成功，继续用蓝牙发送");
      future.complete(bt);
    }
  }

  private void refuse(int reason, boolean endAttempt) throws IOException {
    Log.i("MyTrans", "Wireless acceleration unavailable, reason=" + reason);
    bt.frame(OFFER, extended ? new byte[] {(byte) reason} : new byte[0]);
    if (endAttempt) fallback(reason);
  }

  private void selected(int value) throws Exception {
    if (value == 0 || (probing && (value == 6 || value == 7 || value == 8))) {
      if (temporary) fallback(value);
      return;
    }
    clearTimeout();
    if (probing) {
      if (value < 3 || value > 5) throw new IOException();
      selectPath(value - 1);
      probing = temporary = false;
      Log.i("MyTrans", "Persistent wireless selected");
    } else {
      if (group == null) throw new IOException();
      outgoing = waiting != null;
      receivedFile = false;
      install(group.choose(value));
      touch();
      service.main.postDelayed(watchdog, 300000);
      Log.i("MyTrans", "Temporary wireless selected");
    }
    accelerated = true;
    service.connected(this);
    if (waiting != null) waiting.complete(wire);
    waiting = null;
  }

  void control(int type, byte[] data) throws Exception {
    if (!upgraded || wire != bt || data.length != 1) throw new IOException();
    int value = data[0] & 255;
    if (type == SELECT) {
      selected(value);
      return;
    }
    if (type != BEGIN || value > (panelSupported ? 3 : extended ? 2 : 1)) throw new IOException();
    if (value == 0) {
      if (temporary) fallback(0);
      return;
    }
    if (group != null && value == 2) {
      // macOS auto-joined during setup. Release the obsolete group before
      // advertising fresh LAN endpoints, keeping the pending batch reserved.
      group.close();
      group = null;
    }
    if (group != null || (probing && value != 1)) throw new IOException();
    boolean allow, pending;
    synchronized (this) {
      pending = waiting != null;
      allow = !closing && !queued && !receiving && (!sending || pending);
      if (allow) {
        arm(33);
        setError(-1, "");
        temporary = true;
      }
    }
    if (!allow) {
      // A concurrent local enqueue/send owns its state and must keep running.
      refuse(1, pending || probing);
      return;
    }
    if (value == 2 || value == 3) {
      probing = true;
      if (value == 3 && !Fast.peerReady()) {
        // Only a user gesture can open the system panel. Never pass the file to it.
        waitingForPanel = true;
        service.show(sending ? "请保持快速分享打开，无需选择设备" : "点按开启保网加速，无需选择设备");
        long until = SystemClock.elapsedRealtime() + (sending ? 6000 : 15000);
        try {
          while (!Fast.peerReady() && SystemClock.elapsedRealtime() < until) {
            if (closing || service.stopped) throw new IOException();
            Thread.sleep(150);
          }
        } finally {
          waitingForPanel = false;
        }
      }
      service.show("正在查找无线连接");
      Log.i("MyTrans", "Wireless probe started");
      // The handshake closed its unused sockets. Never reuse a listener or key.
      for (int i = 2; i <= 4; i++) paths[i] = new Fast();
      bt.frame(OFFER, offers(false, Link.prefs(service).getBoolean("fast", true)));
      return;
    }

    // Mac may proceed directly from a failed probe to a temporary network.
    stopProbe();
    if (!directCapable || !DirectGroup.available(service)) {
      refuse(DirectGroup.permitted(service) ? 3 : 2, true);
      return;
    }
    service.show("正在建立临时无线连接");
    Log.i("MyTrans", "Temporary wireless setup started");
    byte[] credentials;
    try {
      group = new DirectGroup(service);
      credentials = group.create(service, () -> closing || service.stopped);
    } catch (Exception e) {
      refuse(DirectGroup.failureCode(e), true);
      return;
    }
    if (closing || service.stopped) throw new IOException();
    bt.frame(OFFER, credentials);
  }

  void disconnect() {
    closing = true;
    CompletableFuture<Wire> pending = waiting;
    if (pending != null) pending.completeExceptionally(new IOException());
    try { socket.close(); } catch (IOException ignored) {}
    Fast fast = chosen;
    if (fast != null) fast.close();
  }

  public void close() {
    disconnect();
    clearTimeout();
    service.main.removeCallbacks(watchdog);
    if (wire != null) wire.disconnected();
    CompletableFuture<Void> next = ack;
    if (next != null) next.completeExceptionally(new IOException());
    closeExcept(null);
    if (group != null) group.close();
  }
}
