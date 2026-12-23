package my.trans;

import android.Manifest;
import android.content.*;
import android.content.pm.PackageManager;
import android.net.*;
import android.net.wifi.WifiManager;
import android.net.wifi.p2p.*;
import android.os.*;
import android.util.Base64;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.UUID;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;
import org.json.JSONObject;

// Only the Bluetooth reader creates or removes a group. Callbacks run on the main looper.
final class DirectGroup implements AutoCloseable {
  private static final String OWNED = "temporaryGroup";
  private final SharedPreferences prefs;
  private final WifiP2pManager manager;
  private final WifiP2pManager.Channel channel;
  private Fast ipv4 = new Fast();
  private final Fast ipv6 = new Fast();
  private String name;
  private long deadline;
  private boolean creating;

  private static final int BUSY = 1, PERMISSION = 2, WIFI = 3, SYSTEM = 4, ADDRESS = 5;
  private static final int ACCEPTED = -1;

  private static final class Failure extends IOException {
    final int code;
    Failure(int code) { this.code = code; }
  }

  static int failureCode(Exception e) {
    if (e instanceof SecurityException) return PERMISSION;
    return e instanceof Failure ? ((Failure) e).code : SYSTEM;
  }

  static boolean permitted(Context context) {
    return Build.VERSION.SDK_INT >= 33
        && context.getPackageManager().hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT)
        && context.checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES)
            == PackageManager.PERMISSION_GRANTED;
  }

  static boolean available(Context context) {
    try {
      return permitted(context) && Link.prefs(context).getBoolean("fast", true)
          && context.getSystemService(WifiManager.class).isWifiEnabled();
    } catch (RuntimeException e) {
      return false;
    }
  }

  DirectGroup(Context context) throws IOException {
    if (!context.getPackageManager().hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT))
      throw new Failure(WIFI);
    if (!permitted(context)) throw new Failure(PERMISSION);
    prefs = Link.prefs(context);
    manager = context.getSystemService(WifiP2pManager.class);
    if (manager == null) throw new Failure(WIFI);
    channel = manager.initialize(context, Looper.getMainLooper(), null);
    if (channel == null) throw new IOException();
  }

  private <T> T await(CompletableFuture<T> result) throws Exception {
    long remaining = deadline - SystemClock.elapsedRealtime();
    if (remaining <= 0) throw new TimeoutException();
    return result.get(Math.min(remaining, 500), TimeUnit.MILLISECONDS);
  }

  private WifiP2pGroup group() throws Exception {
    CompletableFuture<WifiP2pGroup> result = new CompletableFuture<>();
    manager.requestGroupInfo(channel, result::complete);
    return await(result);
  }

  private WifiP2pInfo info() throws Exception {
    CompletableFuture<WifiP2pInfo> result = new CompletableFuture<>();
    manager.requestConnectionInfo(channel, result::complete);
    return await(result);
  }

  private int change(WifiP2pConfig config) throws Exception {
    CompletableFuture<Integer> result = new CompletableFuture<>();
    WifiP2pManager.ActionListener callback = new WifiP2pManager.ActionListener() {
      public void onSuccess() { result.complete(ACCEPTED); }
      public void onFailure(int reason) { result.complete(reason); }
    };
    if (config == null) manager.removeGroup(channel, callback);
    else manager.createGroup(channel, config, callback);
    return await(result);
  }

  // Neither the MyTrans prefix nor owner status alone gives permission to remove a group.
  private boolean ours(WifiP2pGroup g) {
    return name != null && g.isGroupOwner() && name.equals(g.getNetworkName())
        && name.equals(prefs.getString(OWNED, null));
  }

  private void ensureClear(BooleanSupplier cancelled) throws Exception {
    long retryAt = 0;
    int reason = SYSTEM;
    boolean empty = false;
    while (SystemClock.elapsedRealtime() < deadline && !cancelled.getAsBoolean()) {
      try {
        WifiP2pGroup g = group();
        if (g != null) {
          if (!ours(g)) throw new Failure(BUSY);
          creating = false;
          empty = false;
          if (SystemClock.elapsedRealtime() >= retryAt) {
            retryAt = SystemClock.elapsedRealtime() + 500;
            change(null);
          }
        } else if (!info().groupFormed) {
          // Cancellation can precede visibility of an accepted create request.
          // Keep its marker if no group appears before the cleanup deadline.
          if (!creating && (name == null || empty)) return;
          empty = true;
        } else empty = false;
        reason = BUSY;
      } catch (TimeoutException ignored) {
        // Check actual state again, including after a lost remove callback.
      }
      Thread.sleep(80);
    }
    throw new Failure(reason);
  }

  // Leave an existing Wi-Fi association alone. Prefer 5 GHz when not associated.
  private static boolean prefer5(Context context) {
    ConnectivityManager cm = context.getSystemService(ConnectivityManager.class);
    for (Network n : cm.getAllNetworks()) {
      NetworkCapabilities caps = cm.getNetworkCapabilities(n);
      if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return false;
    }
    return context.getSystemService(WifiManager.class).is5GHzBandSupported();
  }

  private static boolean assigned(String iface, InetAddress ip) {
    if (iface == null || !(ip instanceof Inet4Address)) return false;
    try {
      NetworkInterface nic = NetworkInterface.getByName(iface);
      return nic != null && java.util.Collections.list(nic.getInetAddresses()).contains(ip);
    } catch (SocketException ignored) {
      return false;
    }
  }

  byte[] create(Context context, BooleanSupplier cancelled) throws Exception {
    if (!available(context)) throw new Failure(permitted(context) ? WIFI : PERMISSION);
    long start = SystemClock.elapsedRealtime();
    name = prefs.getString(OWNED, null);
    deadline = start + 1600;
    ensureClear(cancelled);
    deadline = start + 6000; // Reserve about one second for close() on failure.
    String suffix = UUID.randomUUID().toString().substring(0, 8);
    String ssid = "DIRECT-" + suffix.substring(0, 2) + "-MyTrans-" + suffix;
    byte[] bytes = new byte[16];
    new SecureRandom().nextBytes(bytes);
    StringBuilder pass = new StringBuilder(32);
    for (byte b : bytes) pass.append(Integer.toHexString(256 + (b & 255)).substring(1));
    WifiP2pConfig.Builder builder = new WifiP2pConfig.Builder()
        .setNetworkName(ssid).setPassphrase(pass.toString()).enablePersistentMode(false);
    boolean prefer5 = prefer5(context);
    if (prefer5) builder.setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_5GHZ);
    // Remember only this app's ephemeral group name for recovery after process death.
    if (cancelled.getAsBoolean() || !prefs.edit().putString(OWNED, ssid).commit()) throw new IOException();
    name = ssid;
    long retryAt = 0;
    int tries = 0, binds = 0, reason = SYSTEM;
    while (SystemClock.elapsedRealtime() < deadline && !cancelled.getAsBoolean()) {
      try {
        WifiP2pGroup g = group();
        if (g != null) {
          if (!ours(g)) throw new Failure(BUSY);
          creating = false;
          reason = ADDRESS;
          WifiP2pInfo state = info();
          if (state.groupFormed && state.isGroupOwner && assigned(g.getInterface(), state.groupOwnerAddress)) {
            byte[] v4 = ipv4.offer(state.groupOwnerAddress);
            if (v4.length == 39) return credentials(g.getInterface(), pass.toString(), v4, cancelled);
            if (++binds >= 4) throw new Failure(ADDRESS);
            ipv4.close();
            ipv4 = new Fast(); // A failed bind permanently closes this Fast instance.
          }
        } else if (SystemClock.elapsedRealtime() >= retryAt && tries < 3 && !info().groupFormed) {
          if (cancelled.getAsBoolean()) throw new IOException();
          // A lost callback is ambiguous. Poll for our exact group before resubmitting.
          retryAt = SystemClock.elapsedRealtime() + 1200;
          if (++tries > 1) builder.setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_AUTO);
          reason = SYSTEM;
          creating = true;
          int result = change(builder.build());
          if (result == ACCEPTED) retryAt = Long.MAX_VALUE;
          else {
            creating = false;
            if (result == WifiP2pManager.P2P_UNSUPPORTED && (!prefer5 || tries > 1))
              throw new Failure(WIFI);
            if (result == WifiP2pManager.BUSY) reason = BUSY;
            if (tries == 3) throw new Failure(reason);
            retryAt = SystemClock.elapsedRealtime() + 220L * tries;
          }
        }
      } catch (TimeoutException ignored) {
        // A missing callback consumes only its slice of the common deadline.
      }
      Thread.sleep(70);
    }
    if (!available(context)) throw new Failure(permitted(context) ? WIFI : PERMISSION);
    throw new Failure(reason);
  }

  private byte[] credentials(String iface, String pass, byte[] v4, BooleanSupplier cancelled)
      throws Exception {
    Inet6Address address = Fast.localV6(iface);
    long until = Math.min(deadline, SystemClock.elapsedRealtime() + 1200);
    while (address == null && SystemClock.elapsedRealtime() < until) {
      if (cancelled.getAsBoolean()) throw new IOException();
      Thread.sleep(100);
      address = Fast.localV6(iface);
    }
    byte[] v6 = ipv6.offer(address);
    return new JSONObject().put("ssid", name).put("pass", pass)
        .put("offer", Base64.encodeToString(v4, Base64.NO_WRAP))
        .put("v6", v6.length == 51 ? Base64.encodeToString(v6, Base64.NO_WRAP) : "")
        .toString().getBytes(StandardCharsets.UTF_8);
  }

  Fast choose(int route) throws IOException {
    Fast chosen = route == 1 ? ipv4 : ipv6;
    if ((route != 1 && route != 2) || !chosen.ready) throw new IOException();
    (route == 1 ? ipv6 : ipv4).close();
    return chosen;
  }

  static void recover(Context context) {
    String old = Link.prefs(context).getString(OWNED, null);
    if (old == null || !permitted(context)) return;
    try (DirectGroup stale = new DirectGroup(context)) {
      stale.name = old;
    } catch (Exception ignored) {
      // Keep the marker for the next start.
    }
  }

  public void close() {
    ipv4.close();
    ipv6.close();
    try {
      if (name == null) return;
      deadline = SystemClock.elapsedRealtime() + 1000;
      ensureClear(() -> false);
      if (name.equals(prefs.getString(OWNED, null))) prefs.edit().remove(OWNED).apply();
    } catch (Exception ignored) {
      // A failed removal is retried on next service start, only for this exact name.
    } finally {
      try { channel.close(); } catch (RuntimeException ignored) {}
    }
  }
}
