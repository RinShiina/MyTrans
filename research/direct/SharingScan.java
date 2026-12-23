package my.trans.direct;

import android.app.slice.*;
import android.app.PendingIntent;
import android.content.Context;
import android.content.pm.ProviderInfo;
import android.database.ContentObserver;
import android.net.Uri;
import android.os.Bundle;
import java.util.*;
import java.util.concurrent.atomic.AtomicInteger;

// Google Quick Share's public scan slice. No target names, actions or account data.
final class SharingScan implements AutoCloseable {
  private static final Uri URI = Uri.parse("content://com.google.android.gms.nearby.sharing/scan");
  private static final Set<SliceSpec> SPECS = new HashSet<>(Arrays.asList(
      new SliceSpec("androidx.slice.BASIC", 1), new SliceSpec("androidx.slice.LIST", 1),
      new SliceSpec("androidx.slice.LIST", 2)));
  private final Context ctx;
  private final SliceManager manager;
  private final Bundle report;
  private final AtomicInteger changes = new AtomicInteger();
  private final ContentObserver observer = new ContentObserver(null) {
    public void onChange(boolean self) { changes.incrementAndGet(); }
  };
  private boolean registered, pinned;

  SharingScan(Context ctx, Bundle report) {
    this.ctx = ctx;
    this.report = report;
    manager = ctx.getSystemService(SliceManager.class);
  }

  static String status(Slice s) {
    if (s == null) return "no response";
    if (s.getHints().contains(Slice.HINT_PERMISSION_REQUEST)) return "permission required";
    if (s.getHints().contains(Slice.HINT_ERROR)) return "error";
    return "available";
  }

  private static PendingIntent findPermission(Slice slice) {
    for (SliceItem item : slice.getItems()) {
      if ("action".equals(item.getFormat())) return item.getAction();
      if ("slice".equals(item.getFormat())) {
        PendingIntent action = findPermission(item.getSlice());
        if (action != null) return action;
      }
    }
    return null;
  }

  PendingIntent permission() {
    ProviderInfo provider = ctx.getPackageManager().resolveContentProvider(URI.getAuthority(), 0);
    if (manager == null || provider == null || !"com.google.android.gms".equals(provider.packageName))
      return null;
    Slice slice = manager.bindSlice(URI, SPECS);
    if (slice == null || !slice.getHints().contains(Slice.HINT_PERMISSION_REQUEST)) return null;
    PendingIntent action = findPermission(slice);
    return action != null && action.isActivity() && provider.packageName.equals(action.getCreatorPackage())
        ? action : null;
  }

  void start() {
    ProviderInfo provider = ctx.getPackageManager().resolveContentProvider(URI.getAuthority(), 0);
    if (manager == null || provider == null || !"com.google.android.gms".equals(provider.packageName)) {
      report.putString("scan", "unavailable");
      return;
    }
    boolean granted = manager.checkSlicePermission(URI, android.os.Process.myPid(),
        android.os.Process.myUid()) == android.content.pm.PackageManager.PERMISSION_GRANTED;
    report.putBoolean("scanGranted", granted);
    if (!granted) {
      report.putString("scan", "permission required");
      return;
    }
    // An empty target list can return null until the first pin starts discovery.
    ctx.getContentResolver().registerContentObserver(URI, true, observer);
    registered = true;
    manager.pinSlice(URI, SPECS);
    pinned = true;
    report.putString("scan", status(manager.bindSlice(URI, SPECS)));
  }

  public void close() {
    if (registered) ctx.getContentResolver().unregisterContentObserver(observer);
    if (pinned) {
      try { report.putString("scanEnd", status(manager.bindSlice(URI, SPECS))); }
      finally { manager.unpinSlice(URI); }
      report.putInt("scanChanges", changes.get());
    }
  }
}
