package my.trans;

import java.io.*;
import java.util.function.BooleanSupplier;

// No radios, timers or UI. Test only the real Session state machine and Wire framing.
class Link {
  enum Mode { USB, WIRELESS, OFFLINE, BLUETOOTH }
  final Link main = this;
  boolean stopped, supportPanel;
  boolean canOpenPeer() { return supportPanel; }
  static boolean wifi = true;
  Runnable timer;
  long delay;
  String shown;
  int feedbacks;
  static Link prefs(Link link) { return link; }
  boolean getBoolean(String key, boolean fallback) { return wifi; }
  void postDelayed(Runnable action, long delay) { timer = action; this.delay = delay; }
  void removeCallbacks(Runnable action) { if (action == timer) timer = null; }
  void connected(Session session) {}
  void show(String message) { shown = message; }
  void feedback(String message) { shown = message; feedbacks++; }
}

class Fast {
  boolean ready;
  final ByteArrayOutputStream output = new ByteArrayOutputStream();
  final Wire stream = new Wire(null, output);
  byte[] offer(Link link, boolean usb) { ready = true; return new byte[39]; }
  byte[] offerV6(Link link) { ready = true; return new byte[51]; }
  static boolean peerReady() { return true; }
  byte[] offerPeer() { ready = true; return new byte[51]; }
  void close() { ready = false; }
}

class DirectGroup {
  static Fast selected;
  static boolean enabled = true;
  static boolean available(Link link) { return enabled && Link.wifi; }
  static boolean permitted(Link link) { return enabled; }
  static int failureCode(Exception e) { return 4; }
  DirectGroup(Link link) {}
  byte[] create(Link link, BooleanSupplier cancelled) throws IOException {
    if (cancelled.getAsBoolean()) throw new IOException();
    return new byte[] {'{', '}'};
  }
  Fast choose(int route) { return selected = new Fast(); }
  void close() {}
}
