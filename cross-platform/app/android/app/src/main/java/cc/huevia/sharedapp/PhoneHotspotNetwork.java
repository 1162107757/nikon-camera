package cc.huevia.sharedapp;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import cc.huevia.album.PtpIpClient;
import java.io.IOException;
import java.net.*;
import java.util.*;

/** Only the new phone-hotspot route uses a local source; never binds the process. */
final class PhoneHotspotNetwork {
    private final ConnectivityManager connectivity;

    PhoneHotspotNetwork(Context context) {
        connectivity = (ConnectivityManager) context.getSystemService(Context.CONNECTIVITY_SERVICE);
    }

    static boolean localIpv4(InetAddress address) {
        if (!(address instanceof Inet4Address)) return false;
        byte[] b = address.getAddress();
        int a = b[0] & 255, c = b[1] & 255;
        return a == 10 || a == 192 && c == 168 || a == 172 && c >= 16 && c <= 31 || a == 169 && c == 254;
    }

    InetAddress source(InetAddress target) throws IOException {
        if (!localIpv4(target)) throw new IOException("请填写相机的本地 IPv4 地址。");
        Set<String> excluded = new HashSet<>();
        if (connectivity != null) for (android.net.Network network : connectivity.getAllNetworks()) {
            NetworkCapabilities caps = connectivity.getNetworkCapabilities(network);
            android.net.LinkProperties link = connectivity.getLinkProperties(network);
            if (caps != null && link != null && (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
                    || caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN))) excluded.add(link.getInterfaceName());
        }
        InetAddress selected = null;
        int selectedPrefix = -1;
        Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces != null && interfaces.hasMoreElements()) {
            NetworkInterface nic = interfaces.nextElement();
            String name = nic.getName();
            if (!nic.isUp() || nic.isLoopback() || nic.isPointToPoint() || excluded.contains(name)
                    || !name.matches("(?i)(wlan|swlan|ap|softap|br|bridge|en|wifi).*")) continue;
            for (InterfaceAddress row : nic.getInterfaceAddresses()) {
                InetAddress local = row.getAddress();
                int prefix = row.getNetworkPrefixLength();
                if (!localIpv4(local) || prefix < 8 || prefix > 30) continue;
                byte[] a = local.getAddress(), b = target.getAddress();
                int remaining = prefix;
                boolean same = true;
                for (int i = 0; i < 4 && remaining > 0; i++, remaining -= 8) {
                    int mask = (255 << (8 - Math.min(8, remaining))) & 255;
                    if ((a[i] & mask) != (b[i] & mask)) { same = false; break; }
                }
                if (!same) continue;
                if (local.equals(target)) throw new IOException("请填写相机地址，不能使用手机自身的地址。");
                if (prefix > selectedPrefix) { selected = local; selectedPrefix = prefix; }
                else if (prefix == selectedPrefix && !local.equals(selected))
                    throw new IOException("存在重叠的本地网络，请关闭其他热点或网络共享后重试。");
            }
        }
        if (selected == null) throw new IOException("找不到通往相机的手机热点通道，请确认相机已加入手机热点。");
        return selected;
    }

    PtpIpClient.SocketConnector connector(String expectedHost, int expectedPort) throws IOException {
        // Numeric local addresses only: a hostname must never resolve over cellular.
        if (!expectedHost.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}")) throw new IOException("相机 IP 地址无效。");
        InetAddress target = InetAddress.getByName(expectedHost);
        source(target);
        return (host, port, timeout) -> {
            if (!host.equals(expectedHost) || port != expectedPort) throw new IOException("相机连接目标已改变。");
            InetAddress local = source(target);
            Socket socket = new Socket();
            try {
                socket.bind(new InetSocketAddress(local, 0));
                socket.setKeepAlive(true);
                socket.setTcpNoDelay(true);
                socket.connect(new InetSocketAddress(target, port), timeout);
                return socket;
            } catch (IOException | RuntimeException failure) {
                try { socket.close(); } catch (IOException ignored) {}
                throw failure;
            }
        };
    }
}
