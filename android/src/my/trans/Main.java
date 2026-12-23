package my.trans;

import android.Manifest;
import android.app.*;
import android.bluetooth.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.view.*;
import android.widget.*;
import java.util.*;

public class Main extends Activity {
  LinearLayout box;
  TextView state, connectionHint, device, copy, send, files, enableReceiver, more;
  private PopupMenu actions;
  private MenuItem quickShare, nearby, stopReceiver;
  Session restoreTarget, pendingAcceleration;
  boolean waiting, sizing;
  EditText field;
  SharedPreferences prefs;
  boolean sharing;
  ArrayList<Uri> items = new ArrayList<>();
  int blue = 0xff1769ed, ink, muted, paper, soft;

  int dp(int n) {
    return Math.round(getResources().getDisplayMetrics().density * n);
  }

  TextView row(String s, int size, int color, int top) {
    TextView v = new TextView(this);
    v.setText(s);
    v.setTextSize(size);
    v.setTextColor(color);
    add(v, top);
    return v;
  }

  void add(View v, int top) {
    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
    lp.topMargin = dp(top);
    box.addView(v, lp);
  }

  GradientDrawable shape(int color) {
    GradientDrawable d = new GradientDrawable();
    d.setColor(color);
    d.setCornerRadius(dp(18));
    return d;
  }

  TextView button(String label, boolean primary, Runnable action) {
    TextView v = row(label, 16, primary ? Color.WHITE : ink, 12);
    v.setGravity(Gravity.CENTER);
    v.setMinHeight(dp(56));
    v.setBackground(shape(primary ? blue : soft));
    v.setTypeface(Typeface.DEFAULT_BOLD);
    v.setOnClickListener(x -> action.run());
    return v;
  }

  public void onCreate(Bundle saved) {
    super.onCreate(saved);
    requestWindowFeature(Window.FEATURE_NO_TITLE);
    prefs = Link.prefs(this);
    boolean dark = (getResources().getConfiguration().uiMode & 48) == 32;
    ink = dark ? 0xfff3f5fc : 0xff181a20;
    muted = dark ? 0xffa6acb8 : 0xff66707e;
    paper = dark ? 0xff121316 : Color.WHITE;
    soft = dark ? 0xff22252c : 0xfff2f4f8;
    ScrollView scroll = new ScrollView(this);
    scroll.setBackgroundColor(paper);
    scroll.setOnApplyWindowInsetsListener(
        (v, in) -> {
          Insets bars =
              in.getInsets(
                  WindowInsets.Type.systemBars()
                      | WindowInsets.Type.ime()
                      | WindowInsets.Type.displayCutout());
          v.setPadding(bars.left, bars.top, bars.right, bars.bottom);
          return in;
        });
    box = new LinearLayout(this);
    box.setOrientation(LinearLayout.VERTICAL);
    box.setPadding(dp(26), dp(20), dp(26), dp(24));
    scroll.addView(box);
    setContentView(scroll);
    LinearLayout title = new LinearLayout(this);
    title.setGravity(Gravity.CENTER_VERTICAL);
    add(title, 8);
    TextView brand = new TextView(this);
    brand.setText("MyTrans");
    brand.setTextSize(32);
    brand.setTextColor(ink);
    brand.setTypeface(Typeface.DEFAULT_BOLD);
    title.addView(brand, new LinearLayout.LayoutParams(0, -2, 1));
    more = new TextView(this);
    more.setText("•••");
    more.setTextSize(18);
    more.setTextColor(muted);
    more.setGravity(Gravity.CENTER);
    more.setContentDescription("更多");
    setupActions();
    title.addView(more, dp(48), dp(48));
    device = row("", 19, ink, 26);
    device.setOnClickListener(v -> choose());
    device.setPadding(0, dp(8), 0, dp(8));
    state = row("", 14, muted, 0);
    state.setMinHeight(dp(44));
    state.setGravity(Gravity.CENTER_VERTICAL);
    connectionHint = row("", 14, muted, 0);
    connectionHint.setVisibility(View.GONE);
    state.setOnClickListener(v -> {
      connectionHint.setVisibility(connectionHint.getVisibility() == View.VISIBLE ? View.GONE : View.VISIBLE);
      drawConnection();
    });
    field = new EditText(this);
    field.setHint("输入或粘贴文字");
    field.setHintTextColor(muted);
    field.setTextColor(ink);
    field.setTextSize(17);
    field.setGravity(Gravity.TOP);
    field.setMinLines(4);
    field.setMaxLines(8);
    field.setId(100);
    field.setBackground(shape(soft));
    field.setPadding(dp(18), dp(18), dp(18), dp(18));
    add(field, 16);
    send = button("发送文字", true, () -> {
      if (restoreTarget == null) submit();
      else if (restoreTarget == Link.session && restoreTarget.temporary)
        startService(Link.restoreIntent(this, restoreTarget));
      else draw();
    });
    files =
        button(
            "选择照片或文件",
            false,
            () -> {
              Intent p =
                  new Intent(Intent.ACTION_OPEN_DOCUMENT)
                      .setType("*/*")
                      .addCategory(Intent.CATEGORY_OPENABLE);
              p.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
              startActivityForResult(p, 7);
            });
    copy = button("复制收到的文字", false, this::copyLast);
    enableReceiver = row("开启后台接收", 14, muted, 24);
    enableReceiver.setGravity(Gravity.CENTER);
    enableReceiver.setMinHeight(dp(44));
    enableReceiver.setOnClickListener(v -> start());
    Intent i = getIntent();
    String a = i.getAction();
    sharing =
        Intent.ACTION_SEND.equals(a)
            || Intent.ACTION_SEND_MULTIPLE.equals(a)
            || Intent.ACTION_PROCESS_TEXT.equals(a);
    if (sharing) {
      CharSequence s =
          i.getCharSequenceExtra(
              Intent.ACTION_PROCESS_TEXT.equals(a) ? Intent.EXTRA_PROCESS_TEXT : Intent.EXTRA_TEXT);
      if (s != null) field.setText(s);
      collect(i);
    }
    if (!sharing && permitted() && prefs.contains("peer") && needsNearby()
        && !prefs.getBoolean("nearbyAsked", false)) requestNearby();
  }

  boolean needsNearby() {
    return Build.VERSION.SDK_INT >= 33 && prefs.getBoolean("fast", true)
        && getPackageManager().hasSystemFeature(PackageManager.FEATURE_WIFI_DIRECT)
        && !DirectGroup.permitted(this);
  }

  void requestNearby() {
    prefs.edit().putBoolean("nearbyAsked", true).apply();
    requestPermissions(new String[] {Manifest.permission.NEARBY_WIFI_DEVICES}, 6);
  }

  private void setupActions() {
    actions = new PopupMenu(this, more);
    Menu menu = actions.getMenu();
    quickShare = menu.add("快速分享").setVisible(false).setOnMenuItemClickListener(item -> {
      try {
        startActivity(shareIntent());
      } catch (ActivityNotFoundException | SecurityException e) {
        toast("无法打开快速分享");
      }
      return true;
    });
    nearby = menu.add("允许附近设备加速").setOnMenuItemClickListener(item -> {
      requestNearby();
      return true;
    });
    stopReceiver = menu.add("停止后台接收").setOnMenuItemClickListener(item -> {
      Session session = Link.session;
      if (session != null && session.temporary) return true;
      prefs.edit().putBoolean("paused", true).apply();
      stopService(new Intent(this, Link.class));
      return true;
    });
    more.setOnClickListener(v -> actions.show());
  }

  void copyLast() {
    if (Link.last.isEmpty()) {
      toast("没有待复制的文字");
      return;
    }
    getSystemService(ClipboardManager.class)
        .setPrimaryClip(ClipData.newPlainText("MyTrans", Link.last));
    getSystemService(NotificationManager.class).cancel(2);
    toast("已复制");
  }

  void collect(Intent i) {
    items.clear();
    if (i.getClipData() != null)
      for (int j = 0; j < i.getClipData().getItemCount(); j++)
        append(i.getClipData().getItemAt(j).getUri());
    if (items.isEmpty()) {
      if (i.getData() != null) append(i.getData());
      else if (Intent.ACTION_SEND_MULTIPLE.equals(i.getAction())) {
        ArrayList<Uri> list = i.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
        if (list != null) for (Uri u : list) append(u);
      } else append(i.getParcelableExtra(Intent.EXTRA_STREAM));
    }
    if (!items.isEmpty()) {
      // Probe the share target without reading every file provider on the UI thread.
      quickShare.setVisible(shareTarget().setType("*/*").resolveActivity(getPackageManager()) != null);
      files.setBackground(null);
      files.setTextColor(muted);
      files.setText("取消选择");
      files.setOnClickListener(
          v -> {
            if (sharing) finish();
            else recreate();
          });
      draw();
    }
  }

  private static final String QUICK_SHARE = "com.samsung.android.app.sharelive";

  static Intent peerPanel() {
    return new Intent(Intent.ACTION_SEND).setPackage(QUICK_SHARE).setType("text/plain")
        .putExtra(Intent.EXTRA_TEXT, "MyTrans · 保持此面板打开，无需选择设备");
  }

  private ClipData selectedFiles() {
    ClipData clip = ClipData.newRawUri("MyTrans", items.get(0));
    for (int n = 1; n < items.size(); n++) clip.addItem(new ClipData.Item(items.get(n)));
    return clip;
  }

  private Intent shareTarget() {
    return new Intent(items.size() == 1 ? Intent.ACTION_SEND : Intent.ACTION_SEND_MULTIPLE)
        .setPackage(QUICK_SHARE);
  }

  private Intent shareIntent() {
    String mime = null;
    try {
      for (Uri uri : items) {
        String type = getContentResolver().getType(uri);
        if (type == null || (mime != null && !mime.equals(type))) {
          mime = "*/*";
          break;
        }
        mime = type;
      }
    } catch (RuntimeException e) {
      mime = "*/*";
    }
    Intent share = shareTarget().setType(mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    share.setClipData(selectedFiles());
    if (items.size() == 1) share.putExtra(Intent.EXTRA_STREAM, items.get(0));
    else share.putParcelableArrayListExtra(Intent.EXTRA_STREAM, new ArrayList<>(items));
    return share;
  }

  private boolean largeBatch(List<Uri> selected) {
    long remaining = 8L << 20;
    for (Uri uri : selected) {
      try (android.database.Cursor cursor =
          getContentResolver()
              .query(uri, new String[] {android.provider.OpenableColumns.SIZE}, null, null, null)) {
        if (cursor != null && cursor.moveToFirst() && !cursor.isNull(0)) {
          remaining -= Math.max(0, cursor.getLong(0));
          if (remaining <= 0) return true;
        }
      } catch (RuntimeException ignored) {
      }
    }
    return false;
  }

  void append(Uri u) {
    if (u != null && "content".equals(u.getScheme()) && !items.contains(u)) items.add(u);
  }

  protected void onActivityResult(int req, int result, Intent i) {
    if (result == RESULT_OK && i != null) collect(i);
  }

  void toast(String s) {
    Toast.makeText(this, s, Toast.LENGTH_SHORT).show();
  }

  boolean permitted() {
    return checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
        == PackageManager.PERMISSION_GRANTED;
  }

  private boolean busy() {
    Session session = Link.session;
    if (session == null || !session.busy()) return false;
    toast("传输完成后可切换设备");
    return true;
  }

  void choose() {
    if (busy()) return;
    cancelWait();
    if (!permitted()) {
      requestPermissions(
          Build.VERSION.SDK_INT >= 33
              ? new String[] {
                Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.NEARBY_WIFI_DEVICES,
                Manifest.permission.POST_NOTIFICATIONS
              }
              : new String[] {Manifest.permission.BLUETOOTH_CONNECT},
          5);
      return;
    }
    BluetoothAdapter a = getSystemService(BluetoothManager.class).getAdapter();
    ArrayList<BluetoothDevice> devices = new ArrayList<>(a.getBondedDevices());
    ArrayList<String> names = new ArrayList<>();
    for (BluetoothDevice d : devices) names.add(d.getName() + " · " + d.getAddress().substring(12));
    names.add("在系统蓝牙中配对");
    if (prefs.contains("peer")) names.add("移除当前设备");
    names.add((prefs.getBoolean("fast", true) ? "关闭" : "开启") + Link.Mode.WIRELESS.label);
    new AlertDialog.Builder(this)
        .setTitle("选择已配对的设备")
        .setItems(
            names.toArray(new String[0]),
            (d, j) -> {
              if (j == devices.size()) {
                startActivity(new Intent(Settings.ACTION_BLUETOOTH_SETTINGS));
                return;
              }
              if (busy()) return;
              if (j < devices.size() && devices.get(j).getAddress().equals(prefs.getString("peer", null))) {
                if (!Link.active) start();
                return;
              }
              stopService(new Intent(this, Link.class));
              if (j != names.size() - 1) {
                Link.last = "";
                getSystemService(NotificationManager.class).cancel(2);
              }
              if (j < devices.size()) {
                BluetoothDevice b = devices.get(j);
                prefs
                    .edit()
                    .putString("peer", b.getAddress())
                    .putString("name", b.getName())
                    .apply();
              } else if (j == names.size() - 1)
                prefs.edit().putBoolean("fast", !prefs.getBoolean("fast", true)).apply();
              else prefs.edit().remove("peer").remove("name").apply();
              device.postDelayed(
                  () -> {
                    if (prefs.contains("peer")) start();
                    draw();
                  },
                  300);
            })
        .show();
  }

  public void onRequestPermissionsResult(int r, String[] ps, int[] gs) {
    if (r == 6) {
      if (!DirectGroup.permitted(this)) toast("未开启临时加速，仍可用蓝牙直传");
      else if (Link.active)
        startService(new Intent(this, Link.class).setAction(Link.RECHECK));
      draw();
    } else if (permitted()) {
      prefs.edit().putBoolean("nearbyAsked", true).apply();
      choose();
    } else toast("请允许附近设备权限");
  }

  void start() {
    if (!permitted() || !prefs.contains("peer")) {
      choose();
      return;
    }
    prefs.edit().putBoolean("paused", false).apply();
    startForegroundService(new Intent(this, Link.class));
  }

  void drawConnection() {
    Link.Mode mode = Link.mode;
    boolean expanded = connectionHint.getVisibility() == View.VISIBLE;
    String status = !prefs.contains("peer") ? "先在系统蓝牙中配对，再点上方选择"
        : (mode == Link.Mode.OFFLINE ? "" : mode.label + "   ") + Link.status;
    state.setText(status + (expanded ? "  ⌃" : "  ⌄"));
    if (!expanded) return;
    Session session = Link.session;
    if (session != null && session.temporary) {
      connectionHint.setText(session.probing ? "正在检查可用的无线连接。"
          : "正在使用临时 Wi-Fi。停止后可重新选择同一文件续传。");
      return;
    }
    switch (mode) {
      case USB:
        connectionHint.setText("文件走数据线，无需 Wi-Fi。适合大文件，请保持插线并开启蓝牙。");
        break;
      case WIRELESS:
        connectionHint.setText(session != null && session.peerActive
            ? "正在通过 AWDL 加速，请保持快速分享面板打开。"
            : "文件走现有 Wi-Fi，适合大文件。请保持两端网络互通，并开启蓝牙。");
        break;
      case BLUETOOTH:
        if (session != null && session.directCapable)
          connectionHint.setText("无需同一 Wi-Fi。大文件可用临时无线连接，Mac 正在联网时会先询问。");
        else if (needsNearby())
          connectionHint.setText("无需 Wi-Fi 就能传。点右上角「更多」可允许附近设备加速。");
        else connectionHint.setText(prefs.getBoolean("fast", true)
            ? "无需 Wi-Fi 就能传。接入能互访的 Wi-Fi 后，在 Mac 上点「重新连接」可加速。"
            : "无线加速已关闭，点上方设备名可以开启。");
        break;
      case OFFLINE:
        connectionHint.setText("两端打开蓝牙并完成配对，在手机开启后台接收。没有 Wi-Fi 也能传。");
    }
  }

  void draw() {
    device.setText(prefs.getString("name", "选择电脑") + "  ⌄");
    drawConnection();
    copy.setVisibility(Link.last.isEmpty() ? View.GONE : View.VISIBLE);
    Session session = Link.session;
    boolean temporary = session != null && session.temporary;
    boolean sending = session != null && (session.queued || session.sending);
    if (pendingAcceleration != null) {
      if (pendingAcceleration.accelerated) {
        pendingAcceleration = null;
        if (sharing) { finish(); return; }
        recreate();
        return;
      } else if (pendingAcceleration != session) pendingAcceleration = null;
      else if (!temporary && !sending && session.accelerationCode >= 0) {
        pendingAcceleration = null;
        showChoices(session, session.accelerationCode);
      }
    }
    restoreTarget = temporary ? session : null;
    nearby.setVisible(prefs.contains("peer") && needsNearby());
    stopReceiver.setVisible(Link.active);
    boolean showMore = !temporary && actions.getMenu().hasVisibleItems();
    if (!showMore) actions.dismiss();
    more.setVisibility(showMore ? View.VISIBLE : View.GONE);
    send.setText(temporary ? (session.probing ? "取消" : "停止传输并恢复网络")
        : items.isEmpty() ? "发送文字" : "发送 " + items.size() + " 个文件");
    send.setEnabled(temporary || (!waiting && !sizing && !sending));
    send.setAlpha(send.isEnabled() ? 1f : 0.5f);
    field.setVisibility(temporary || !items.isEmpty() ? View.GONE : View.VISIBLE);
    files.setVisibility(temporary ? View.GONE : View.VISIBLE);
    enableReceiver.setVisibility(!Link.active && prefs.contains("peer") ? View.VISIBLE : View.GONE);
    if (waiting && Link.mode != Link.Mode.OFFLINE && !temporary && !sending) {
      cancelWait();
      send.post(
          () -> {
            if (hasWindowFocus()) submit();
          });
    }
  }

  public void onResume() {
    super.onResume();
    Link.refresh = this::draw;
    draw();
    if (!Link.active && !prefs.getBoolean("paused", false) && prefs.contains("peer") && permitted())
      start();
  }

  public void onPause() {
    cancelWait();
    actions.dismiss();
    Link.refresh = null;
    super.onPause();
  }

  private void cancelWait() {
    if (!waiting) return;
    waiting = false;
    send.removeCallbacks(connectTimeout);
    send.setEnabled(true);
    send.setAlpha(1f);
  }

  private final Runnable connectTimeout = () -> {
    if (!waiting) return;
    waiting = false;
    draw();
    state.setText("未连上，请检查电脑端");
  };

  void submit() {
    if (!prefs.contains("peer") || !permitted()) {
      choose();
      return;
    }
    if (!Link.active || Link.mode == Link.Mode.OFFLINE) {
      if (!Link.active) start();
      waiting = true;
      send.setEnabled(false);
      state.setText("正在连接…");
      send.postDelayed(connectTimeout, 20000);
      return;
    }
    Session session = Link.session;
    if (session == null || session.temporary || session.queued || session.sending || sizing) return;
    if (items.isEmpty() || Link.mode != Link.Mode.BLUETOOTH || !prefs.getBoolean("fast", true)
        || (!session.extended && (!session.directCapable || !DirectGroup.available(this)))) {
      sendDirect(session, Session.NORMAL);
      return;
    }
    sizing = true;
    send.setEnabled(false);
    List<Uri> selected = new ArrayList<>(items);
    new Thread(() -> {
      boolean large = largeBatch(selected);
      runOnUiThread(() -> {
        sizing = false;
        if (isFinishing() || isDestroyed()) return;
        draw();
        if (!hasWindowFocus() || !selected.equals(items)) return;
        if (!large || session.extended || session.idleMac) {
          sendDirect(session, large ? Session.IF_IDLE : Session.NORMAL);
          return;
        }
        showChoices(session, 6);
      });
    }, "File sizes").start();
  }

  private void showChoices(Session session, int code) {
    if (isFinishing() || isDestroyed()) return;
    boolean direct = code != 7 && session.directCapable && DirectGroup.available(this);
    String help = direct ? "Mac 会暂时离开当前 Wi-Fi，传完将尝试恢复。中途恢复网络会停止传输。"
        : "蓝牙传输大文件较慢，也可以稍后重试。";
    if (session.panelSupported && code != 7) {
      String[] actions = direct ? new String[] {"保留 Mac 网络（打开快速分享）", "临时切网（Mac 暂时离线）", "用蓝牙发送"}
          : new String[] {"保留 Mac 网络（打开快速分享）", "用蓝牙发送"};
      new AlertDialog.Builder(this)
          .setTitle(code == 6 ? "选择无线加速方式" : session.accelerationError)
          .setItems(actions, (d, index) -> {
            if (index == 0) {
              if (Link.session != session || session.busy()) return;
              try {
                startActivity(peerPanel());
                toast("保持快速分享打开，无需选择设备。手机 Wi-Fi 可能暂时断开。");
                sendDirect(session, Session.KEEP_WIFI);
              } catch (ActivityNotFoundException | SecurityException e) {
                toast("无法打开快速分享");
              }
            } else if (direct && index == 1) sendDirect(session, Session.ALLOW_SWITCH);
            else sendDirect(session, Session.NORMAL);
          })
          .setNegativeButton("取消", null).show();
      return;
    }
    AlertDialog.Builder dialog = new AlertDialog.Builder(this)
        .setTitle(code == 6 ? "临时切网加速？" : session.accelerationError)
        .setMessage(help)
        .setNegativeButton("用蓝牙发送", (d, which) -> sendDirect(session, Session.NORMAL))
        .setNeutralButton("取消", null);
    if (direct) dialog.setPositiveButton("临时切网加速", (d, which) -> sendDirect(session, Session.ALLOW_SWITCH));
    dialog.show();
  }

  private void sendDirect(Session expected, int choice) {
    if (Link.session != expected || expected.temporary) {
      toast("连接已变化，请重新发送");
      return;
    }
    Intent i = new Intent(this, Link.class).setAction(Link.SEND).putExtra("direct", choice);
    if (items.isEmpty()) {
      String s = field.getText().toString();
      if (s.isEmpty()) {
        field.requestFocus();
        toast("请先输入文字");
        return;
      }
      if (s.getBytes(java.nio.charset.StandardCharsets.UTF_8).length > Wire.TEXT_LIMIT) {
        toast("请改为发送文件");
        return;
      }
      i.putExtra("text", s.getBytes(java.nio.charset.StandardCharsets.UTF_8));
    } else {
      i.setClipData(selectedFiles());
      i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    }
    if (!expected.reserve()) {
      toast("请等当前传输结束");
      return;
    }
    send.setEnabled(false);
    try {
      startService(i.putExtra("session", expected.id));
    } catch (RuntimeException failure) {
      expected.queued = false;
      draw();
      toast("无法读取所选内容，请重新选择");
      return;
    }
    if (expected.extended && choice != Session.NORMAL) {
      pendingAcceleration = expected;
      draw();
    } else if (sharing) finish();
    else if (!items.isEmpty()) recreate();
  }
}
