package cc.huevia.sharedapp;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import java.net.InetAddress;
import java.util.*;

/** Bounded Bonjour browsing. No PTP packets, Wi-Fi joins, or camera cancellation. */
final class NativeCameraDiscovery implements AutoCloseable {
    private final NsdManager manager;
    private final PhoneHotspotNetwork route;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final MethodChannel channel;
    private final Context context;
    private Search active;

    NativeCameraDiscovery(Context context, BinaryMessenger messenger) {
        this.context=context.getApplicationContext();
        manager = (NsdManager) context.getSystemService(Context.NSD_SERVICE);
        route = new PhoneHotspotNetwork(context);
        channel = new MethodChannel(messenger, "cc.huevia/camera-discovery");
        channel.setMethodCallHandler((call, reply) -> {
            String id = call.argument("request");
            if (id == null || id.isEmpty() || id.length() > 128) {
                reply.error("INVALID_ARGUMENT", "搜索标识无效。", null); return;
            }
            if (call.method.equals("cancel")) {
                if (active != null && active.id.equals(id)) finish(active, null);
                reply.success(null); return;
            }
            if (!call.method.equals("search")) { reply.notImplemented(); return; }
            if (active != null) finish(active, null);
            if (manager == null) { reply.error("UNAVAILABLE", "系统暂不可用，请在高级设置中手动连接。", null); return; }
            Search search = new Search(id, reply);
            active = search;
            search.mdns=new CameraMdnsSearch(this.context,route,camera -> main.post(() -> {
                if(active==search)search.cameras.put("mdns:"+camera.get("host")+":"+camera.get("port"),camera);
            }));
            main.postDelayed(search.deadline, 8000);
            try { manager.discoverServices("_ptp._tcp.", NsdManager.PROTOCOL_DNS_SD, search); }
            catch (RuntimeException failure) { /* Downstream-interface discovery remains active. */ }
        });
    }

    private final class Search implements NsdManager.DiscoveryListener {
        final String id;
        final MethodChannel.Result reply;
        final Map<String, Object> cameras = new LinkedHashMap<>();
        final ArrayDeque<NsdServiceInfo> queue = new ArrayDeque<>();
        final Set<String> seen = new HashSet<>();
        final Runnable deadline = () -> finish(this, null);
        boolean resolving;
        CameraMdnsSearch mdns;
        Search(String id, MethodChannel.Result reply) { this.id = id; this.reply = reply; }
        public void onDiscoveryStarted(String type) {}
        public void onDiscoveryStopped(String type) {}
        public void onStartDiscoveryFailed(String type, int code) { /* Try the independent local-interface browser. */ }
        public void onStopDiscoveryFailed(String type, int code) {}
        public void onServiceFound(NsdServiceInfo service) { main.post(() -> {
            if (active != this || seen.size() >= 32 || !seen.add(service.getServiceName())) return;
            queue.add(service); resolveNext(this);
        }); }
        public void onServiceLost(NsdServiceInfo service) { main.post(() -> {
            cameras.remove(service.getServiceName());
            seen.remove(service.getServiceName());
            queue.removeIf(item -> item.getServiceName().equals(service.getServiceName()));
        }); }
    }

    @SuppressWarnings("deprecation")
    private void resolveNext(Search search) {
        if (active != search || search.resolving || search.queue.isEmpty()) return;
        NsdServiceInfo next = search.queue.remove();
        search.resolving = true;
        try { manager.resolveService(next, new NsdManager.ResolveListener() {
            public void onResolveFailed(NsdServiceInfo info, int code) { main.post(() -> {
                search.resolving = false; resolveNext(search);
            }); }
            public void onServiceResolved(NsdServiceInfo info) { main.post(() -> {
                if (active != search) return;
                search.resolving = false;
                InetAddress host = info.getHost();
                if (host != null && PhoneHotspotNetwork.localIpv4(host) && search.seen.contains(info.getServiceName())
                        && info.getPort() > 0 && info.getPort() <= 65535) {
                    try {
                        route.source(host);
                        Map<String, Object> camera = new LinkedHashMap<>();
                        camera.put("name", info.getServiceName());
                        camera.put("host", host.getHostAddress());
                        camera.put("port", info.getPort());
                        camera.put("source", "bonjour");
                        search.cameras.put(info.getServiceName(), camera);
                    } catch (Exception unavailable) { /* Not on a local camera route. */ }
                }
                resolveNext(search);
            }); }
        }); } catch (RuntimeException unavailable) { search.resolving = false; resolveNext(search); }
    }

    private void finish(Search search, String error) {
        if (active != search) return;
        active = null;
        main.removeCallbacks(search.deadline);
        search.queue.clear();
        if(search.mdns!=null)search.mdns.close();
        try { manager.stopServiceDiscovery(search); } catch (RuntimeException ignored) {}
        if (error == null) search.reply.success(new ArrayList<>(search.cameras.values()));
        else search.reply.error("DISCOVERY_FAILED", error, null);
    }

    @Override public void close() {
        if (active != null) finish(active, null);
        channel.setMethodCallHandler(null);
    }
}
