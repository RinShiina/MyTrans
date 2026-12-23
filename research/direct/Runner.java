package my.trans.direct;

import android.app.Instrumentation;
import android.bluetooth.*;
import android.net.wifi.p2p.*;
import android.os.*;
import android.util.Base64;
import java.io.IOException;
import java.net.Inet4Address;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.*;
import org.json.JSONObject;

// Standalone lab. Only the bonded Mac receives the one-use credentials over RFCOMM.
public class Runner extends Instrumentation {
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

  public void onStart() {
    int code = 1;
    try {
      stage = "listen";
      BluetoothAdapter adapter = getTargetContext().getSystemService(BluetoothManager.class).getAdapter();
      try (BluetoothServerSocket server =
              adapter.listenUsingRfcommWithServiceRecord("MyTrans Direct Lab", Wire.ID);
          BluetoothSocket socket = server.accept(30000)) {
        stage = "peer";
        BluetoothDevice device = socket.getRemoteDevice();
        String address = device.getAddress().replace(":", "").toLowerCase(Locale.ROOT);
        String id = hex(MessageDigest.getInstance("SHA-256").digest(address.getBytes(StandardCharsets.US_ASCII)));
        if (!id.equals(args.getString("peer")) || device.getBondState() != BluetoothDevice.BOND_BONDED)
          throw new IOException();
        Handler timer = new Handler(Looper.getMainLooper());
        Runnable timeout = () -> {
          try {
            socket.close();
          } catch (IOException ignored) {
          }
        };
        timer.postDelayed(timeout, 45000);
        try {
          stage = "hello";
          Wire control = new Wire(socket.getInputStream(), socket.getOutputStream());
          expect(control, Wire.HELLO, 1, 0);
          control.frame(Wire.HELLO, new byte[] {1});
          expect(control, Wire.HELLO, 1, 0);
          expect(control, 12);
          stage = "initialize";
          manager = getTargetContext().getSystemService(WifiP2pManager.class);
          channel = manager.initialize(getTargetContext(), Looper.getMainLooper(), null);
          try (WifiP2pManager.Channel owned = channel) {
            if (owned == null) throw new IOException();
            runGroup(control);
          }
          code = 0;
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

  void runGroup(Wire control) throws Exception {
    stage = "preflight";
    if (group() != null || info().groupFormed) throw new IOException();
    String suffix = UUID.randomUUID().toString().substring(0, 8);
    String name = "DIRECT-" + suffix.substring(0, 2) + "-MyTrans-" + suffix;
    byte[] secret = new byte[16];
    new SecureRandom().nextBytes(secret);
    String password = hex(secret);
    String band = args.getString("band", "auto");
    int b = band.equals("5") ? WifiP2pConfig.GROUP_OWNER_BAND_5GHZ :
        band.equals("2") ? WifiP2pConfig.GROUP_OWNER_BAND_2GHZ : WifiP2pConfig.GROUP_OWNER_BAND_AUTO;
    WifiP2pConfig config = new WifiP2pConfig.Builder()
        .setNetworkName(name).setPassphrase(password).setGroupOperatingBand(b)
        .enablePersistentMode(false).build();
    stage = "create";
    long start = SystemClock.elapsedRealtime();
    try {
      change(config);
      stage = "group ready";
      for (int i = 0; i < 40; i++) {
        WifiP2pGroup g = group();
        WifiP2pInfo state = info();
        if (g != null && g.isGroupOwner() && name.equals(g.getNetworkName())
            && state.groupFormed && state.isGroupOwner && state.groupOwnerAddress instanceof Inet4Address) {
          report.putLong("groupMs", SystemClock.elapsedRealtime() - start);
          report.putInt("freq", g.getFrequency());
          stage = "offer";
          try (Fast link = new Fast()) {
            byte[] offer = link.offer(state.groupOwnerAddress);
            if (offer.length != 39) throw new IOException();
            JSONObject o = new JSONObject().put("ssid", name).put("pass", password)
                .put("freq", g.getFrequency()).put("offer", Base64.encodeToString(offer, Base64.NO_WRAP));
            control.frame(10, o.toString().getBytes(StandardCharsets.UTF_8));
            stage = "control";
            Thread worker = new Thread(() -> transfer(link), "Direct test");
            worker.start();
            try {
              expect(control, 11);
            } finally {
              worker.join(300);
              worker.interrupt();
            }
          }
          return;
        }
        Thread.sleep(150);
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

  void transfer(Fast link) {
    try {
      while (!link.ready) Thread.sleep(20);
      Wire w = link.stream;
      data = "upload";
      MessageDigest digest = MessageDigest.getInstance("SHA-256");
      for (int i = 0; i < 128; i++) {
        byte[] packet = w.read();
        if (w.type != Wire.CHUNK || packet.length != Wire.LIMIT) throw new IOException();
        digest.update(packet);
      }
      w.frame(Wire.ACK, digest.digest());
      data = "download";
      byte[] block = new byte[Wire.LIMIT];
      new SecureRandom().nextBytes(block);
      for (int i = 0; i < 128; i++) {
        digest.update(block);
        w.frame(Wire.CHUNK, block);
      }
      w.frame(Wire.END, digest.digest());
      expect(w, Wire.ACK);
      data = "verified";
    } catch (InterruptedException ignored) {
    } catch (Exception error) {
      data += " " + error.getClass().getSimpleName();
    }
  }
}
