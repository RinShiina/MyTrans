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
  private final Fast ipv4 = new Fast(), ipv6 = new Fast();
  private String name;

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
    prefs = Link.prefs(context);
    manager = context.getSystemService(WifiP2pManager.class);
    channel = manager.initialize(context, Looper.getMainLooper(), null);
    if (channel == null) throw new IOException();
  }

  private WifiP2pGroup group() throws Exception {
    CompletableFuture<WifiP2pGroup> result = new CompletableFuture<>();
    manager.requestGroupInfo(channel, result::complete);
    return result.get(1, TimeUnit.SECONDS);
  }

  private WifiP2pInfo info() throws Exception {
    CompletableFuture<WifiP2pInfo> result = new CompletableFuture<>();
    manager.requestConnectionInfo(channel, result::complete);
    return result.get(1, TimeUnit.SECONDS);
  }

  private boolean change(WifiP2pConfig config) throws Exception {
    CompletableFuture<Boolean> result = new CompletableFuture<>();
    WifiP2pManager.ActionListener callback = new WifiP2pManager.ActionListener() {
      public void onSuccess() { result.complete(true); }
      public void onFailure(int reason) { result.complete(false); }
    };
    if (config == null) manager.removeGroup(channel, callback);
    else manager.createGroup(channel, config, callback);
    return result.get(3, TimeUnit.SECONDS);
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

  byte[] create(Context context, BooleanSupplier cancelled) throws Exception {
    if (group() != null || info().groupFormed || cancelled.getAsBoolean()) throw new IOException();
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
    if (!change(builder.build())) {
      if (!prefer5 || group() != null || info().groupFormed || cancelled.getAsBoolean()
          || !change(builder.setGroupOperatingBand(WifiP2pConfig.GROUP_OWNER_BAND_AUTO).build()))
        throw new IOException();
    }
    long deadline = SystemClock.elapsedRealtime() + 5000;
    do {
      if (cancelled.getAsBoolean()) throw new IOException();
      WifiP2pGroup g = group();
      if (g != null && g.isGroupOwner() && name.equals(g.getNetworkName())) {
        WifiP2pInfo state = info();
        if (state.groupFormed && state.isGroupOwner && state.groupOwnerAddress instanceof Inet4Address) {
          byte[] v4 = ipv4.offer(state.groupOwnerAddress);
          if (v4.length != 39) throw new IOException();
          Inet6Address address = Fast.localV6(g.getInterface());
          for (int n = 0; address == null && n < 12; n++) {
            if (cancelled.getAsBoolean()) throw new IOException();
            Thread.sleep(100);
            address = Fast.localV6(g.getInterface());
          }
          byte[] v6 = ipv6.offer(address);
          return new JSONObject().put("ssid", name).put("pass", pass.toString())
              .put("offer", Base64.encodeToString(v4, Base64.NO_WRAP))
              .put("v6", v6.length == 51 ? Base64.encodeToString(v6, Base64.NO_WRAP) : "")
              .toString().getBytes(StandardCharsets.UTF_8);
        }
      }
      Thread.sleep(60);
    } while (SystemClock.elapsedRealtime() < deadline);
    throw new IOException();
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
      boolean requested = false;
      for (int i = 0; i < 12; i++) {
        WifiP2pGroup g = group();
        if (g == null && !info().groupFormed) {
          if (requested || i >= 2) {
            if (name.equals(prefs.getString(OWNED, null))) prefs.edit().remove(OWNED).apply();
            return;
          }
        } else if (g != null) {
          if (!g.isGroupOwner() || !name.equals(g.getNetworkName())) return;
          if (!requested || i == 6) requested = change(null);
        }
        Thread.sleep(100);
      }
    } catch (Exception ignored) {
      // A failed removal is retried on next service start, only for this exact name.
    } finally {
      try { channel.close(); } catch (RuntimeException ignored) {}
    }
  }
}
