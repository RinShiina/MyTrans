package my.trans;

import android.content.Context;
import android.net.*;
import java.io.*;
import java.net.*;
import java.security.SecureRandom;

final class Fast implements Closeable {
  private static final String PEER_INTERFACE = "mosey0";
  final byte[] key = new byte[32];
  ServerSocket listener;
  volatile Socket socket;
  volatile boolean ready;
  private boolean closed;

  static Inet6Address localV6(String name) {
    if (name == null) return null;
    try {
      NetworkInterface nic = NetworkInterface.getByName(name);
      if (nic != null) {
        for (InetAddress ip : java.util.Collections.list(nic.getInetAddresses())) {
          if (ip instanceof Inet6Address && ip.isLinkLocalAddress()) return (Inet6Address) ip;
        }
      }
    } catch (SocketException | RuntimeException ignored) {
    }
    return null;
  }

  static boolean peerReady() { return localV6(PEER_INTERFACE) != null; }

  byte[] offerPeer() {
    return offer(localV6(PEER_INTERFACE));
  }

  byte[] offerV6(Context ctx) {
    try {
      ConnectivityManager cm = ctx.getSystemService(ConnectivityManager.class);
      for (Network n : cm.getAllNetworks()) {
        NetworkCapabilities caps = cm.getNetworkCapabilities(n);
        if (caps == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
            || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue;
        LinkProperties p = cm.getLinkProperties(n);
        if (p == null || PEER_INTERFACE.equals(p.getInterfaceName())) continue;
        InetAddress ip = localV6(p.getInterfaceName());
        if (ip != null) return offer(ip);
      }
    } catch (RuntimeException ignored) {
    }
    return new byte[] {1};
  }

  InetAddress wifi(Context ctx) {
    ConnectivityManager cm = ctx.getSystemService(ConnectivityManager.class);
    for (Network network : cm.getAllNetworks()) {
      NetworkCapabilities cap = cm.getNetworkCapabilities(network);
      if (cap == null || !cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
          || !cap.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue;
      LinkProperties props = cm.getLinkProperties(network);
      if (props == null) continue;
      for (LinkAddress a : props.getLinkAddresses()) {
        InetAddress ip = a.getAddress();
        if (ip instanceof Inet4Address && ip.isSiteLocalAddress()) return ip;
      }
    }
    return null;
  }

  byte[] offer(Context ctx, boolean usb) {
    try {
      InetAddress ip = usb ? InetAddress.getByName("127.0.0.1") : wifi(ctx);
      return offer(ip);
    } catch (IOException | RuntimeException ignored) {
      return new byte[] {1};
    }
  }

  synchronized byte[] offer(InetAddress ip) {
    if (closed) return new byte[] {1};
    if (!(ip instanceof Inet4Address) && !(ip instanceof Inet6Address && ip.isLinkLocalAddress()))
      return new byte[] {1};
    try {
      listener = new ServerSocket(0, 1, ip);
      new SecureRandom().nextBytes(key);
      ByteArrayOutputStream info = new ByteArrayOutputStream();
      info.write(1);
      info.write(ip.getAddress());
      new DataOutputStream(info).writeShort(listener.getLocalPort());
      info.write(key);
      new Thread(this::accept, "Fast link").start();
      return info.toByteArray();
    } catch (Exception ignored) {
      close();
    }
    return new byte[] {1};
  }

  void accept() {
    try {
      Socket s = listener.accept();
      synchronized (this) {
        if (closed) { s.close(); return; }
        socket = s;
      }
      s.setTcpNoDelay(true);
      s.setSoTimeout(4500);
      Wire w = new Wire(s.getInputStream(), s.getOutputStream(), key);
      byte[] b = w.read();
      if (w.type != Wire.HELLO || b.length != 1 || b[0] != 1) throw new IOException();
      s.setSoTimeout(0);
      synchronized (this) {
        if (closed) return;
        stream = w;
        ready = true;
      }
      w.frame(Wire.HELLO, b);
    } catch (Exception e) {
      close();
    } finally {
      try {
        listener.close();
      } catch (Exception ignored) {
      }
    }
  }

  Wire stream;

  public synchronized void close() {
    closed = true;
    ready = false;
    try {
      if (listener != null) listener.close();
    } catch (IOException ignored) {
    }
    try {
      if (socket != null) socket.close();
    } catch (IOException ignored) {
    }
  }
}
