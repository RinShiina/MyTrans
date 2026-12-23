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
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.*;

public class Link extends Service {
  static volatile String status = "未连接", last = "", mode = "";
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
      Wire w = wire;
      sender.execute(
          () -> {
            try {
              if (w == null || wire != w) throw new IOException("尚未连接");
              ClipData files = i.getClipData();
              if (files != null) {
                for (int j = 0; j < files.getItemCount(); j++)
                  send(w, files.getItemAt(j).getUri(), null);
              } else send(w, null, i.getByteArrayExtra("text"));
              show("已发送");
            } catch (Exception ex) {
              if (w != null && w == wire) disconnect();
              show("发送失败，请重新发送");
            }
          });
    }
    return START_NOT_STICKY;
  }

  void listen() {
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
              boolean usb = request[1] == 2;
              bt.frame(
                  Wire.HELLO,
                  (usb || (request[1] == 1 && prefs(this).getBoolean("fast", true)))
                      ? f.offer(this, usb)
                      : new byte[] {1});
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
              mode = accelerated ? (usb ? "USB 直连" : "Wi-Fi 加速") : "蓝牙直连";
              wire = accelerated ? f.stream : bt;
              show("已连接");
              receive(wire);
            } finally {
              wire = null;
              mode = "";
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

  void send(Wire w, Uri u, byte[] text) throws Exception {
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
    try (InputStream in = stream) {
      w.send(name, len, in, n -> progress("发送", n, size));
    }
    if (!done.await(45, TimeUnit.SECONDS) || wire != w) throw new IOException();
    ack = null;
  }

  long lastProgress;

  void progress(String verb, long n, long total) {
    long now = SystemClock.elapsedRealtime();
    if (now - lastProgress > 350) {
      lastProgress = now;
      show("正在" + verb + " · " + (total > 0 ? (100 * n / total) + "%" : n / 1024 + " KB"));
    }
  }

  void receive(Wire w) throws Exception {
    ContentResolver cr = getContentResolver();
    Uri pending = null;
    OutputStream dst = null;
    MessageDigest hash = MessageDigest.getInstance("SHA-256");
    long count = 0, size = 0;
    boolean text = false;
    String name = "";
    try {
      while (!stopped) {
        byte[] b = w.read();
        if (w.type == 6) {
          b = BlockCodec.decode(b);
          w.type = Wire.CHUNK;
        }
        switch (w.type) {
          case Wire.ACK:
            CountDownLatch a = ack;
            if (a != null) a.countDown();
            break;
          case Wire.FILE:
          case Wire.TEXT:
            if (dst != null || b.length < 8 || b.length > 1024) throw new IOException();
            size = java.nio.ByteBuffer.wrap(b).getLong();
            count = 0;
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
              ContentValues v = new ContentValues();
              v.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
              v.put(
                  MediaStore.MediaColumns.MIME_TYPE,
                  mime == null ? "application/octet-stream" : mime);
              v.put(
                  MediaStore.MediaColumns.RELATIVE_PATH,
                  (image ? "Pictures" : "Download") + "/MyTrans");
              v.put(MediaStore.MediaColumns.IS_PENDING, 1);
              pending =
                  cr.insert(
                      image
                          ? MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                          : MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                      v);
              if (pending == null) throw new IOException();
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
            if (dst == null
                || (size >= 0 && count != size)
                || !MessageDigest.isEqual(hash.digest(), b)) throw new IOException();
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
              show("已保存 · " + name);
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
      if (pending != null) cr.delete(pending, null, null);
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
    mode = "";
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
