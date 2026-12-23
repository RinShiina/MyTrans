package my.trans.direct;

import android.content.Context;
import android.net.*;
import android.net.wifi.WifiManager;
import android.net.wifi.aware.*;
import android.os.Bundle;
import java.io.IOException;
import java.util.concurrent.*;

// Observe the original Wi-Fi Network, even when cellular replaces it as default.
// The test never binds the process, changes saved networks or opens a share UI.
final class PeerExperiment implements AutoCloseable {
  private final ConnectivityManager cm;
  private final Bundle result;
  private final CompletableFuture<Network> original = new CompletableFuture<>();
  private volatile boolean lost;
  private boolean watching;
  private WifiAwareSession aware;
  private SharingScan scan;
  private final ConnectivityManager.NetworkCallback callback =
      new ConnectivityManager.NetworkCallback() {
        public void onAvailable(Network n) { original.complete(n); }
        public void onLost(Network n) {
          if (n.equals(original.getNow(null))) lost = true;
        }
      };

  PeerExperiment(Context ctx, Bundle result) {
    this.cm = ctx.getSystemService(ConnectivityManager.class);
    this.result = result;
  }

  void start(Context ctx, String policy) throws Exception {
    NetworkRequest request = new NetworkRequest.Builder()
        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build();
    if ("hold".equals(policy)) cm.requestNetwork(request, callback);
    else cm.registerNetworkCallback(request, callback);
    watching = true;
    result.putString("policy", policy);
    try {
      original.get("group".equals(policy) ? 75 : 1000, TimeUnit.MILLISECONDS);
    } catch (TimeoutException e) {
      // A passive test can also run outside the coverage of a saved network.
      if ("hold".equals(policy)) throw e;
      // A later reconnection must not count as preserving the original station.
      if ("group".equals(policy)) original.complete(null);
    }
    WifiManager wm = ctx.getSystemService(WifiManager.class);
    result.putBoolean("dualStaLocalOnly", wm.isStaConcurrencyForLocalOnlyConnectionsSupported());
    if ("aware".equals(policy)) publish(ctx);
    if ("scan".equals(policy)) {
      scan = new SharingScan(ctx, result);
      scan.start();
    }
  }

  private void publish(Context ctx) throws Exception {
    WifiAwareManager manager = ctx.getSystemService(WifiAwareManager.class);
    if (manager == null || !manager.isAvailable()) throw new IOException("Aware unavailable");
    CompletableFuture<WifiAwareSession> pending = new CompletableFuture<>();
    manager.attach(new AttachCallback() {
      public void onAttached(WifiAwareSession session) {
        if (!pending.complete(session)) session.close();
      }
      public void onAttachFailed() { pending.completeExceptionally(new IOException()); }
    }, null);
    try {
      aware = pending.get(3, TimeUnit.SECONDS);
    } finally {
      if (aware == null && !pending.cancel(false) && !pending.isCompletedExceptionally())
        pending.join().close();
    }
    CompletableFuture<Boolean> published = new CompletableFuture<>();
    PublishConfig config = new PublishConfig.Builder().setServiceName("MyTransLab")
        .setTtlSec(18).build();
    aware.publish(config, new DiscoverySessionCallback() {
      public void onPublishStarted(PublishDiscoverySession session) { published.complete(true); }
      public void onSessionConfigFailed() { published.complete(false); }
    }, null);
    if (!published.get(3, TimeUnit.SECONDS)) throw new IOException("Publish failed");
    result.putBoolean("awarePublished", true);
  }

  public void close() {
    if (aware != null) aware.close();
    if (scan != null) scan.close();
    if (!watching) return;
    Network first = original.getNow(null);
    NetworkCapabilities caps = first == null ? null : cm.getNetworkCapabilities(first);
    cm.unregisterNetworkCallback(callback);
    result.putString("originalWifi", first == null ? "unobserved" :
        lost || caps == null ? "lost" : "present");
  }
}
