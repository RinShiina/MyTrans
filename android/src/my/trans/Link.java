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
  static volatile Session session;
  private volatile Session connection;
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

  static Intent restoreIntent(Context context, Session current) {
    return new Intent(context, Link.class).setAction(RESTORE).setIdentifier(current.id);
  }

  boolean canOpenPeer() {
    return prefs(this).getBoolean("fast", true)
        && Main.peerPanel().resolveActivity(getPackageManager()) != null;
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
    Session current = session;
    if (!text && current != null && current.waitingForPanel && !current.sending) {
      b.setContentIntent(PendingIntent.getActivity(this, 4, Main.peerPanel(),
          PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
    }
    if (!text && current != null && current.temporary)
      b.addAction(new Notification.Action.Builder(null, current.probing ? "取消" : "恢复原网络",
          PendingIntent.getService(this, 3, restoreIntent(this, current),
              PendingIntent.FLAG_IMMUTABLE)).build());
    else if (!text)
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

  // A share target has already returned to the originating app by this point.
  void feedback(String message) {
    show(message);
    main.post(() -> {
      if (!stopped) android.widget.Toast.makeText(this, message, android.widget.Toast.LENGTH_SHORT).show();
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

  static final String RESTORE = "my.trans.RESTORE", RECHECK = "my.trans.RECHECK";

  public int onStartCommand(Intent i, int flags, int id) {
    String action = i == null ? null : i.getAction();
    Session initial = session;
    if (STOP.equals(action)) {
      prefs(this).edit().putBoolean("paused", true).apply();
      stopSelf();
    } else if (RESTORE.equals(action)) {
      if (initial != null && initial.temporary && initial.id.equals(i.getIdentifier())) {
        initial.cancelled = true;
        show("正在停止传输，Mac 将尝试恢复网络");
        initial.disconnect();
      }
    } else if (RECHECK.equals(action)) {
      if (initial != null) initial.refreshCapability();
    } else if (SEND.equals(action)) {
      if (initial == null || initial.temporary || !initial.queued
          || !initial.id.equals(i.getStringExtra("session"))) feedback("请等当前连接就绪后重新发送");
      else sender.execute(() -> sendBatch(initial, i));
    }
    return START_NOT_STICKY;
  }

  void sendBatch(Session initial, Intent intent) {
    Session current = initial;
    try {
      if (stopped || session != initial || initial.temporary) {
        initial.queued = false;
        feedback("连接已变化，请重新发送");
        return;
      }
      ClipData files = intent.getClipData();
      int choice = files == null ? Session.NORMAL : intent.getIntExtra("direct", Session.NORMAL);
      Wire w = current.beginSend(choice);
      if (w == null) return;
      long reused = 0;
      if (files != null) {
        for (int j = 0; j < files.getItemCount(); j++) {
          Uri uri = files.getItemAt(j).getUri();
          try {
            reused += send(w, uri, null);
          } catch (IOException error) {
            // Never rejoin an ephemeral network automatically after interruption.
            if (current.temporary || !w.interruptedWrite || stopped) throw error;
            current.disconnect();
            show("连接中断 · 等待自动续传");
            long deadline = SystemClock.elapsedRealtime() + 45000;
            while (!stopped && (session == null || session == current)
                && SystemClock.elapsedRealtime() < deadline) Thread.sleep(150);
            Session next = session;
            if (stopped || next == null || next == current || next.temporary
                || !next.wire.deltaEnabled) throw error;
            w = next.beginSend(Session.NORMAL);
            if (w == null) return;
            current = next;
            reused += send(w, uri, null);
          }
        }
      } else send(w, null, intent.getByteArrayExtra("text"));
      current.finishSend();
      show("已发送" + reuseStatus(reused));
    } catch (Exception ex) {
      if (current.sending) current.disconnect();
      if (current.finished) show("已发送");
      else if (!current.cancelled)
        feedback(current.temporary ? "临时传输中断，请重新选择文件" : "发送失败，请重新发送");
    } finally {
      current.refreshCapability();
    }
  }

  synchronized void connected(Session next) throws IOException {
    if (stopped || next != connection || next.mode() == Mode.OFFLINE) throw new IOException();
    session = next;
    mode = next.mode();
    show("已连接");
  }

  void listen() {
    PartialFiles partials = new PartialFiles(this);
    partials.sweep(null, null);
    DirectGroup.recover(this);
    while (!stopped) {
      try (BluetoothServerSocket ss =
          getSystemService(BluetoothManager.class)
              .getAdapter()
              .listenUsingRfcommWithServiceRecord("MyTrans", Wire.ID)) {
        server = ss;
        if (stopped) return;
        show("等待电脑连接");
        while (!stopped) {
          BluetoothSocket accepted = ss.accept();
          try (BluetoothSocket s = accepted) {
            BluetoothDevice remote = s.getRemoteDevice();
            if (!remote.getAddress().equals(address)
                || remote.getBondState() != BluetoothDevice.BOND_BONDED) continue;
            peer = s;
            if (stopped) return;
            try (Session next = new Session(this, s)) {
              connection = next;
              next.negotiate();
              connected(next);
              next.refreshCapability();
              try {
                receive(next, partials);
              } finally {
                if (session == next) {
                  session = null;
                  mode = Mode.OFFLINE;
                }
                if (next.cancelled) show("已停止传输，Mac 将尝试恢复网络");
                else if (!next.finished) show(next.temporary
                    ? "临时传输中断，请重新选择文件" : "连接中断 · 等待重连");
                else show(status);
              }
            } finally {
              connection = null;
              peer = null;
            }
          } catch (Exception e) {
            // A failed or cancelled session must not publish a new RFCOMM channel.
            if (stopped) return;
            SystemClock.sleep(150);
          }
        }
      } catch (Exception e) {
        show("请开启蓝牙和附近设备权限");
      }
      if (!stopped) SystemClock.sleep(1200);
    }
  }

  String reuseStatus(long n) {
    if (n == 0) return "";
    return " · 已复用 " + android.text.format.Formatter.formatShortFileSize(this, n);
  }

  long send(Wire w, Uri u, byte[] text) throws Exception {
    Session owner = session;
    if (owner == null || owner.wire != w) throw new IOException();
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
    long reused;
    try (InputStream in = stream) {
      CompletableFuture<Void> done = owner.expectAck();
      show("正在发送");
      reused = w.send(name, len, in, n -> progress("发送", n, size));
      done.get(Wire.ackWait(reused), TimeUnit.SECONDS);
    }
    return reused;
  }

  long lastProgress;

  void progress(String verb, long n, long total) {
    long now = SystemClock.elapsedRealtime();
    if (now - lastProgress > 350) {
      lastProgress = now;
      Session current = connection;
      if (current != null && current.temporary) current.touch();
      show("正在" + verb + " · " + (total > 0 ? (100 * n / total) + "%" : n / 1024 + " KB"));
    }
  }

  void receive(Session current, PartialFiles partials) throws Exception {
    Wire w = current.wire;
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
          if (length != Math.min(Delta.blockFor(size), size - count)) throw new IOException("无效的块长度");
          b = previous.read(count, length);
          reused += length;
          w.type = Wire.CHUNK;
        }
        switch (w.type) {
          case Session.BEGIN:
          case Session.SELECT:
            current.control(w.type, b);
            w = current.wire;
            break;
          case Session.FINISH:
            current.receivedFinish(b);
            return;
          case Wire.MANIFEST:
            w.acceptManifest(b);
            break;
          case Wire.ACK:
            current.confirm(b);
            break;
          case Wire.DELTA:
          case Wire.FILE:
          case Wire.TEXT:
            if (dst != null || b.length < 8 || b.length > 1024) throw new IOException();
            current.beginReceive();
            size = ByteBuffer.wrap(b).getLong();
            if (size < -1 || (w.type == Wire.TEXT && size > Wire.TEXT_LIMIT)) throw new IOException();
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
                byte[] manifest = previous.find(this, collection, folder, name, partial, size, current::isClosing);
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
            current.endReceive();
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
    Session now = connection;
    if (now != null) now.disconnect();
  }

  public synchronized void onDestroy() {
    stopped = true;
    active = false;
    session = null;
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
