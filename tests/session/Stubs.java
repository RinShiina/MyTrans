package my.trans;

import java.io.*;
import java.util.function.BooleanSupplier;

// No radios, timers or UI. Test only the real Session state machine and Wire framing.
class Link {
  enum Mode { USB, WIRELESS, OFFLINE, BLUETOOTH }
  final Link main = this;
  boolean stopped;
  static Link prefs(Link link) { return link; }
  boolean getBoolean(String key, boolean fallback) { return fallback; }
  void postDelayed(Runnable action, long delay) {}
  void removeCallbacks(Runnable action) {}
  void connected(Session session) {}
  void show(String message) {}
  void feedback(String message) {}
}

class Fast {
  boolean ready;
  final ByteArrayOutputStream output = new ByteArrayOutputStream();
  final Wire stream = new Wire(null, output);
  byte[] offer(Link link, boolean usb) { ready = true; return new byte[39]; }
  byte[] offerV6(Link link) { ready = true; return new byte[51]; }
  void close() { ready = false; }
}

class DirectGroup {
  static Fast selected;
  static boolean enabled = true;
  static boolean available(Link link) { return enabled; }
  DirectGroup(Link link) {}
  byte[] create(Link link, BooleanSupplier cancelled) throws IOException {
    if (cancelled.getAsBoolean()) throw new IOException();
    return new byte[] {1};
  }
  Fast choose(int route) { return selected = new Fast(); }
  void close() {}
}
