package cc.huevia.sharedapp;

import android.content.Context;
import android.net.wifi.WifiManager;
import cc.huevia.shared.PtpMdnsRecords;
import java.net.*;
import java.util.*;
import java.util.function.Consumer;

/** Some Android NSD implementations omit downstream AP interfaces. Browse those explicitly. */
final class CameraMdnsSearch implements AutoCloseable {
    private volatile boolean closed;
    private volatile MulticastSocket socket;
    CameraMdnsSearch(Context context,PhoneHotspotNetwork route,Consumer<Map<String,Object>> found) {
        Thread worker=new Thread(()->run(context,route,found),"camera-hotspot-mdns");worker.setDaemon(true);worker.start();
    }
    private void run(Context context,PhoneHotspotNetwork route,Consumer<Map<String,Object>> found){
        WifiManager.MulticastLock lock=null;
        try{
            WifiManager wifi=(WifiManager)context.getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if(wifi!=null){lock=wifi.createMulticastLock("huevia-camera-discovery");lock.setReferenceCounted(false);lock.acquire();}
            MulticastSocket browse=new MulticastSocket(null);
            synchronized(this){if(closed){browse.close();return;}socket=browse;}
            browse.setReuseAddress(true);browse.bind(new InetSocketAddress(5353));browse.setSoTimeout(250);browse.setTimeToLive(255);
            InetSocketAddress group=new InetSocketAddress("224.0.0.251",5353);
            List<NetworkInterface> networks=new ArrayList<>();
            Enumeration<NetworkInterface> all=NetworkInterface.getNetworkInterfaces();
            while(all!=null&&all.hasMoreElements()){
                NetworkInterface nic=all.nextElement();
                if(!nic.isUp()||nic.isLoopback()||!nic.supportsMulticast()||!nic.getName().matches("(?i)(wlan|swlan|ap|softap|br|bridge|en|wifi).*"))continue;
                try{browse.joinGroup(group,nic);networks.add(nic);}catch(Exception unsupported){}
            }
            if(networks.isEmpty())return;
            PtpMdnsRecords records=new PtpMdnsRecords();
            long deadline=System.nanoTime()+8_000_000_000L,nextQuery=0;
            byte[] bytes=new byte[9000];Set<String> delivered=new HashSet<>();
            while(!closed&&System.nanoTime()<deadline){
                long now=System.nanoTime()/1_000_000L;
                if(now>=nextQuery){
                    for(NetworkInterface nic:networks){
                        try{browse.setNetworkInterface(nic);for(byte[] query:records.queries(now))if(query.length>0)browse.send(new DatagramPacket(query,query.length,group));}catch(Exception unavailable){}
                    }
                    nextQuery=now+1500;
                }
                DatagramPacket packet=new DatagramPacket(bytes,bytes.length);
                try{browse.receive(packet);}catch(SocketTimeoutException waiting){continue;}
                if(!PhoneHotspotNetwork.localIpv4(packet.getAddress()))continue;
                records.accept(bytes,packet.getLength(),now);
                for(Map<String,Object> camera:records.cameras(now)){
                    String host=(String)camera.get("host");
                    try{route.source(InetAddress.getByName(host));}catch(Exception wrongRoute){continue;}
                    if(delivered.add(host+":"+camera.get("port"))&&!closed)found.accept(camera);
                }
            }
        }catch(Exception unavailable){/* NSD remains the independent primary browser. */}
        finally{
            MulticastSocket old=socket;if(old!=null)old.close();
            if(lock!=null&&lock.isHeld())lock.release();
        }
    }
    @Override public synchronized void close(){closed=true;if(socket!=null)socket.close();}
}
