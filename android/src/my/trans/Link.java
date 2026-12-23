package my.trans;

import android.app.*;
import android.bluetooth.*;
import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import android.os.*;
import android.provider.*;
import android.webkit.MimeTypeMap;
import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.*;

public class Link extends Service {
  enum Mode {
    OFFLINE(""), BLUETOOTH("蓝牙直连"), WIRELESS("无线加速"), USB("USB 直连");

    final String label;
    Mode(String label) { this.label = label; }
  }

  static volatile Mode mode = Mode.OFFLINE;
  static volatile String status = "未连接", last = "";
  static volatile boolean active;
  static volatile Runnable refresh;
  static final String SEND = "my.trans.SEND", COPY = "my.trans.COPY", STOP = "my.trans.STOP";
  volatile boolean stopped;
  volatile BluetoothServerSocket server;
  volatile BluetoothSocket peer;
  volatile Fast fast;
  volatile Wire wire;
  volatile CountDownLatch ack;
  final ExecutorService sender = Executors.newSingleThreadExecutor();
  final Handler main = new Handler(Looper.getMainLooper());
  NotificationManager notices;
  String address;

  static SharedPreferences prefs(Context ctx) {
    return ctx.getSharedPreferences("devices", MODE_PRIVATE);
  }

  static void update() {
    Runnable r = refresh;
    if (r != null) r.run();
  }

  PendingIntent open(String action) {
    return PendingIntent.getActivity(
        this,
        0,
        new Intent(this, COPY.equals(action) ? Copy.class : Main.class)
            .setAction(action)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE);
  }

  Notification notification(String s, boolean text) {
    Notification.Builder b =
        new Notification.Builder(this, text ? "inbox" : "link")
            .setSmallIcon(R.drawable.arrows)
            .setContentTitle(text ? "收到文字 · 点按复制" : "MyTrans")
            .setContentText(s)
            .setContentIntent(open(text ? COPY : "open"))
            .setOngoing(!text)
            .setOnlyAlertOnce(!text)
            .setAutoCancel(text)
            .setShowWhen(text)
            .setVisibility(Notification.VISIBILITY_PRIVATE);
    if (!text)
      b.addAction(
          new Notification.Action.Builder(
                  null,
                  "停止",
                  PendingIntent.getService(
                      this,
                      1,
                      new Intent(this, Link.class).setAction(STOP),
                      PendingIntent.FLAG_IMMUTABLE))
              .build());
    return b.build();
  }

  void show(String s) {
    if (stopped) return;
    status = s;
    main.post(
        () -> {
          if (!stopped) {
            update();
            notices.notify(1, notification(s, false));
          }
        });
  }

  public void onCreate() {
    notices = getSystemService(NotificationManager.class);
    notices.createNotificationChannel(
        new NotificationChannel("link", "连接状态", NotificationManager.IMPORTANCE_LOW));
    notices.createNotificationChannel(
        new NotificationChannel("inbox", "收到文字", NotificationManager.IMPORTANCE_DEFAULT));
    address = prefs(this).getString("peer", "");
    startForeground(1, notification("等待连接", false));
    active = true;
    new Thread(this::listen, "Bluetooth").start();
  }

  public int onStartCommand(Intent i, int flags, int id) {
    if (i != null && STOP.equals(i.getAction())) {
      prefs(this).edit().putBoolean("paused", true).apply();
      stopSelf();
      return START_NOT_STICKY;
    }
    if (i != null && SEND.equals(i.getAction())) {
      Wire initial = wire;
      sender.execute(
          () -> {
            Wire w = initial;
            try {
              if (w == null || wire != w) throw new IOException("尚未连接");
              long reused = 0;
              ClipData files = i.getClipData();
              if (files != null) {
                for (int j = 0; j < files.getItemCount(); j++) {
                  Uri uri = files.getItemAt(j).getUri();
                  try {
                    reused += send(w, uri, null);
                  } catch (IOException error) {
                    if (!w.interruptedWrite || stopped) throw error;
                    if (w == wire) disconnect();
                    show("连接中断 · 等待自动续传");
                    long deadline = SystemClock.elapsedRealtime() + 45000;
                    while (!stopped
                        && (wire == null || wire == w)
                        && SystemClock.elapsedRealtime() < deadline) Thread.sleep(150);
                    Wire next = wire;
                    if (stopped || next == null || next == w || !next.deltaEnabled) throw error;
                    w = next;
                    reused += send(w, uri, null);
                  }
                }
              } else send(w, null, i.getByteArrayExtra("text"));
              show("已发送" + reuseStatus(reused));
            } catch (Exception ex) {
              if (w != null && w == wire) disconnect();
              show("发送失败，请重新发送");
            }
          });
    }
    return START_NOT_STICKY;
  }

  void listen() {
    PartialFiles partials = new PartialFiles(this);
    partials.sweep(null, null);
    while (!stopped) {
      try (BluetoothServerSocket ss =
          getSystemService(BluetoothManager.class)
              .getAdapter()
              .listenUsingRfcommWithServiceRecord("MyTrans", Wire.ID)) {
        server = ss;
        if (stopped) return;
        show("等待电脑连接");
        while (!stopped) {
          try (BluetoothSocket s = ss.accept()) {
            BluetoothDevice remote = s.getRemoteDevice();
            if (!remote.getAddress().equals(address)
                || remote.getBondState() != BluetoothDevice.BOND_BONDED) continue;
            peer = s;
            if (stopped) return;
            try (Fast f = new Fast()) {
              fast = f;
              Wire bt = new Wire(s.getInputStream(), s.getOutputStream());
              byte[] request = bt.read();
              if (bt.type != Wire.HELLO || request.length != 2 || request[0] != 1)
                throw new IOException();
              boolean delta = (request[1] & Wire.CAP_DELTA) != 0;
              int channel = request[1] & ~Wire.CAP_DELTA;
              boolean usb = channel == 2;
              byte[] offer =
                  (usb || (channel == 1 && prefs(this).getBoolean("fast", true)))
                      ? f.offer(this, usb)
                      : new byte[] {1};
              if (delta) {
                offer = Arrays.copyOf(offer, offer.length + 1);
                offer[offer.length - 1] = 1;
              }
              bt.frame(Wire.HELLO, offer);
              byte[] reply = bt.read();
              if (bt.type != Wire.HELLO || reply.length != 2 || reply[0] != 1)
                throw new IOException("版本不兼容");
              boolean accelerated = reply[1] == 1 && f.ready;
              if (accelerated) {
                new Thread(
                        () -> {
                          try {
                            bt.in.read();
                          } catch (Exception ignored) {
                          } finally {
                            f.close();
                          }
                        },
                        "Bluetooth monitor")
                    .start();
              } else f.close();
              mode = accelerated ? (usb ? Mode.USB : Mode.WIRELESS) : Mode.BLUETOOTH;
              Wire connected = accelerated ? f.stream : bt;
              connected.deltaEnabled = delta;
              wire = connected;
              show("已连接");
              receive(wire, partials);
            } finally {
              Wire old = wire;
              wire = null;
              if (old != null) old.disconnected();
              mode = Mode.OFFLINE;
              peer = null;
              CountDownLatch a = ack;
              if (a != null) a.countDown();
            }
          } catch (Exception e) {
            if (ss != server || stopped) return;
            show("连接中断 · 等待重连");
            break;
          }
        }
      } catch (Exception e) {
        show("请开启蓝牙和附近设备权限");
      }
      SystemClock.sleep(1200);
    }
  }

  String reuseStatus(long n) {
    if (n == 0) return "";
    return " · 已复用 " + android.text.format.Formatter.formatShortFileSize(this, n);
  }

  long send(Wire w, Uri u, byte[] text) throws Exception {
    if (w != wire) throw new IOException();
    String name = null;
    long len = -1;
    InputStream stream;
    if (u == null) {
      byte[] b = text;
      if (b.length > Wire.TEXT_LIMIT) throw new IOException();
      stream = new ByteArrayInputStream(b);
      len = b.length;
    } else {
      if (!"content".equals(u.getScheme())) throw new IOException();
      try (Cursor c =
          getContentResolver()
              .query(
                  u,
                  new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE},
                  null,
                  null,
                  null)) {
        if (c != null && c.moveToFirst()) {
          name = c.getString(0);
          if (!c.isNull(1)) len = c.getLong(1);
        }
      }
      if (name == null || name.isEmpty()) name = "MyTrans.bin";
      stream = new BufferedInputStream(getContentResolver().openInputStream(u), 262144);
    }
    final long size = len;
    CountDownLatch done = new CountDownLatch(1);
    ack = done;
    show("正在发送");
    long reused;
    try (InputStream in = stream) {
      reused = w.send(name, len, in, n -> progress("发送", n, size));
    }
    if (!done.await(45, TimeUnit.SECONDS) || wire != w) throw new IOException();
    ack = null;
    return reused;
  }

  long lastProgress;

  void progress(String verb, long n, long total) {
    long now = SystemClock.elapsedRealtime();
    if (now - lastProgress > 350) {
      lastProgress = now;
      show("正在" + verb + " · " + (total > 0 ? (100 * n / total) + "%" : n / 1024 + " KB"));
    }
  }

  void receive(Wire w, PartialFiles partials) throws Exception {
    ContentResolver cr = getContentResolver();
    Uri pending = null;
    String transferKey = null;
    boolean recoverable = false;
    OutputStream dst = null;
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    long count = 0, size = 0, reused = 0;
    boolean text = false;
    String name = "";
    try (PreviousFile previous = new PreviousFile()) {
      while (!stopped) {
        byte[] b = w.read();
        if (w.type == Wire.PACKED) {
          b = BlockCodec.decode(b);
          w.type = Wire.CHUNK;
        } else if (w.type == Wire.REFERENCE) {
          if (dst == null || text || b.length != 4) throw new IOException("无效的文件引用");
          int length = ByteBuffer.wrap(b).getInt();
          if (length != Math.min(Delta.BLOCK_SIZE, size - count)) throw new IOException("无效的块长度");
          b = previous.read(count, length);
          reused += length;
          w.type = Wire.CHUNK;
        }
        switch (w.type) {
          case Wire.MANIFEST:
            w.acceptManifest(b);
            break;
          case Wire.ACK:
            CountDownLatch a = ack;
            if (a != null) a.countDown();
            break;
          case Wire.DELTA:
          case Wire.FILE:
          case Wire.TEXT:
            if (dst != null || b.length < 8 || b.length > 1024) throw new IOException();
            size = ByteBuffer.wrap(b).getLong();
            if (w.type == Wire.DELTA && !w.canDelta(size)) throw new IOException("不支持增量传输");
            reused = 0;
            count = 0;
            recoverable = false;
            transferKey = null;
            hash.reset();
            text = w.type == Wire.TEXT;
            if (text) dst = new ByteArrayOutputStream();
            else {
              name =
                  new String(b, 8, b.length - 8, StandardCharsets.UTF_8)
                      .replace('/', '_')
                      .replace('\\', '_');
              if (name.isEmpty() || name.startsWith(".")) name = "MyTrans" + name;
              String ext = name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
              String mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext);
              boolean image = mime != null && mime.startsWith("image/");
              String folder = (image ? "Pictures" : "Download") + "/MyTrans/";
              Uri collection =
                  image
                      ? MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                      : MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY);
              if (w.type == Wire.DELTA) {
                transferKey = PartialFiles.key(address, size, name);
                Uri partial = partials.sweep(transferKey, null);
                byte[] manifest = previous.find(this, collection, folder, name, partial);
                w.frame(Wire.MANIFEST, manifest);
              }
              ContentValues v = new ContentValues();
              v.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
              v.put(
                  MediaStore.MediaColumns.MIME_TYPE,
                  mime == null ? "application/octet-stream" : mime);
              v.put(MediaStore.MediaColumns.RELATIVE_PATH, folder);
              v.put(MediaStore.MediaColumns.IS_PENDING, 1);
              pending = cr.insert(collection, v);
              if (pending == null) throw new IOException();
              if (transferKey != null) {
                partials.track(pending, transferKey);
                recoverable = true;
              }
              dst = cr.openOutputStream(pending);
              if (dst == null) throw new IOException();
            }
            break;
          case Wire.CHUNK:
            count += b.length;
            if (dst == null || (size >= 0 && count > size) || (text && count > Wire.TEXT_LIMIT))
              throw new IOException();
            hash.update(b);
            dst.write(b);
            progress("接收", count, size);
            break;
          case Wire.END:
            recoverable = false;
            if (dst == null
                || (size >= 0 && count != size)
                || !MessageDigest.isEqual(hash.digest(), b)) throw new IOException();
            previous.close();
            dst.close();
            if (text) {
              last = ((ByteArrayOutputStream) dst).toString("UTF-8");
              notices.notify(2, notification("打开 MyTrans 复制到剪贴板", true));
              show("已收到文字");
            } else {
              ContentValues v = new ContentValues();
              v.put(MediaStore.MediaColumns.IS_PENDING, 0);
              if (cr.update(pending, v, null, null) != 1) throw new IOException();
              pending = null;
              if (transferKey != null) partials.sweep(null, transferKey);
              show("已保存 · " + name + reuseStatus(reused));
            }
            dst = null;
            w.frame(Wire.ACK, new byte[0]);
            break;
          default:
            throw new IOException();
        }
      }
    } finally {
      if (dst != null)
        try {
          dst.close();
        } catch (IOException ignored) {
        }
      if (pending != null) {
        if (!recoverable) partials.discard(pending);
        if (transferKey != null) partials.sweep(null, null);
      }
    }
  }

  void disconnect() {
    try {
      if (peer != null) peer.close();
    } catch (Exception ignored) {
    }
    if (fast != null) fast.close();
  }

  public void onDestroy() {
    stopped = true;
    active = false;
    status = "已停止";
    mode = Mode.OFFLINE;
    disconnect();
    try {
      if (server != null) server.close();
    } catch (Exception ignored) {
    }
    sender.shutdownNow();
    update();
    super.onDestroy();
  }

  public IBinder onBind(Intent i) {
    return null;
  }
}
