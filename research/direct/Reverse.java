package my.trans.direct;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.Arrays;

// The socket stays on an existing Wi-Fi network. Never change process routing.
final class Reverse {
  static void connect(Context ctx, byte[] offer, Fast link) throws Exception {
    if (offer.length != 39 || offer[0] != 1) throw new IOException("Invalid offer");
    InetAddress host = InetAddress.getByAddress(Arrays.copyOfRange(offer, 1, 5));
    int port = (offer[5] & 255) * 256 + (offer[6] & 255);
    if (!host.isSiteLocalAddress() || port == 0) throw new IOException("Invalid endpoint");
    ConnectivityManager cm = ctx.getSystemService(ConnectivityManager.class);
    for (Network network : cm.getAllNetworks()) {
      NetworkCapabilities caps = cm.getNetworkCapabilities(network);
      if (caps == null || !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
          || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue;
      Socket socket = network.getSocketFactory().createSocket();
      link.socket = socket;
      try {
        socket.connect(new InetSocketAddress(host, port), 3000);
        socket.setTcpNoDelay(true);
        socket.setSoTimeout(3000);
        System.arraycopy(offer, 7, link.key, 0, link.key.length);
        Wire wire = new Wire(socket.getInputStream(), socket.getOutputStream(), link.key);
        byte[] hello = wire.read();
        if (wire.type != Wire.HELLO || hello.length != 1 || hello[0] != 1)
          throw new IOException("Unexpected HELLO");
        socket.setSoTimeout(0);
        link.stream = wire;
        link.ready = true;
        wire.frame(Wire.HELLO, hello);
        return;
      } catch (Exception error) {
        link.ready = false;
        link.close();
        throw error;
      }
    }
    throw new IOException("No Wi-Fi");
  }
}
