package my.trans.direct;

import android.app.Instrumentation;
import android.bluetooth.*;
import android.net.wifi.p2p.*;
import android.net.wifi.ScanResult;
import android.net.wifi.WifiAvailableChannel;
import android.net.wifi.WifiManager;
import android.os.*;
import android.util.Base64;
import java.io.IOException;
import java.net.*;
import android.net.*;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.*;
import org.json.JSONObject;

// Standalone lab. Only the bonded Mac receives the one-use credentials over RFCOMM.
public class Runner extends Instrumentation {
  static final UUID LAB_ID = UUID.fromString("60737216-ab7c-4375-9da8-39a087078149");
  final Bundle report = new Bundle();
  Bundle args;
  WifiP2pManager manager;
  WifiP2pManager.Channel channel;
  String stage = "start";
  volatile String data = "not connected";

  public void onCreate(Bundle params) {
    super.onCreate(params);
    args = params;
    start();
  }

  static String hex(byte[] bytes) {
    StringBuilder s = new StringBuilder();
    for (byte x : bytes) s.append(String.format(Locale.ROOT, "%02x", x));
    return s.toString();
  }

  private boolean matches(BluetoothDevice device) throws Exception {
    if (device.getBondState() != BluetoothDevice.BOND_BONDED) return false;
    String address = device.getAddress().replace(":", "").toLowerCase(Locale.ROOT);
    String id = hex(MessageDigest.getInstance("SHA-256").digest(
        address.getBytes(StandardCharsets.US_ASCII)));
    return id.equals(args.getString("peer"));
  }

  private BluetoothSocket dialMac(BluetoothAdapter adapter) throws Exception {
    stage = "dial paired Mac";
    for (BluetoothDevice device : adapter.getBondedDevices()) {
      if (!matches(device)) continue;
      // A transient connect error must not burn the entire listener window.
      Handler timer = new Handler(Looper.getMainLooper());
      for (int attempt = 1; attempt <= 3; attempt++) {
        report.putInt("dialAttempts", attempt);
        BluetoothSocket link = device.createRfcommSocketToServiceRecord(LAB_ID);
        Runnable timeout = () -> {
          try { link.close(); } catch (IOException ignored) {}
        };
        timer.postDelayed(timeout, 3500);
        try {
          link.connect();
          return link;
        } catch (IOException e) {
          link.close();
          if (attempt == 3) throw e;
        } finally {
          timer.removeCallbacks(timeout);
        }
        Thread.sleep(400L * attempt);
      }
    }
    throw new IOException();
  }

  public void onStart() {
    int code = 1;
    try {
      stage = "listen";
      BluetoothAdapter adapter = getTargetContext().getSystemService(BluetoothManager.class).getAdapter();
      boolean dial = "phone".equals(args.getString("initiator"));
      try (BluetoothServerSocket server = dial ? null :
              adapter.listenUsingRfcommWithServiceRecord("MyTrans Direct Lab", LAB_ID);
          BluetoothSocket socket = dial ? dialMac(adapter) : server.accept(30000)) {
        stage = "peer";
        if (!matches(socket.getRemoteDevice())) throw new IOException();
        Handler timer = new Handler(Looper.getMainLooper());
        Runnable timeout = () -> {
          try {
            socket.close();
          } catch (IOException ignored) {
          }
        };
        timer.postDelayed(timeout, 25000);
        try {
          stage = "hello";
          Wire control = new Wire(socket.getInputStream(), socket.getOutputStream());
          expect(control, Wire.HELLO, 1, 0);
          control.frame(Wire.HELLO, new byte[] {1});
          expect(control, Wire.HELLO, 1, 0);
          byte[] request = control.read();
          if (control.type == 18) {
            stage = "reverse Wi-Fi";
            try (Fast link = new Fast()) {
              Reverse.connect(getTargetContext(), request, link);
              serve(control, link);
            }
            report.putBoolean("removed", true);
            code = 0;
          } else if (request.length > 8 || (control.type != 12 && request.length != 0)) {
            throw new IOException();
          } else if (control.type == 21) {
            stage = "available links";
            try (Fast v4 = new Fast(); Fast v6 = new Fast(); Fast peer = new Fast()) {
              byte[][] offers = {
                v4.offer(getTargetContext(), false), existingV6(v6),
                localV6(peer, args.getString("peerInterface"))
              };
              java.io.ByteArrayOutputStream packet = new java.io.ByteArrayOutputStream();
              for (byte[] entry : offers) {
                packet.write(entry.length);
                packet.write(entry);
              }
              control.frame(21, packet.toByteArray());
              serve(control, v4, v6, peer);
            }
            report.putBoolean("removed", true);
            code = 0;
          } else if (control.type == 16) {
            stage = "keep network";
            try (Fast v4 = new Fast(); Fast v6 = new Fast()) {
              byte[] a = v4.offer(getTargetContext(), false);
              byte[] b = existingV6(v6);
              byte[] both = new byte[1 + a.length + b.length];
              both[0] = (byte) a.length;
              System.arraycopy(a, 0, both, 1, a.length);
              System.arraycopy(b, 0, both, 1 + a.length, b.length);
              control.frame(16, both);
              serve(control, v4, v6);
            }
            report.putBoolean("removed", true);
            code = 0;
          } else if (control.type == 19) {
            stage = "Wi-Fi policy";
            try (PeerExperiment experiment = new PeerExperiment(getTargetContext(), report);
                Fast link = new Fast()) {
              String policy = args.getString("policy", "observe");
              android.app.Activity visible = null;
              if ("scan-visible".equals(policy)) {
                visible = startActivitySync(new android.content.Intent(getTargetContext(), ScanPermission.class)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("observeOnly", true));
                report.putBoolean("visible", visible.hasWindowFocus());
              }
              try {
                experiment.start(getTargetContext(), visible == null ? policy : "scan");
                stage = "peer interface";
                control.frame(20, new byte[0]);
                byte[] offer = peerOffer(link, args.getString("peerInterface"));
                control.frame(14, offer);
                serve(control, link);
              } finally {
                if (visible != null) runOnMainSync(visible::finish);
              }
            }
            report.putBoolean("removed", true);
            code = 0;
          } else if (control.type == 13 || control.type == 14) {
            stage = "existing Wi-Fi";
            try (Fast link = new Fast()) {
              byte[] offer = control.type == 14 ? existingV6(link) : link.offer(getTargetContext(), false);
              control.frame(control.type, offer);
              serve(control, link);
            }
            report.putBoolean("removed", true);
            code = 0;
          } else if (control.type == 12) {
            stage = "initialize";
            manager = getTargetContext().getSystemService(WifiP2pManager.class);
            channel = manager.initialize(getTargetContext(), Looper.getMainLooper(), null);
            try (WifiP2pManager.Channel owned = channel;
                 PeerExperiment monitor = new PeerExperiment(getTargetContext(), report)) {
              if (owned == null) throw new IOException();
              monitor.start(getTargetContext(), "group");
              runGroup(control, request);
            }
            code = 0;
          } else throw new IOException();
        } finally {
          timer.removeCallbacks(timeout);
        }
      }
    } catch (Exception e) {
      report.putString("error", stage + " " + e.getClass().getSimpleName());
    }
    report.putString("data", data);
    finish(code, report);
  }

  static void expect(Wire wire, int type, int... payload) throws Exception {
    byte[] b = wire.read();
    if (wire.type != type || b.length != payload.length) throw new IOException();
    for (int i = 0; i < b.length; i++) if (b[i] != payload[i]) throw new IOException();
  }

  WifiP2pGroup group() throws Exception {
    CompletableFuture<WifiP2pGroup> f = new CompletableFuture<>();
    manager.requestGroupInfo(channel, f::complete);
    return f.get(2, TimeUnit.SECONDS);
  }

  WifiP2pInfo info() throws Exception {
    CompletableFuture<WifiP2pInfo> f = new CompletableFuture<>();
    manager.requestConnectionInfo(channel, f::complete);
    return f.get(2, TimeUnit.SECONDS);
  }

  void change(WifiP2pConfig config) throws Exception {
    CompletableFuture<Integer> f = new CompletableFuture<>();
    WifiP2pManager.ActionListener listener = new WifiP2pManager.ActionListener() {
      public void onSuccess() { f.complete(-1); }
      public void onFailure(int reason) { f.complete(reason); }
    };
    if (config == null) manager.removeGroup(channel, listener);
    else manager.createGroup(channel, config, listener);
    int result = f.get(5, TimeUnit.SECONDS);
    if (result != -1) {
      report.putInt(config == null ? "removeFailure" : "createFailure", result);
      throw new IOException();
    }
  }

  byte[] localV6(Fast link, String name) {
    if (name != null) {
      try {
        NetworkInterface nic = NetworkInterface.getByName(name);
        if (nic != null) {
          for (InetAddress address : Collections.list(nic.getInetAddresses())) {
            if (address instanceof Inet6Address && address.isLinkLocalAddress())
              return link.offer(address);
          }
        }
      } catch (SocketException | RuntimeException ignored) {
      }
    }
    return new byte[] {1};
  }

  // Observe an existing link only. Do not enable radios or launch a system share.
  byte[] peerOffer(Fast link, String name) throws Exception {
    if (name == null || !name.matches("[a-zA-Z][a-zA-Z0-9_]{0,14}")) throw new IOException();
    String status = "not visible";
    for (int i = 0; i < 120; i++) {
      NetworkInterface nic = NetworkInterface.getByName(name);
      if (nic != null) {
        status = "no link-local IPv6";
        for (InetAddress address : Collections.list(nic.getInetAddresses())) {
          if (!(address instanceof Inet6Address) || !address.isLinkLocalAddress()) continue;
          byte[] offer = link.offer(address);
          report.putString("peer", offer.length == 51 ? "listening" : "bind failed");
          return offer;
        }
      }
      Thread.sleep(100);
    }
    report.putString("peer", status);
    return new byte[] {1};
  }

  byte[] existingV6(Fast link) {
    ConnectivityManager cm = getTargetContext().getSystemService(ConnectivityManager.class);
    for (Network n : cm.getAllNetworks()) {
      NetworkCapabilities caps = cm.getNetworkCapabilities(n);
      LinkProperties props = cm.getLinkProperties(n);
      if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && props != null)
        return localV6(link, props.getInterfaceName());
    }
    return new byte[] {1};
  }

  // getUsableChannels requires WifiScanner.WIFI_BAND_5_GHZ_WITH_DFS (6).
  // WifiScanner isn't in the public SDK. ScanResult.WIFI_BAND_5_GHZ (2)
  // is correct only for converting channel numbers to frequencies below.
  static final int BAND_5_WITH_DFS = 6;

  List<Integer> commonFrequencies(WifiManager wm, byte[] candidates) {
    HashSet<Integer> usable = new HashSet<>();
    for (WifiAvailableChannel ch : wm.getUsableChannels(
        BAND_5_WITH_DFS, WifiAvailableChannel.OP_MODE_WIFI_DIRECT_GO))
      usable.add(ch.getFrequencyMhz());
    List<Integer> common = new ArrayList<>();
    for (byte candidate : candidates) {
      int f = ScanResult.convertChannelToFrequencyMhzIfSupported(
          candidate & 255, ScanResult.WIFI_BAND_5_GHZ);
      if (f > 0 && usable.contains(f)) common.add(f);
    }
    return common;
  }

  void reportChannels(byte[] candidates) {
    if (Build.VERSION.SDK_INT < 34) return;
    WifiManager wm = getTargetContext().getSystemService(WifiManager.class);
    report.putBoolean("staAp", wm.isStaApConcurrencySupported());
    try {
      report.putString("wideCandidatesMHz", commonFrequencies(wm, candidates).toString());
    } catch (RuntimeException e) {
      report.putString("wideCandidatesMHz", e.getClass().getSimpleName());
    }
  }

  // Never detach an existing Wi-Fi client to get a wider channel. The peer
  // shortlist is not authority to use a frequency. Android makes that decision.
  int preferredFrequency(byte[] candidates) {
    try {
      ConnectivityManager cm = getTargetContext().getSystemService(ConnectivityManager.class);
      for (Network n : cm.getAllNetworks()) {
        NetworkCapabilities caps = cm.getNetworkCapabilities(n);
        if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
          report.putString("policy", "keep-station");
          return 0;
        }
      }
      WifiManager wm = getTargetContext().getSystemService(WifiManager.class);
      if (!wm.is5GHzBandSupported()) return 0;
      report.putString("policy", "system-5GHz");
      if (Build.VERSION.SDK_INT < 34) return 0;
      List<Integer> common = commonFrequencies(wm, candidates);
      if (!common.isEmpty()) {
        report.putString("policy", "mutual-wide");
        return common.get(0);
      }
    } catch (RuntimeException ignored) {
      // Unsupported channel query. Fall back to normal group creation.
    }
    return 0;
  }

  void runGroup(Wire control, byte[] candidates) throws Exception {
    stage = "preflight";
    if (group() != null || info().groupFormed) throw new IOException();
    if ("true".equals(args.getString("survey"))) reportChannels(candidates);
    String suffix = UUID.randomUUID().toString().substring(0, 8);
    String name = "DIRECT-" + suffix.substring(0, 2) + "-MyTrans-" + suffix;
    byte[] secret = new byte[16];
    new SecureRandom().nextBytes(secret);
    String password = hex(secret);
    String band = args.getString("band", "auto");
    int b = band.equals("5") ? WifiP2pConfig.GROUP_OWNER_BAND_5GHZ :
        band.equals("2") ? WifiP2pConfig.GROUP_OWNER_BAND_2GHZ : WifiP2pConfig.GROUP_OWNER_BAND_AUTO;
    WifiP2pConfig.Builder builder = new WifiP2pConfig.Builder()
        .setNetworkName(name).setPassphrase(password).enablePersistentMode(false);
    int frequency = Integer.parseInt(args.getString("frequency", "0"));
    boolean adaptive = frequency == 0 && band.equals("auto");
    if (adaptive) {
      frequency = preferredFrequency(candidates);
      if ("system-5GHz".equals(report.getString("policy"))) b = WifiP2pConfig.GROUP_OWNER_BAND_5GHZ;
    }
    if (frequency == 0) builder.setGroupOperatingBand(b);
    else builder.setGroupOperatingFrequency(frequency);
    WifiP2pConfig config = builder.build();
    stage = "create";
    long start = SystemClock.elapsedRealtime();
    try {
      try {
        change(config);
      } catch (IOException refused) {
        if (!adaptive || (frequency == 0 && b == WifiP2pConfig.GROUP_OWNER_BAND_AUTO)
            || group() != null || info().groupFormed) throw refused;
        report.putString("policy", "system-retry");
        change(new WifiP2pConfig.Builder()
            .setNetworkName(name).setPassphrase(password).enablePersistentMode(false).build());
      }
      stage = "group ready";
      for (int i = 0; i < 120; i++) {
        WifiP2pGroup g = group();
        WifiP2pInfo state = info();
        if (g != null && g.isGroupOwner() && name.equals(g.getNetworkName())
            && state.groupFormed && state.isGroupOwner && state.groupOwnerAddress instanceof Inet4Address) {
          report.putLong("groupMs", SystemClock.elapsedRealtime() - start);
          report.putInt("freq", g.getFrequency());
          stage = "offer";
          try (Fast link = new Fast(); Fast v6 = new Fast()) {
            byte[] offer = link.offer(state.groupOwnerAddress);
            if (offer.length != 39) throw new IOException();
            JSONObject o = new JSONObject().put("ssid", name).put("pass", password)
                .put("freq", g.getFrequency()).put("offer", Base64.encodeToString(offer, Base64.NO_WRAP));
            control.frame(10, o.toString().getBytes(StandardCharsets.UTF_8));
            // Android may still be doing duplicate address detection. Let the
            // Mac start joining immediately, then send a separate scoped offer.
            for (int tick = 0; tick < 18; tick++) {
              byte[] sibling = localV6(v6, g.getInterface());
              if (sibling.length == 51) {
                control.frame(14, sibling);
                report.putLong("ipv6Ms", SystemClock.elapsedRealtime() - start);
                break;
              }
              Thread.sleep(100);
            }
            serve(control, link, v6);
          }
          return;
        }
        Thread.sleep(50);
      }
      throw new TimeoutException();
    } finally {
      cleanup(name);
    }
  }

  void cleanup(String name) throws Exception {
    report.putBoolean("removed", false);
    WifiP2pGroup active = group();
    if (active != null) {
      if (!active.isGroupOwner() || !name.equals(active.getNetworkName())) throw new IOException();
      change(null);
    }
    for (int i = 0; i < 20; i++) {
      if (group() == null && !info().groupFormed) {
        report.putBoolean("removed", true);
        return;
      }
      Thread.sleep(100);
    }
    throw new TimeoutException();
  }

  void serve(Wire control, Fast... links) throws Exception {
    stage = "control";
    byte[] selection = control.read();
    if (control.type == 11 && selection.length == 0) return;
    if (control.type == 17 && selection.length == 32768) {
      control.frame(17, MessageDigest.getInstance("SHA-256").digest(selection));
      expect(control, 11);
      data = "verified";
      return;
    }
    if (control.type != 15 || selection.length != 2 || selection[0] < 0
        || selection[0] >= links.length || !links[selection[0]].ready) throw new IOException();
    Fast chosen = links[selection[0]];
    Thread worker = new Thread(() -> transfer(chosen.stream, selection[1] == 1), "Direct test");
    worker.start();
    try {
      expect(control, 11);
    } finally {
      worker.join(300);
      worker.interrupt();
    }
  }

  void transfer(Wire w, boolean tune) {
    try {
      int[] sizes = tune ? new int[] {256, 64, 256, 64, 64, 256, 64, 256} : new int[] {256};
      for (int kib : sizes) {
        int length = kib << 10;
        int count = ((tune ? 8 : 32) << 20) / length;
        data = "upload";
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        for (int i = 0; i < count; i++) {
          byte[] packet = w.read();
          if (w.type != Wire.CHUNK || packet.length != length) throw new IOException();
          digest.update(packet);
        }
        w.frame(Wire.ACK, digest.digest());
        data = "download";
        byte[] block = new byte[length];
        new SecureRandom().nextBytes(block);
        for (int i = 0; i < count; i++) {
          digest.update(block);
          w.frame(Wire.CHUNK, block);
        }
        w.frame(Wire.END, digest.digest());
        expect(w, Wire.ACK);
      }
      data = "verified";
    } catch (InterruptedException ignored) {
    } catch (Exception error) {
      data += " " + error.getClass().getSimpleName();
    }
  }
}
