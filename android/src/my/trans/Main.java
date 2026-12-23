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
  TextView state, connectionHint, device, copy, send, files, stop;
  boolean triedSystem, waiting;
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
    row("MyTrans", 32, ink, 12).setTypeface(Typeface.DEFAULT_BOLD);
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
    send = button("发送文字", true, this::submit);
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
    stop = row("", 14, muted, 24);
    stop.setGravity(Gravity.CENTER);
    stop.setMinHeight(dp(44));
    stop.setOnClickListener(
        v -> {
          if (Link.active) {
            prefs.edit().putBoolean("paused", true).apply();
            stopService(new Intent(this, Link.class));
          } else start();
        });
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
      field.setVisibility(View.GONE);
      triedSystem = false;
      files.setBackground(null);
      files.setTextColor(muted);
      files.setText("取消选择");
      files.setOnClickListener(
          v -> {
            if (sharing) finish();
            else recreate();
          });
      send.setText("发送 " + items.size() + " 个文件");
    }
  }

  private static final String QUICK_SHARE = "com.samsung.android.app.sharelive";

  private ClipData selectedFiles() {
    ClipData clip = ClipData.newRawUri("MyTrans", items.get(0));
    for (int n = 1; n < items.size(); n++) clip.addItem(new ClipData.Item(items.get(n)));
    return clip;
  }

  private Intent shareIntent() {
    boolean single = items.size() == 1;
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
    Intent share =
        new Intent(single ? Intent.ACTION_SEND : Intent.ACTION_SEND_MULTIPLE)
            .setPackage(QUICK_SHARE)
            .setType(mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    share.setClipData(selectedFiles());
    if (single) share.putExtra(Intent.EXTRA_STREAM, items.get(0));
    else share.putParcelableArrayListExtra(Intent.EXTRA_STREAM, new ArrayList<>(items));
    return share;
  }

  private boolean largeBatch() {
    long remaining = 8L << 20;
    for (Uri uri : items) {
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

  // Keep the selection available on return: a second explicit tap uses MyTrans.
  private boolean quickShare() {
    try {
      Intent share = shareIntent();
      if (share.resolveActivity(getPackageManager()) == null) return false;
      startActivity(share);
      triedSystem = true;
      send.setText("仍用 MyTrans 发送");
      return true;
    } catch (ActivityNotFoundException | SecurityException e) {
      return false;
    }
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

  void choose() {
    waiting = false;
    send.setEnabled(true);
    if (!permitted()) {
      requestPermissions(
          Build.VERSION.SDK_INT >= 33
              ? new String[] {
                Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.POST_NOTIFICATIONS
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
    if (permitted()) choose();
    else toast("请允许附近设备权限");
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
    switch (mode) {
      case USB:
        connectionHint.setText("文件走数据线，无需 Wi-Fi。适合大文件，请保持插线并开启蓝牙。");
        break;
      case WIRELESS:
        connectionHint.setText("文件走现有 Wi-Fi，适合大文件。请保持两端网络互通，并开启蓝牙。");
        break;
      case BLUETOOTH:
        connectionHint.setText(prefs.getBoolean("fast", true)
            ? "无需 Wi-Fi 就能传。想加速大文件，可让两端接入能互访的 Wi-Fi，再在 Mac 上点「重新连接」。"
            : "无需 Wi-Fi 就能传。无线加速已关闭，点上方设备名可以开启。");
        break;
      case OFFLINE:
        connectionHint.setText("两端打开蓝牙并完成配对，在手机开启后台接收。没有 Wi-Fi 也能传。");
    }
  }

  void draw() {
    device.setText(prefs.getString("name", "选择电脑") + "  ⌄");
    drawConnection();
    copy.setVisibility(Link.last.isEmpty() ? View.GONE : View.VISIBLE);
    stop.setText(Link.active ? "停止后台接收" : "开启后台接收");
    stop.setVisibility(prefs.contains("peer") ? View.VISIBLE : View.GONE);
    if (waiting && Link.mode != Link.Mode.OFFLINE) {
      waiting = false;
      send.setEnabled(true);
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
    waiting = false;
    send.setEnabled(true);
    Link.refresh = null;
    super.onPause();
  }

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
      send.postDelayed(
          () -> {
            if (waiting) {
              waiting = false;
              send.setEnabled(true);
              state.setText("未连上，请检查电脑端");
            }
          },
          20000);
      return;
    }
    if (!items.isEmpty() && !triedSystem && Link.mode == Link.Mode.BLUETOOTH) {
      send.setEnabled(false);
      new Thread(
              () -> {
                boolean large = largeBatch();
                runOnUiThread(
                    () -> {
                      send.setEnabled(true);
                      if (!hasWindowFocus() || isFinishing() || isDestroyed()) return;
                      if (Link.mode == Link.Mode.OFFLINE) {
                        state.setText("连接已断开，请重新发送");
                        return;
                      }
                      if (large && Link.mode == Link.Mode.BLUETOOTH && quickShare()) return;
                      sendDirect();
                    });
              },
              "File sizes")
          .start();
      return;
    }
    sendDirect();
  }

  private void sendDirect() {
    Intent i = new Intent(this, Link.class).setAction(Link.SEND);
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
    startService(i);
    if (sharing) finish();
    else if (!items.isEmpty()) recreate();
  }
}
