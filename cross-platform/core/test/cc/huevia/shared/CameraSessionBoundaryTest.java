package cc.huevia.shared;

import cc.huevia.album.PtpIpClient;
import cc.huevia.album.PhotoCameraClient;
import cc.huevia.library.SharedJson;
import cc.huevia.ptp.PtpObjectInfo;
import cc.huevia.ptp.PtpResponseException;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicBoolean;

/** Runs the real PTP/IP state machine against bounded synthetic socket bytes. */
public final class CameraSessionBoundaryTest {
    private static int checks;
    private static void yes(boolean value){checks++;if(!value)throw new AssertionError("Camera ownership "+checks);}
    private interface Action{void run()throws Exception;}
    private static Throwable rejects(Action action)throws Exception{try{action.run();throw new AssertionError("Expected camera refusal");}catch(IOException expected){checks++;return expected;}}
    public static void main(String[] args)throws Exception{Path root=Paths.get(args[0]);Files.createDirectories(root);run(root);}
    static int run(Path temporary)throws Exception {
        checks=0;File root=temporary.resolve("camera-session-ownership").toFile();yes(root.mkdirs());
        // A correctly constructed standalone slot client must reach the connector.
        int[] connects={0};IOException sentinel=new IOException("Expected connector fixture refusal");
        Throwable failure=rejects(()->SharedSlots.wifi((h,p,t)->{connects[0]++;throw sentinel;},"192.168.1.1",15740,new byte[16]));
        yes(failure==sentinel);yes(connects[0]==1);
        phoneHotspotEventTimeout();
        phoneHotspotAlbumCapabilities(root);
        phoneHotspotPairing(root);
        phoneHotspotRemotePreview(root);
        phoneHotspotRemotePhotoDenial(root,true);
        phoneHotspotRemotePhotoDenial(root,false);
        phoneHotspotSendQueue(root);
        phoneHotspotNewShots(root,false);
        phoneHotspotNewShots(root,true);
        phoneHotspotCatalog(root);
        phoneHotspotThumbnailFailures(root);
        phoneHotspotGridPreviews(root);
        phoneHotspotCatalogSegments(root);
        z30PhoneHotspotAlbum(root);
        legacyFujiErrorUsesSharedCopy(root);

        Peer peer=new Peer();SharedCamera camera=peer.camera(root);Map<String,Object> connection=connect(camera);
        String photoSession=(String)connection.get("session");
        yes(Boolean.TRUE.equals(connection.get("connected")));yes(connection.get("mode").equals("photos"));
        yes(Boolean.TRUE.equals(connection.get("photoConnected")));yes(Boolean.FALSE.equals(connection.get("slotsConnected")));
        yes(Boolean.FALSE.equals(connection.get("inventoryReady")));yes(!peer.operations.contains(0x1004)&&!peer.operations.contains(0x1007));
        yes(peer.sockets.size()==2);yes(peer.count(0x1002)==1);
        peer.sockets.get(0).input.partialTimeout=true;
        yes(camera.maintain(()->false));yes(peer.count(0x1004)==1);yes(peer.closed()==0);
        camera.cancel("connect");yes(Boolean.TRUE.equals(status(camera).get("connected")));
        Map<String,Object> opened=call(camera,"camera.slots.open",scope(photoSession),"slots-open");String slotSession=(String)opened.get("session");
        yes(((List<?>)opened.get("items")).size()==9);yes(!slotSession.equals(photoSession));
        Map<String,Object> slotStatus=status(camera);yes(slotStatus.get("mode").equals("slots"));yes(slotStatus.get("session").equals(slotSession));
        yes(Boolean.TRUE.equals(slotStatus.get("connected")));yes(Boolean.FALSE.equals(slotStatus.get("photoConnected")));yes(Boolean.TRUE.equals(slotStatus.get("slotsConnected")));
        yes(Boolean.FALSE.equals(slotStatus.get("inventoryReady")));yes(peer.sockets.size()==2&&peer.count(0x1002)==1&&peer.count(0x1003)==0);yes(peer.closed()==0);
        int reads=peer.operations.size();Map<String,Object> again=call(camera,"camera.slots.open",scope(slotSession),"slots-again");
        yes(again.get("session").equals(slotSession));yes(reads==peer.operations.size());
        camera.cancel("connect");camera.cancel("slots-open");yes(Boolean.TRUE.equals(status(camera).get("slotsConnected")));
        SharedCamera openedCamera=camera;rejects(()->call(openedCamera,"camera.slots.close",scope("stale"),"stale-close"));yes(peer.closed()==0);
        call(camera,"camera.slots.close",scope(slotSession),"slots-close");Map<String,Object> restored=status(camera);
        yes(restored.get("mode").equals("photos"));yes(restored.get("session").equals(photoSession));yes(Boolean.TRUE.equals(restored.get("photoConnected")));yes(Boolean.FALSE.equals(restored.get("inventoryReady")));
        yes(peer.closed()==0&&peer.count(0x1002)==1&&peer.count(0x1003)==0);
        call(camera,"camera.page",SharedRuntime.map("session",photoSession,"offset",0,"limit",24),"page");
        yes(peer.count(0x1004)==2);yes(Boolean.TRUE.equals(status(camera).get("inventoryReady")));
        camera.cancel("page");yes(Boolean.TRUE.equals(status(camera).get("photoConnected")));
        yes(peer.orderedTransactions());camera.closeTransport();yes(peer.closed()==2);yes(status(camera).get("mode").equals("none"));camera.disconnect();

        // A denied capability must not destroy a usable photo session.
        Peer unsupported=new Peer();unsupported.supportsSlots=false;camera=unsupported.camera(new File(root,"unsupported"));
        SharedCamera missingCamera=camera;connection=connect(camera);String unsupportedSession=(String)connection.get("session");
        rejects(()->call(missingCamera,"camera.slots.open",scope(unsupportedSession),"slots-unsupported"));
        yes(Boolean.TRUE.equals(status(camera).get("photoConnected")));yes(unsupported.closed()==0);yes(unsupported.count(0x90cc)==0);camera.disconnect();

        // Known Nikon busy/unsupported responses consume their transaction, not the channel.
        for(int response:new int[]{0x2019,0x2005}){
            Peer busy=new Peer();busy.slotResponse=response;camera=busy.camera(new File(root,"read-"+response));
            SharedCamera current=camera;connection=connect(camera);String token=(String)connection.get("session");
            Throwable rejected=rejects(()->call(current,"camera.slots.open",scope(token),"slots-business"));yes(rejected instanceof PtpResponseException);
            yes(((PtpResponseException)rejected).responseCode()==response);yes(Boolean.TRUE.equals(status(camera).get("photoConnected")));yes(busy.closed()==0&&busy.count(0x1002)==1);
            call(camera,"camera.page",SharedRuntime.map("session",token,"offset",0,"limit",24),"after-busy-page");yes(busy.count(0x1004)==1);yes(busy.orderedTransactions());camera.disconnect();
        }
        Peer malformed=new Peer();malformed.wrongTransaction=true;camera=malformed.camera(new File(root,"malformed"));
        SharedCamera malformedCamera=camera;connection=connect(camera);String malformedToken=(String)connection.get("session");
        rejects(()->call(malformedCamera,"camera.slots.open",scope(malformedToken),"slots-malformed"));yes(malformed.closed()==2);yes(Boolean.FALSE.equals(status(camera).get("connected")));camera.disconnect();

        Peer blocked=new Peer();blocked.blockSlots=true;camera=blocked.camera(new File(root,"cancel"));SharedCamera blockedCamera=camera;connection=connect(camera);String blockedToken=(String)connection.get("session");
        AtomicReference<Throwable> blockedError=new AtomicReference<>();Thread worker=new Thread(()->{try{call(blockedCamera,"camera.slots.open",scope(blockedToken),"active-slots");}catch(Throwable e){blockedError.set(e);}},"slot-cancel-boundary");worker.setDaemon(true);worker.start();
        yes(blocked.entered.await(3,TimeUnit.SECONDS));camera.cancel("connect");yes(blocked.closed()==0);camera.cancel("active-slots");worker.join(3000);
        yes(!worker.isAlive());yes(blockedError.get() instanceof IOException);yes(blocked.closed()==2);yes(Boolean.FALSE.equals(status(camera).get("connected")));camera.disconnect();

        // Only acknowledged, exact readback allows the original verified handoff API.
        for(int mode=0;mode<3;mode++){
            Peer writer=new Peer();writer.writeMode=mode;camera=writer.camera(new File(root,"write-"+mode));connection=connect(camera);
            opened=call(camera,"camera.slots.open",scope((String)connection.get("session")),"write-open");String token=(String)opened.get("session");
            Map<String,Object> plan=call(camera,"camera.slots.prepare",SharedRuntime.map("session",token,"kind","write","source",201,"target",202),"write-prepare");
            Map<String,Object> result=call(camera,"camera.slots.execute",SharedRuntime.map("session",token,"confirmationId",plan.get("confirmationId"),"confirmed",true),"write-execute");
            yes(writer.writes==1);
            if(mode==0){yes(map(result.get("action")).get("phase").equals("verified"));yes(Arrays.equals(writer.items.get(201),writer.items.get(202)));}
            if(mode==1)yes(Boolean.TRUE.equals(map(result.get("action")).get("pending")));
            if(mode==2)yes(map(result.get("action")).get("phase").equals("rejected"));
            call(camera,"camera.slots.close",scope(token),"write-close");
            if(mode==0){yes(Boolean.TRUE.equals(status(camera).get("photoConnected")));yes(writer.closed()==0);yes(writer.count(0x1002)==1);}
            else {yes(Boolean.FALSE.equals(status(camera).get("connected")));yes(writer.closed()==2);}
            camera.disconnect();
        }
        // Cancelling a pure query discards its result without closing a camera.
        ProbeClient queryPeer=new ProbeClient();File queryRoot=new File(root,"query");yes(queryRoot.mkdirs());
        SharedCamera queryCamera=new SharedCamera(queryRoot.getPath(),(h,p,f)->null,(c,f)->queryPeer);connect(queryCamera);
        for(String operation:new String[]{"camera.status","camera.diagnostics","camera.disconnect"}){
            queryPeer.probe=()->queryCamera.cancel("query");
            rejects(()->call(queryCamera,operation,operation.equals("camera.disconnect")?scope("retired-session"):SharedRuntime.map(),"query"));yes(queryPeer.open);
            yes(Boolean.TRUE.equals(status(queryCamera).get("connected")));
        }
        queryCamera.disconnect();

        // A slow close captured by an old cancellation must not follow global slots.
        ProbeClient old=new ProbeClient();Peer next=new Peer();AtomicInteger creations=new AtomicInteger();
        File raceRoot=new File(root,"cancel-race");yes(raceRoot.mkdirs());
        SharedCamera raceCamera=new SharedCamera(raceRoot.getPath(),(h,p,f)->next::socket,(connector,f)->{if(creations.getAndIncrement()>0){old.blockInventory=false;old.blockClose=false;}return old;});
        String oldSession=(String)connect(raceCamera).get("session");old.blockInventory=true;old.blockClose=true;
        AtomicReference<Throwable> pageError=new AtomicReference<>();
        Thread page=new Thread(()->{try{call(raceCamera,"camera.page",SharedRuntime.map("session",oldSession,"offset",0,"limit",24),"old-page");}catch(Throwable e){pageError.set(e);}},"old-page-boundary");page.setDaemon(true);page.start();
        yes(old.entered.await(3,TimeUnit.SECONDS));Thread cancelThread=new Thread(()->raceCamera.cancel("old-page"),"old-cancel-boundary");cancelThread.setDaemon(true);cancelThread.start();
        yes(old.closeEntered.await(3,TimeUnit.SECONDS));page.join(3000);yes(!page.isAlive());yes(pageError.get() instanceof IOException);
        AtomicReference<Map<String,Object>> replacement=new AtomicReference<>();AtomicReference<Throwable> replacementError=new AtomicReference<>();CountDownLatch replacementStarted=new CountDownLatch(1);
        Thread replacementThread=new Thread(()->{replacementStarted.countDown();try{replacement.set(connect(raceCamera));}catch(Throwable e){replacementError.set(e);}},"same-object-replacement");replacementThread.setDaemon(true);replacementThread.start();yes(replacementStarted.await(3,TimeUnit.SECONDS));
        long waitUntil=System.nanoTime()+1_000_000_000L;while(replacementThread.isAlive()&&replacementThread.getState()!=Thread.State.TIMED_WAITING&&System.nanoTime()<waitUntil)Thread.sleep(1);
        yes(replacementThread.isAlive());yes(creations.get()==1);yes(cancelThread.isAlive());old.closeRelease.countDown();cancelThread.join(3000);replacementThread.join(3000);
        yes(!cancelThread.isAlive()&&!replacementThread.isAlive());yes(replacementError.get()==null);yes(Boolean.TRUE.equals(replacement.get().get("connected")));yes(old.open);yes(creations.get()==2);
        String newSession=(String)replacement.get().get("session");call(raceCamera,"camera.slots.open",scope(newSession),"new-slots");yes(next.closed()==0);yes(Boolean.TRUE.equals(status(raceCamera).get("slotsConnected")));raceCamera.disconnect();

        // A lifecycle close while a local connector is unpublished cannot resurrect it.
        Peer unpublished=new Peer();unpublished.blockSocket=true;File localRoot=new File(root,"unpublished");yes(localRoot.mkdirs());
        ProbeClient localPhoto=new ProbeClient();SharedCamera localCamera=new SharedCamera(localRoot.getPath(),(h,p,f)->unpublished::socket,(c,f)->localPhoto);
        String localToken=(String)connect(localCamera).get("session");AtomicReference<Throwable> localError=new AtomicReference<>();
        Thread localWorker=new Thread(()->{try{call(localCamera,"camera.slots.open",scope(localToken),"unpublished-open");}catch(Throwable e){localError.set(e);}},"unpublished-slot-connector");localWorker.setDaemon(true);localWorker.start();
        yes(unpublished.socketEntered.await(3,TimeUnit.SECONDS));localCamera.closeTransport();unpublished.socketRelease.countDown();localWorker.join(3000);
        yes(!localWorker.isAlive());yes(localError.get() instanceof IOException);yes(unpublished.sockets.size()==2);yes(unpublished.closed()==2);yes(Boolean.FALSE.equals(status(localCamera).get("connected")));localCamera.disconnect();
        scopedDisconnectChecks(root);
        scopedReconnectChecks(root);
        System.out.println("PASS "+checks+" camera session ownership checks; lazy inventory, real PTP/IP handoff, recovery, scoped disconnect, stale/active cancel and verified-write guards");return checks;
    }
    private static void scopedDisconnectChecks(File parent)throws Exception{
        File root=new File(parent,"scoped-photos");yes(root.mkdirs());Peer first=new Peer(),second=new Peer();AtomicInteger physical=new AtomicInteger();
        SharedCamera camera=new SharedCamera(root.getPath(),(h,p,f)->physical.getAndIncrement()==0?first::socket:second::socket);
        String oldSession=(String)connect(camera).get("session"),currentSession=(String)connect(camera).get("session");yes(!oldSession.equals(currentSession));yes(first.closed()==2&&second.closed()==0);
        Map<String,Object> result=call(camera,"camera.disconnect",scope(oldSession),"old-disconnect");
        yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.FALSE.equals(result.get("disconnected")));yes(Boolean.TRUE.equals(result.get("connected")));yes(result.get("mode").equals("photos"));yes(result.get("session").equals(currentSession));yes(second.closed()==0);
        for(Map<String,Object> payload:Arrays.asList(SharedRuntime.map(),scope(""),scope("unknown"))){
            result=call(camera,"camera.disconnect",payload,"unscoped-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.FALSE.equals(result.get("disconnected")));yes(result.get("session").equals(currentSession));yes(second.closed()==0);
        }
        result=call(camera,"camera.disconnect",scope(currentSession),"current-disconnect");yes(Boolean.TRUE.equals(result.get("disconnected")));yes(Boolean.FALSE.equals(result.get("stale")));yes(Boolean.FALSE.equals(result.get("connected")));yes(result.get("mode").equals("none"));yes(second.closed()==2);
        result=call(camera,"camera.disconnect",scope(currentSession),"replayed-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.FALSE.equals(result.get("connected")));camera.disconnect();

        root=new File(parent,"scoped-slots");yes(root.mkdirs());Peer slotsFirst=new Peer(),slotsSecond=new Peer();AtomicInteger slotConnections=new AtomicInteger();
        camera=new SharedCamera(root.getPath(),(h,p,f)->slotConnections.getAndIncrement()==0?slotsFirst::socket:slotsSecond::socket);
        String photoSession=(String)connect(camera).get("session");String slotA=(String)call(camera,"camera.slots.open",scope(photoSession),"slot-a").get("session");
        result=call(camera,"camera.disconnect",scope(photoSession),"old-photo-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.TRUE.equals(result.get("slotsConnected")));yes(result.get("session").equals(slotA));yes(slotsFirst.closed()==0);
        result=call(camera,"camera.disconnect",SharedRuntime.map(),"empty-slot-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.TRUE.equals(result.get("slotsConnected")));yes(slotsFirst.closed()==0);
        call(camera,"camera.slots.close",scope(slotA),"restore-photos");result=call(camera,"camera.disconnect",scope(slotA),"retired-slot-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.TRUE.equals(result.get("photoConnected")));yes(slotsFirst.closed()==0);
        String slotB=(String)call(camera,"camera.slots.open",scope(photoSession),"slot-b").get("session");yes(!slotA.equals(slotB));
        result=call(camera,"camera.disconnect",scope(slotA),"old-slot-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(result.get("session").equals(slotB));yes(slotsFirst.closed()==0);
        result=call(camera,"camera.disconnect",scope(slotB),"current-slot-disconnect");yes(Boolean.TRUE.equals(result.get("disconnected")));yes(Boolean.FALSE.equals(result.get("connected")));yes(Boolean.FALSE.equals(result.get("stale")));yes(slotsFirst.closed()==2);
        String newPhoto=(String)connect(camera).get("session"),slotC=(String)call(camera,"camera.slots.open",scope(newPhoto),"slot-c").get("session");
        result=call(camera,"camera.disconnect",scope(slotB),"previous-owner-slot-disconnect");yes(Boolean.TRUE.equals(result.get("stale")));yes(Boolean.TRUE.equals(result.get("slotsConnected")));yes(result.get("session").equals(slotC));yes(slotsSecond.closed()==0);
        result=call(camera,"camera.disconnect",scope(slotC),"final-current-slot-disconnect");yes(Boolean.TRUE.equals(result.get("disconnected")));yes(result.get("mode").equals("none"));yes(slotsSecond.closed()==2);camera.disconnect();
    }
    private static void scopedReconnectChecks(File parent)throws Exception{
        File root=new File(parent,"scoped-reconnect");yes(root.mkdirs());
        Peer[] peers={new Peer(),new Peer(),new Peer()};AtomicInteger connections=new AtomicInteger();
        SharedCamera camera=new SharedCamera(root.getPath(),(h,p,f)->peers[connections.getAndIncrement()]::socket);
        String first=(String)connect(camera).get("session"),current=(String)connect(camera).get("session");
        Map<String,Object> stale=SharedRuntime.map("host","192.168.1.1","port",15740,"protocol","nikon","replaceSession",first);
        rejects(()->call(camera,"camera.connect",stale,"stale-reconnect"));
        yes(status(camera).get("session").equals(current));yes(peers[1].closed()==0);yes(connections.get()==2);
        Map<String,Object> owned=SharedRuntime.map("host","192.168.1.1","port",15740,"protocol","nikon","replaceSession",current);
        Map<String,Object> replacement=call(camera,"camera.connect",owned,"owned-reconnect");
        yes(Boolean.TRUE.equals(replacement.get("connected")));yes(!replacement.get("session").equals(current));
        yes(peers[1].closed()==2);yes(peers[2].closed()==0);camera.disconnect();
    }
    private static Map<String,Object> connect(SharedCamera camera)throws IOException{return call(camera,"camera.connect",SharedRuntime.map("host","192.168.1.1","port",15740,"protocol","nikon"),"connect");}
    private static Map<String,Object> status(SharedCamera camera)throws IOException{return call(camera,"camera.status",SharedRuntime.map(),"status");}
    private static Map<String,Object> scope(String session){return SharedRuntime.map("session",session);}
    private static Map<String,Object> call(SharedCamera camera,String op,Map<String,Object> p,String job)throws IOException{return SharedJson.object(camera.request(op,SharedJson.encode(p),job,()->false,v->{}));}
    private static Map<String,Object> map(Object value)throws IOException{return SharedJson.object(SharedJson.encode(value));}

    private static final class ProbeClient implements PhotoCameraClient {
        volatile boolean open,blockInventory,blockClose;volatile Runnable probe;
        final AtomicBoolean closing=new AtomicBoolean();final CountDownLatch entered=new CountDownLatch(1),readRelease=new CountDownLatch(1),closeEntered=new CountDownLatch(1),closeRelease=new CountDownLatch(1);
        public byte[] connect(String h,int p,byte[] g,String n){open=true;return info(true);}
        public boolean isOpen(){Runnable action=probe;probe=null;if(action!=null)action.run();return open;}
        public boolean isProtocolUnconfirmed(){return false;}public String closeReason(){return "";}public String connectedHost(){return "192.168.1.1";}public int connectedPort(){return 15740;}public String cameraIdentity(){return "probe";}
        public void setOnClosed(Runnable r){}public void setOnObjectAdded(java.util.function.LongConsumer c){}public byte[] readAlbumDeviceInfo(){return info(true);}
        public byte[] getData(int op,int max,long...p)throws IOException{if(op!=0x1004)throw new IOException("Unexpected probe read");if(blockInventory){entered.countDown();try{if(!readRelease.await(3,TimeUnit.SECONDS))throw new IOException("Probe read did not unblock");}catch(InterruptedException e){Thread.currentThread().interrupt();throw new InterruptedIOException();}}if(!open)throw new IOException("Probe closed");return le32(0);}
        public byte[] getLargeThumbnail(long h)throws IOException{throw new IOException("No probe thumbnail");}public long readTo(int op,OutputStream out,long max,long expected,Progress progress,long...p)throws IOException{throw new IOException("No probe download");}public void abortProtocol(IOException error){close();}
        public void close(){if(closing.compareAndSet(false,true)&&blockClose){readRelease.countDown();closeEntered.countDown();try{closeRelease.await(3,TimeUnit.SECONDS);}catch(InterruptedException e){Thread.currentThread().interrupt();}}open=false;readRelease.countDown();}
    }

    private static void phoneHotspotEventTimeout() throws IOException {
        String host = "10.35.173.233";
        int port = 15740;
        Peer peer = new Peer();
        List<Integer> timeouts = new ArrayList<>();
        PtpIpClient.PhoneHotspotConnector hotspot = (h, p, timeout) -> {
            yes(host.equals(h) && port == p);
            timeouts.add(timeout);
            if (timeouts.size() == 2) throw new SocketTimeoutException("First event socket");
            return peer.socket(h, p, timeout);
        };
        PtpIpClient client = new PtpIpClient(hotspot);
        try {
            client.connect(host, port, new byte[16], "Huevia");
            yes(client.isOpen());
            yes(timeouts.equals(Arrays.asList(5000, 5000, 2500)));
            yes(peer.sockets.size() == 2 && peer.count(0x1002) == 1);
        } finally {
            client.close();
        }

        for (boolean phoneHotspot : new boolean[] {true, false}) {
            Peer unavailable = new Peer();
            List<Integer> attempts = new ArrayList<>();
            PtpIpClient.SocketConnector connector = (h, p, timeout) -> {
                attempts.add(timeout);
                if (attempts.size() > 1) throw new SocketTimeoutException("Event socket unavailable");
                return unavailable.socket(h, p, timeout);
            };
            PtpIpClient retryClient = new PtpIpClient(phoneHotspot
                    ? (PtpIpClient.PhoneHotspotConnector) connector::connect : connector);
            try {
                retryClient.connect(host, port, new byte[16], "Huevia");
                throw new AssertionError("Expected event socket timeout");
            } catch (PtpIpClient.SetupTimeoutException timeout) {
                yes(timeout.getMessage().startsWith("连接相机事件通道超时"));
                yes(timeout.getMessage().contains(phoneHotspot ? "保持连接手机热点" : "保持连接相机 Wi-Fi"));
                yes(attempts.equals(phoneHotspot ? Arrays.asList(5000, 5000, 2500) : Arrays.asList(5000, 5000)));
                yes(unavailable.closed() == 1);
            } finally {
                retryClient.close();
            }
        }
    }

    private static void phoneHotspotAlbumCapabilities(File root) throws Exception {
        Map<String,Object> request = SharedRuntime.map(
                "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot");
        byte[] restricted = infoWithOperations(0x1001,0x1002,0x1003,0x1004);
        for (boolean exposesPhotos : new boolean[] {true,false}) {
            Peer peer = new Peer();
            peer.initialInfo = restricted;
            peer.sessionInfo = exposesPhotos ? info(true) : restricted;
            File directory = new File(root,"hotspot-capabilities-"+exposesPhotos);
            Files.createDirectories(directory.toPath());
            SharedCamera camera = new SharedCamera(directory.getPath(), new SharedCamera.Connectors() {
                public PtpIpClient.SocketConnector create(String host,int port,boolean fuji) {
                    return peer::socket;
                }
                public PtpIpClient.SocketConnector createHotspot(String host,int port) {
                    return peer::socket;
                }
            });
            try {
                if (exposesPhotos) {
                    Map<String,Object> connection = call(camera,"camera.connect",request,"hotspot-photos");
                    yes(Boolean.TRUE.equals(connection.get("photoConnected")));
                    yes(Boolean.FALSE.equals(connection.get("inventoryReady")));
                    yes(peer.operations.equals(Arrays.asList(0x1001,0x1002,0x1001)));
                    yes(peer.transactions.equals(Arrays.asList(0L,0L,1L)));
                    call(camera,"camera.page",SharedRuntime.map(
                            "session",connection.get("session"),"offset",0,"limit",24),"hotspot-page");
                    yes(peer.count(0x1004)==1);
                } else {
                    Map<String,Object> connection = call(camera,"camera.connect",request,"hotspot-restricted");
                    yes(Boolean.TRUE.equals(connection.get("connected")));
                    yes(Boolean.FALSE.equals(connection.get("photoConnected")));
                    yes(Boolean.FALSE.equals(connection.get("supportsLive")));
                    yes("controls".equals(connection.get("mode")));
                    Throwable failure = rejects(()->call(camera,"camera.page",
                            SharedRuntime.map("session",connection.get("session"),"offset",0,"limit",24),"hotspot-page"));
                    yes(failure.getMessage().contains("当前连接未开放照片读取"));
                    yes(peer.operations.equals(Arrays.asList(0x1001,0x1002,0x1001)));
                    failure = rejects(()->call(camera,"camera.remote.open",scope((String)connection.get("session")),"hotspot-remote"));
                    yes(failure.getMessage().contains("未开放遥控拍摄"));
                    rejects(()->call(camera,"camera.slots.open",scope((String)connection.get("session")),"hotspot-slots"));
                    yes(Boolean.TRUE.equals(status(camera).get("connected")));
                    yes(peer.closed()==0&&peer.count(0x1004)==0);
                }
            } finally {
                camera.disconnect();
            }
        }

        Peer direct = new Peer();
        direct.initialInfo = restricted;
        SharedCamera camera = direct.camera(new File(root,"direct-album-capabilities"));
        try {
            Throwable failure = rejects(()->connect(camera));
            yes(failure.getMessage().equals("相机未提供照片读取能力。"));
            yes(direct.operations.equals(Arrays.asList(0x1001,0x1002)));
        } finally {
            camera.disconnect();
        }

        Peer tools = new Peer();
        tools.initialInfo = restricted;
        tools.sessionInfo = infoWithProperties(new int[]{0x5013,0x500d},
                0x1001,0x1002,0x1003,0x90cc,0x90cd,0x90cf,0x1014,0x1015,0x9207);
        File directory = new File(root,"hotspot-controls");
        Files.createDirectories(directory.toPath());
        SharedCamera controlCamera = new SharedCamera(directory.getPath(), new SharedCamera.Connectors() {
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji) {
                return tools::socket;
            }
            public PtpIpClient.SocketConnector createHotspot(String host,int port) {
                return tools::socket;
            }
        });
        try {
            Map<String,Object> connection = call(controlCamera,"camera.connect",request,"hotspot-controls");
            String token=(String)connection.get("session");
            Map<String,Object> remote = call(controlCamera,"camera.remote.open",scope(token),"hotspot-remote");
            yes(Boolean.TRUE.equals(remote.get("capture")));
            Map<String,Object> remoteScope = SharedRuntime.map("session",token,"remoteId",remote.get("remoteId"));
            Map<String,Object> shot = map(call(controlCamera,"camera.remote.capture",remoteScope,"hotspot-shutter").get("action"));
            yes("acknowledged".equals(shot.get("phase")));
            yes(Boolean.TRUE.equals(shot.get("pending"))&&Boolean.FALSE.equals(shot.get("canCheck")));
            rejects(()->call(controlCamera,"camera.remote.capture",remoteScope,"hotspot-no-repeat"));
            yes(tools.count(0x9207)==1 && tools.count(0x1004)==0);
            Map<String,Object> check = new LinkedHashMap<>(remoteScope);
            check.put("confirmedOnCamera",true);
            check.put("actionId",shot.get("actionId"));
            Map<String,Object> confirmed = map(call(controlCamera,"camera.remote.acknowledge",check,"hotspot-confirm").get("action"));
            yes("manuallyChecked".equals(confirmed.get("phase")));
            call(controlCamera,"camera.remote.close",remoteScope,"hotspot-remote-close");
            Map<String,Object> slots = call(controlCamera,"camera.slots.open",scope(token),"hotspot-slots");
            yes(Boolean.TRUE.equals(slots.get("canWrite"))&&((List<?>)slots.get("items")).size()==9);
            call(controlCamera,"camera.slots.close",scope((String)slots.get("session")),"hotspot-slots-close");
            yes("controls".equals(status(controlCamera).get("mode")));
            yes(tools.sockets.size()==2&&tools.count(0x1002)==1&&tools.count(0x1004)==0);
        } finally {
            controlCamera.disconnect();
        }
    }

    private static void phoneHotspotPairing(File root) throws Exception {
        Peer waiting = new Peer();
        waiting.initialInfo = infoWithOperations(0x1001,0x1002,0x1003,0x952b,0x935a);
        waiting.sessionInfo = waiting.initialInfo;
        Peer authorized = new Peer();
        AtomicInteger opens = new AtomicInteger();
        File directory = new File(root,"hotspot-pairing");
        yes(directory.mkdirs());
        SharedCamera camera = new SharedCamera(directory.getPath(), new SharedCamera.Connectors() {
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji) {
                throw new AssertionError("Expected the phone hotspot route");
            }
            public PtpIpClient.SocketConnector createHotspot(String host,int port) {
                return opens.getAndIncrement()==0?waiting::socket:authorized::socket;
            }
        });
        Map<String,Object> connectArgs=SharedRuntime.map(
                "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot");
        try {
            Map<String,Object> connection=call(camera,"camera.connect",connectArgs,"pairing-connect");
            String session=(String)connection.get("session");
            yes(Boolean.TRUE.equals(connection.get("hotspotPairingAvailable")));
            yes(Boolean.FALSE.equals(connection.get("photoConnected")));
            Map<String,Object> challenge=call(camera,"camera.pairing.begin",scope(session),"pairing-begin");
            yes(((Number)challenge.get("codeLength")).intValue()==4);
            yes(!challenge.containsKey("code"));
            Map<String,Object> confirmation=SharedRuntime.map(
                    "session",session,"pairingId",challenge.get("pairingId"),"code","9999");
            yes(Boolean.FALSE.equals(call(camera,"camera.pairing.confirm",confirmation,"pairing-wrong").get("matched")));
            yes(waiting.count(0x935a)==0);
            confirmation.put("code","0712");
            yes(Boolean.TRUE.equals(call(camera,"camera.pairing.confirm",confirmation,"pairing-confirm").get("matched")));
            yes(waiting.count(0x935a)==1&&waiting.count(0x1003)==1&&waiting.closed()==2);
            yes(Boolean.FALSE.equals(status(camera).get("connected")));
            rejects(()->call(camera,"camera.pairing.confirm",confirmation,"pairing-stale"));
            yes(waiting.count(0x935a)==1);
            connection=call(camera,"camera.connect",connectArgs,"pairing-reconnect");
            yes(Boolean.TRUE.equals(connection.get("photoConnected")));
            yes(Boolean.TRUE.equals(connection.get("supportsLive")));
            yes(Arrays.equals(waiting.initiatorGuid,authorized.initiatorGuid));
        } finally {
            camera.disconnect();
        }
    }

    private static void phoneHotspotRemotePreview(File root) throws Exception {
        Peer peer=new Peer();
        peer.initialInfo=peer.sessionInfo=infoWithOperations(0x1001,0x1002,0x1003,0x9201,0x9202,0x9203,0x9207);
        peer.remoteFrame=new byte[]{-1,-40,-1,-64,0,8,8,0,3,0,4,1,-1,-39,0,0};
        Path directory=Files.createDirectory(root.toPath().resolve("hotspot-remote-preview"));
        SharedCamera camera=new SharedCamera(directory.toString(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return peer::socket;}
            public PtpIpClient.SocketConnector createHotspot(String host,int port){return peer::socket;}
        });
        try{
            Map<String,Object> connected=call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"preview-connect");
            Object session=connected.get("session");
            Map<String,Object> remote=call(camera,"camera.remote.open",SharedRuntime.map("session",session),"preview-open");
            Map<String,Object> scope=SharedRuntime.map("session",session,"remoteId",remote.get("remoteId"));
            scope.put("enabled",true);
            yes(Boolean.TRUE.equals(call(camera,"camera.remote.view",scope,"preview-start").get("viewing")));
            scope.put("inline",true);
            Map<String,Object> inline=call(camera,"camera.remote.frame",scope,"preview-frame-inline");
            yes(Boolean.TRUE.equals(inline.get("ready"))&&!inline.containsKey("path"));
            byte[] jpeg=Base64.getDecoder().decode((String)inline.get("jpeg"));
            yes(jpeg[0]==-1&&jpeg[1]==-40&&jpeg[jpeg.length-2]==-1&&jpeg[jpeg.length-1]==-39);
            try(java.util.stream.Stream<Path> cached=Files.list(directory.resolve("camera-remote"))){
                yes(cached.noneMatch(path->path.getFileName().toString().endsWith(".jpg")));
            }
            scope.remove("inline");
            Map<String,Object> file=call(camera,"camera.remote.frame",scope,"preview-frame-file");
            yes(Arrays.equals(jpeg,Files.readAllBytes(Paths.get((String)file.get("path")))));
            yes(!camera.maintain(()->false));
            scope.put("enabled",false);
            yes(Boolean.FALSE.equals(call(camera,"camera.remote.view",scope,"preview-pause").get("viewing")));
            int infoReads=peer.count(0x1001);
            yes(camera.maintain(()->false)&&peer.count(0x1001)==infoReads+1);
            scope.put("enabled",true);
            yes(Boolean.TRUE.equals(call(camera,"camera.remote.view",scope,"preview-resume").get("viewing")));
            yes(session.equals(status(camera).get("session"))&&peer.sockets.size()==2&&peer.count(0x9207)==0);
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotRemotePhotoDenial(File root,boolean acknowledged) throws Exception {
        Peer peer=new Peer();
        peer.initialInfo=peer.sessionInfo=infoWithModelAndProperties("Z 6_2",new int[]{0x500d,0x5013},
                0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1014,0x1015,0x9201,0x9202,0x9203,0x9207);
        peer.remoteFrame=new byte[]{-1,-40,-1,-64,0,8,8,0,3,0,4,1,-1,-39,0,0};
        peer.remoteCaptureInventory=true;
        peer.shutterResponse=acknowledged?0x2001:0x201f;
        Path directory=Files.createDirectory(root.toPath().resolve("hotspot-photo-denial-"+acknowledged));
        SharedCamera camera=new SharedCamera(directory.toString(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return peer::socket;}
            public PtpIpClient.SocketConnector createHotspot(String host,int port){return peer::socket;}
        });
        try{
            Map<String,Object> connected=call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"denial-connect");
            Object session=connected.get("session");
            Map<String,Object> remote=call(camera,"camera.remote.open",SharedRuntime.map("session",session),"denial-open");
            Map<String,Object> scope=SharedRuntime.map("session",session,"remoteId",remote.get("remoteId"),"enabled",true);
            yes(Boolean.TRUE.equals(call(camera,"camera.remote.view",scope,"denial-view").get("viewing")));
            Map<String,Object> shot=map(call(camera,"camera.remote.capture",scope,"denial-capture").get("action"));
            yes(Boolean.TRUE.equals(shot.get("pending"))&&Boolean.TRUE.equals(shot.get("canCheck")));
            yes(acknowledged==Boolean.TRUE.equals(shot.get("shutterAcknowledged")));
            Map<String,Object> waiting=map(call(camera,"camera.remote.check",scope,"denial-wait").get("action"));
            yes("waitingForPhoto".equals(waiting.get("phase")));

            peer.remoteNewPhoto=true;
            Map<String,Object> result=call(camera,"camera.remote.check",scope,"denial-check");
            Map<String,Object> action=map(result.get("action"));
            yes(Boolean.TRUE.equals(result.get("viewing"))&&session.equals(result.get("session")));
            yes(Boolean.TRUE.equals(call(camera,"camera.remote.frame",scope,"denial-frame").get("ready")));
            yes(peer.count(0x1008)==1&&peer.count(0x9207)==1);
            if(acknowledged){
                yes("shutterAccepted".equals(action.get("phase"))&&Boolean.FALSE.equals(action.get("pending")));
                yes(!action.containsKey("photos"));
                int storageReads=peer.count(0x1004);
                Map<String,Object> second=map(call(camera,"camera.remote.capture",scope,"denial-second").get("action"));
                yes("shutterAccepted".equals(second.get("phase"))&&peer.count(0x9207)==2);
                yes(peer.count(0x1004)==storageReads);
            }else{
                yes("resultUnknown".equals(action.get("phase"))&&Boolean.TRUE.equals(action.get("pending"))
                        &&Boolean.FALSE.equals(action.get("canCheck")));
                rejects(()->call(camera,"camera.remote.capture",scope,"denial-do-not-replay"));
                call(camera,"camera.remote.check",scope,"denial-no-extra-read");
                yes(peer.count(0x1008)==1&&peer.count(0x9207)==1);
            }
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotSendQueue(File root) throws Exception {
        Peer peer=new Peer();
        peer.queuePhoto=jpegBytes(5*1024*1024+8);
        File directory=new File(root,"hotspot-send-queue");
        yes(directory.mkdirs());
        SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return peer::socket;}
            public PtpIpClient.SocketConnector createHotspot(String host,int port){return peer::socket;}
        });
        try{
            Map<String,Object> connected=call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"queue-connect");
            String session=(String)connected.get("session");
            Throwable refused=rejects(()->call(camera,"camera.page",SharedRuntime.map(
                    "session",session,"offset",0,"limit",24),"restricted-photos"));
            yes(refused.getMessage().contains("只接收相机发送的照片"));
            yes(Boolean.FALSE.equals(status(camera).get("photoConnected")));
            yes(Boolean.TRUE.equals(status(camera).get("supportsLive")));
            Map<String,Object> watch=call(camera,"camera.live.start",SharedRuntime.map("session",session,"format","mixed"),"queue-start");
            Map<String,Object> liveScope=SharedRuntime.map("session",session,"watchId",watch.get("watchId"),"format","mixed");
            yes(((List<?>)call(camera,"camera.live.poll",liveScope,"queue-idle").get("items")).isEmpty());
            yes(((List<?>)call(camera,"camera.live.poll",liveScope,"queue-idle-again").get("items")).isEmpty());
            yes(peer.count(0x9010)==1&&peer.count(0x1008)==1);
            rejects(()->call(camera,"camera.page",scope(session),"queue-do-not-interleave"));

            // With Flutter asleep only the native clock is running. A partial
            // Ping must not block it, and an assignment still belongs to poll.
            byte[] ping=frame(13,new byte[0]);
            QueuedInput command=peer.sockets.get(0).input;
            command.add(Arrays.copyOf(ping,3));
            yes(camera.maintain(()->false)&&peer.commandPongs==0);
            command.add(Arrays.copyOfRange(ping,3,ping.length));
            for(int i=0;i<9;i++)command.add(ping);
            yes(camera.maintain(()->false)&&peer.commandPongs==8);
            byte[] assignment=peer.queueAssignment();
            command.add(Arrays.copyOf(assignment,8));
            int queueOps=peer.operations.size();
            yes(camera.maintain(()->false)&&peer.commandPongs==10&&peer.operations.size()==queueOps);
            yes(camera.maintain(()->false)&&peer.commandPongs==10&&peer.operations.size()==queueOps);
            command.add(Arrays.copyOfRange(assignment,8,assignment.length));
            Map<String,Object> found=call(camera,"camera.live.poll",liveScope,"queue-offer");
            Map<String,Object> item=map(((List<?>)found.get("items")).get(0));
            yes("DSC_0037.JPG".equals(item.get("name")));
            Map<String,Object> transfer=new LinkedHashMap<>(liveScope);
            transfer.put("objectKey",item.get("objectKey"));transfer.put("handle",item.get("handle"));
            Map<String,Object> receipt=call(camera,"camera.download",transfer,"queue-download");
            yes(Arrays.equals(Files.readAllBytes(Paths.get((String)receipt.get("path"))),peer.queuePhoto));
            yes(peer.queueRanges.equals(Arrays.asList(1024*1024,4*1024*1024,8)));
            yes(peer.count(0x101b)==3&&peer.count(0x1009)==0);

            String owner="queue-owner",projectId=UUID.randomUUID().toString();
            SharedLiveIngest project=new SharedLiveIngest(directory);
            SharedLiveIngest.Project fixture=new SharedLiveIngest.Project(){
                public Map<String,Object> preset(){return Collections.emptyMap();}
                public void validate(Map<String,Object> entry,Map<String,Object> original){}
                public String apply(Map<String,Object> entry,Map<String,Object> original){return "";}
            };
            Map<String,Object> scope=new LinkedHashMap<>(watch);
            scope.put("mode","fresh");scope.put("owner",owner);scope.put("projectId",projectId);
            Map<String,Object> state=project.request("project.live.start",owner,projectId,scope,()->false,fixture);
            scope.put("token",state.get("token"));
            Map<String,Object> update=new LinkedHashMap<>(scope);update.putAll(found);
            project.request("project.live.observe",owner,projectId,update,()->false,fixture);
            Map<String,Object> ack=new LinkedHashMap<>(scope);ack.put("objectKey",item.get("objectKey"));
            rejects(()->call(camera,"camera.live.ack",ack,"queue-before-commit"));
            yes(peer.count(0x9010)==1);
            Map<String,Object> commit=new LinkedHashMap<>(scope);commit.putAll(receipt);
            project.request("project.live.commit",owner,projectId,commit,()->false,fixture);
            yes(Boolean.TRUE.equals(call(camera,"camera.live.ack",ack,"queue-after-commit").get("acknowledged")));
            yes(peer.count(0x9010)==2);

            // Some Z 6II sessions repeat a completed descriptor until its bytes
            // are actually read again, even though the local project already has it.
            peer.postQueuePhoto();
            Map<String,Object> replay=call(camera,"camera.live.poll",liveScope,"queue-replayed");
            update.putAll(replay);
            Map<String,Object> known=project.request("project.live.observe",owner,projectId,update,()->false,fixture);
            yes(((List<?>)known.get("acknowledged")).equals(Collections.singletonList(item.get("objectKey"))));
            yes(Boolean.TRUE.equals(call(camera,"camera.live.ack",ack,"queue-verify-replay").get("acknowledged")));
            yes(peer.count(0x101b)==6&&peer.count(0x9010)==3);

            peer.queuePhoto=CameraRawBoundaryTest.nef();
            peer.queueRaw=true;
            command.add(ping);
            command.add(ping);
            peer.postQueuePhoto();
            Map<String,Object> rawFound=call(camera,"camera.live.poll",liveScope,"queue-offer-raw");
            yes(peer.commandPongs==12);
            Map<String,Object> rawItem=map(((List<?>)rawFound.get("items")).get(0));
            yes(Boolean.TRUE.equals(rawItem.get("raw"))&&"DSC_0037.NEF".equals(rawItem.get("name")));
            transfer.put("objectKey",rawItem.get("objectKey"));transfer.put("handle",rawItem.get("handle"));
            rejects(()->call(camera,"camera.download",transfer,"queue-raw-requires-explicit-format"));
            transfer.put("raw",true);
            Map<String,Object> rawReceipt=call(camera,"camera.download",transfer,"queue-download-raw");
            yes(Arrays.equals(Files.readAllBytes(Paths.get((String)rawReceipt.get("path"))),peer.queuePhoto));
            update.putAll(rawFound);
            project.request("project.live.observe",owner,projectId,update,()->false,fixture);
            commit.putAll(rawReceipt);
            Map<String,Object> saved=project.request("project.live.commit",owner,projectId,commit,()->false,fixture);
            yes(((Number)saved.get("completedCount")).intValue()==2);
            ack.put("objectKey",rawItem.get("objectKey"));
            yes(Boolean.TRUE.equals(call(camera,"camera.live.ack",ack,"queue-raw-after-commit").get("acknowledged")));
            yes(peer.count(0x9010)==4);
            Map<String,Object> stopped=call(camera,"camera.live.stop",liveScope,"queue-stop");
            yes(Boolean.TRUE.equals(stopped.get("connected"))&&session.equals(stopped.get("session"))&&peer.closed()==0);
            yes(peer.queueCancels==1&&peer.count(0x9010)==4&&!Boolean.TRUE.equals(stopped.get("live")));
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotCatalog(File root) throws Exception {
        Peer peer=new Peer();
        peer.initialInfo=infoWithOperations(0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009,0x100a,0x9434,0x9530);
        peer.catalogPreview=new byte[11000];
        peer.catalogPreview[0]=(byte)0xff;peer.catalogPreview[1]=(byte)0xd8;
        peer.catalogPreview[10998]=(byte)0xff;peer.catalogPreview[10999]=(byte)0xd9;
        peer.catalog=concat(le32(1),le32(2),
                le32(0x29000025),le32(3500),new byte[]{0,45,7,22,30,11},le16(2026),
                le32(0x09000025),le32(10000),new byte[]{0,45,7,22,30,11},le16(2026));
        Peer[] current={peer};
        File directory=new File(root,"hotspot-catalog");yes(directory.mkdirs());
        SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return current[0]::socket;}
            public PtpIpClient.SocketConnector createHotspot(String host,int port){return current[0]::socket;}
        });
        try{
            Map<String,Object> target=SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot");
            Map<String,Object> connected=call(camera,"camera.connect",target,"catalog-connect");
            String session=(String)connected.get("session");
            Map<String,Object> page=call(camera,"camera.page",scope(session),"catalog-jpeg");
            List<?> images=(List<?>)page.get("items");yes(images.size()==1);
            Map<String,Object> jpeg=map(images.get(0));
            yes("20261130T220745".equals(jpeg.get("capturedAt"))&&Boolean.TRUE.equals(jpeg.get("catalogOnly")));
            Map<String,Object> download=SharedRuntime.map("session",session,"handle",jpeg.get("handle"));
            Map<String,Object> preview=call(camera,"camera.thumbnail",download,"catalog-preview");
            yes(Arrays.equals(Files.readAllBytes(Paths.get((String)preview.get("path"))),peer.catalogPreview));
            yes(peer.count(0x9530)==2&&peer.count(0x100a)==0);
            download.put("refresh",true);
            peer.catalogPreviewWhole=true;
            Map<String,Object> whole=call(camera,"camera.thumbnail",download,"catalog-whole-preview");
            yes(Arrays.equals(Files.readAllBytes(Paths.get((String)whole.get("path"))),peer.catalogPreview));
            yes(peer.count(0x9530)==3&&Boolean.TRUE.equals(status(camera).get("connected")));
            yes(rejects(()->call(camera,"camera.download",download,"catalog-original")).getMessage().contains("重新选择"));
            Map<String,Object> raw=call(camera,"camera.page",SharedRuntime.map("session",session,"raw",true),"catalog-raw");
            yes(((List<?>)raw.get("items")).size()==1&&Boolean.TRUE.equals(map(((List<?>)raw.get("items")).get(0)).get("raw")));
            yes(peer.count(0x9434)==2&&peer.count(0x1008)==1&&peer.count(0x1009)==0);
            call(camera,"camera.page",scope(session),"catalog-original-selection");
            Map<String,Object> selection=SharedRuntime.map("session",session,"items",Collections.singletonList(jpeg));
            Map<String,Object> locked=call(camera,"camera.catalog.prepareDownload",selection,"catalog-original-locked");
            yes(Boolean.TRUE.equals(locked.get("originalsUnavailable"))&&peer.count(0x1009)==0);
            peer.catalogOriginal=new byte[3500];
            peer.catalogOriginal[0]=(byte)0xff;peer.catalogOriginal[1]=(byte)0xd8;
            peer.catalogOriginal[3498]=(byte)0xff;peer.catalogOriginal[3499]=(byte)0xd9;
            Map<String,Object> permitted=call(camera,"camera.catalog.prepareDownload",selection,"catalog-original-permitted");
            yes("DSC_0037.JPG".equals(map(((List<?>)permitted.get("items")).get(0)).get("name")));
            Map<String,Object> local=call(camera,"camera.download",download,"catalog-original-download");
            yes(Arrays.equals(peer.catalogOriginal,Files.readAllBytes(Paths.get((String)local.get("path")))));
            byte[] originalCatalog=peer.catalog;
            peer.catalog=Arrays.copyOf(originalCatalog,originalCatalog.length-1);
            Throwable broken=rejects(()->call(camera,"camera.page",SharedRuntime.map("session",session,"refresh",true),"catalog-truncated"));
            yes(broken.getMessage().contains("目录数据不完整"));
            peer.catalog=originalCatalog;
            call(camera,"camera.page",scope(session),"catalog-jpeg-again");
            peer.catalogPreviewDropsTransport=true;
            Map<String,Object> failed=call(camera,"camera.thumbnail",download,"catalog-preview-connection-lost");
            yes(Boolean.TRUE.equals(failed.get("catalogPreviewTransportLost")));
            yes(Boolean.TRUE.equals(failed.get("catalogPreviewSessionUnavailable")));
            yes(session.equals(status(camera).get("previewRecoverySession")));
            Peer next=new Peer();next.initialInfo=peer.initialInfo;next.catalog=originalCatalog;current[0]=next;
            Map<String,Object> restoreTarget=new HashMap<>(target);
            restoreTarget.put("previewRecoverySession",session);
            Map<String,Object> recovered=call(camera,"camera.connect",restoreTarget,"catalog-recover-transport");
            String fresh=(String)recovered.get("session");
            yes(!session.equals(fresh)&&Boolean.TRUE.equals(recovered.get("connected")));
            rejects(()->call(camera,"camera.connect",restoreTarget,"catalog-recovery-stale"));
            yes(fresh.equals(status(camera).get("session"))&&next.closed()==0);
            call(camera,"camera.page",scope(fresh),"catalog-recovered-page");
            download.put("session",fresh);
            Map<String,Object> denied=call(camera,"camera.thumbnail",download,"catalog-recovered-preview");
            yes(Boolean.TRUE.equals(denied.get("catalogPreviewUnavailable")));
            yes(Boolean.FALSE.equals(denied.get("catalogPreviewSessionUnavailable")));
            yes(!Boolean.TRUE.equals(denied.get("catalogPreviewTransportLost")));
            yes(next.count(0x9530)==0&&Boolean.TRUE.equals(status(camera).get("connected")));
            next.disconnectPreviewOp=0x100a;
            Map<String,Object> lost=call(camera,"camera.thumbnail",download,"catalog-standard-thumbnail-connection-lost");
            yes(Boolean.TRUE.equals(lost.get("catalogPreviewTransportLost")));
            yes(fresh.equals(status(camera).get("previewRecoverySession")));
            Peer last=new Peer();last.initialInfo=peer.initialInfo;last.catalog=originalCatalog;current[0]=last;
            String third=(String)call(camera,"camera.recover",scope(fresh),"catalog-recover-standard").get("session");
            call(camera,"camera.page",scope(third),"catalog-avoid-second-drop");
            download.put("session",third);
            yes(Boolean.TRUE.equals(call(camera,"camera.thumbnail",download,"catalog-avoid-failed-ops").get("catalogPreviewSessionUnavailable")));
            yes(last.count(0x9530)==0&&last.count(0x100a)==0);
            Peer manual=new Peer();manual.initialInfo=peer.initialInfo;manual.catalog=originalCatalog;
            manual.catalogPreview=peer.catalogPreview;current[0]=manual;
            String manualSession=(String)call(camera,"camera.connect",target,"catalog-manual-same-endpoint").get("session");
            call(camera,"camera.page",scope(manualSession),"catalog-manual-page");
            download.put("session",manualSession);
            yes(call(camera,"camera.thumbnail",download,"catalog-manual-caps-reset").get("path")!=null);
            yes(manual.count(0x9530)>0);
            manual.catalogPreviewDropsTransport=true;
            yes(Boolean.TRUE.equals(call(camera,"camera.thumbnail",download,"catalog-manual-preview-loss").get("catalogPreviewTransportLost")));
            Peer swapped=new Peer();swapped.initialInfo=peer.initialInfo;swapped.catalog=originalCatalog;swapped.responderGuid[0]=42;current[0]=swapped;
            restoreTarget.put("previewRecoverySession",manualSession);
            yes(rejects(()->call(camera,"camera.connect",restoreTarget,"catalog-camera-changed")).getMessage().contains("身份已改变"));
            yes(!Boolean.TRUE.equals(status(camera).get("connected"))&&swapped.count(0x9530)==0&&swapped.closed()==2);
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotThumbnailFailures(File root)throws Exception{
        Peer peer=new Peer();
        peer.initialInfo=infoWithOperations(0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009,0x9434,0x9530,0x90c4,0x100a);
        long first=0x29000025L,second=first+1,third=first+2;
        byte[] when=concat(new byte[]{0,45,7,22,30,11},le16(2026));
        peer.catalog=concat(le32(1),le32(3),le32(first),le32(3500),when,le32(second),le32(3600),when,le32(third),le32(3700),when);
        byte[] jpeg={(byte)0xff,(byte)0xd8,1,2,(byte)0xff,(byte)0xd9};
        peer.catalogPreview=jpeg;peer.catalogPreviewWhole=true;
        File directory=new File(root,"catalog-thumbnail-failures");yes(directory.mkdirs());
        SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String h,int p,boolean fuji){return peer::socket;}
            public PtpIpClient.SocketConnector createHotspot(String h,int p){return peer::socket;}
        });
        try{
            String session=(String)call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"thumb-connect").get("session");
            yes(((List<?>)call(camera,"camera.page",scope(session),"thumb-list").get("items")).size()==3);
            Map<String,Object> args=SharedRuntime.map("session",session,"handle",first,"refresh",true);
            // Phone-hotspot firmware may advertise a command but reject its parameters for this image.
            peer.previewResponses.put(0x9530,new ArrayDeque<>(Arrays.asList(0x201d)));
            peer.previewResponses.put(0x90c4,new ArrayDeque<>(Arrays.asList(0x201d)));
            peer.smallPreview=jpeg;
            Map<String,Object> standard=call(camera,"camera.thumbnail",args,"thumb-invalid-parameter-fallback");
            yes(Arrays.equals(Files.readAllBytes(Paths.get((String)standard.get("path"))),jpeg));
            yes(peer.count(0x9530)==1&&peer.count(0x90c4)==1&&peer.count(0x100a)==1);
            args.put("handle",second);
            yes(call(camera,"camera.thumbnail",args,"thumb-reuse-standard").get("path")!=null);
            yes(peer.count(0x9530)==1&&peer.count(0x90c4)==1&&peer.count(0x100a)==2&&peer.count(0x1009)==0);
            peer.smallPreview=null;
            args.put("handle",first);
            yes(call(camera,"camera.thumbnail",args,"thumb-first").get("path")!=null);
            args.put("handle",second);
            peer.previewResponses.put(0x9530,new ArrayDeque<>(Arrays.asList(0x200f)));
            Map<String,Object> denied=call(camera,"camera.thumbnail",args,"thumb-object-denied");
            yes(Boolean.TRUE.equals(denied.get("catalogPreviewUnavailable"))&&Boolean.FALSE.equals(denied.get("catalogPreviewSessionUnavailable")));
            args.put("handle",third);
            yes(call(camera,"camera.thumbnail",args,"thumb-after-denial").get("path")!=null);
            args.put("handle",second);
            yes(call(camera,"camera.thumbnail",args,"thumb-retry-handle").get("path")!=null);

            peer.invalidPreviewTotal=true;
            Map<String,Object> invalid=call(camera,"camera.thumbnail",args,"thumb-malformed-catalog-size");
            yes(Boolean.FALSE.equals(invalid.get("catalogPreviewSessionUnavailable"))&&Boolean.TRUE.equals(status(camera).get("connected")));
            peer.invalidPreviewTotal=false;peer.catalogPreview=new byte[]{1,2,3,4};peer.smallPreview=jpeg;
            Map<String,Object> fallback=call(camera,"camera.thumbnail",args,"thumb-invalid-fallback");
            yes(Arrays.equals(Files.readAllBytes(Paths.get((String)fallback.get("path"))),jpeg));
            int largeReads=peer.count(0x9530);
            int smallReads=peer.count(0x100a);
            peer.previewResponses.put(0x100a,new ArrayDeque<>(Arrays.asList(0x2019)));
            yes(call(camera,"camera.thumbnail",args,"thumb-busy-then-ok").get("path")!=null);
            yes(peer.count(0x100a)==smallReads+2&&peer.count(0x9530)==largeReads);
            peer.previewResponses.put(0x100a,new ArrayDeque<>(Arrays.asList(0x2019,0x2019)));
            Map<String,Object> busy=call(camera,"camera.thumbnail",args,"thumb-busy-bounded");
            yes(Boolean.FALSE.equals(busy.get("catalogPreviewSessionUnavailable"))&&peer.count(0x100a)==smallReads+4);
            args.put("handle",third);
            yes(call(camera,"camera.thumbnail",args,"thumb-after-busy").get("path")!=null);

            for(int op:new int[]{0x9530,0x90c4,0x100a})peer.previewResponses.put(op,new ArrayDeque<>(Arrays.asList(0x2005)));
            yes(Boolean.TRUE.equals(call(camera,"camera.thumbnail",args,"thumb-unsupported").get("catalogPreviewSessionUnavailable")));
            int before=peer.operations.size();
            yes(Boolean.TRUE.equals(call(camera,"camera.thumbnail",args,"thumb-no-probe").get("catalogPreviewSessionUnavailable")));
            yes(peer.operations.size()==before&&peer.count(0x1009)==0&&peer.count(0x101b)==0&&peer.count(0x9431)==0);
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotGridPreviews(File root)throws Exception{
        Peer peer=new Peer();
        peer.initialInfo=infoWithOperations(0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009,0x9434,0x9530,0x90c4,0x100a);
        long first=0x29000025L;
        byte[] when=concat(new byte[]{0,45,7,22,30,11},le16(2026));
        peer.catalog=concat(le32(1),le32(3),le32(first),le32(3500),when,le32(first+1),le32(3600),when,le32(first+2),le32(3700),when);
        peer.smallPreview=new byte[]{(byte)0xff,(byte)0xd8,1,(byte)0xff,(byte)0xd9};
        peer.catalogPreview=new byte[]{(byte)0xff,(byte)0xd8,2,3,(byte)0xff,(byte)0xd9};
        peer.catalogPreviewWhole=true;
        File directory=new File(root,"catalog-grid-previews");yes(directory.mkdirs());
        SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String h,int p,boolean fuji){return peer::socket;}
            public PtpIpClient.SocketConnector createHotspot(String h,int p){return peer::socket;}
        });
        try{
            String session=(String)call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"grid-connect").get("session");
            yes(((List<?>)call(camera,"camera.page",scope(session),"grid-list").get("items")).size()==3);
            Map<String,Object> grid=SharedRuntime.map("session",session,"handle",first,"gridPreview",true);
            String small=(String)call(camera,"camera.thumbnail",grid,"grid-compact").get("path");
            yes(Arrays.equals(Files.readAllBytes(Paths.get(small)),peer.smallPreview));
            yes(peer.count(0x100a)==1&&peer.count(0x90c4)==0&&peer.count(0x9530)==0);

            Map<String,Object> detail=SharedRuntime.map("session",session,"handle",first);
            String large=(String)call(camera,"camera.thumbnail",detail,"grid-detail").get("path");
            yes(!small.equals(large)&&Arrays.equals(Files.readAllBytes(Paths.get(large)),peer.catalogPreview));
            yes(small.equals(call(camera,"camera.thumbnail",grid,"grid-cached").get("path")));
            yes(peer.count(0x100a)==1&&peer.count(0x9530)==1);

            peer.previewResponses.put(0x100a,new ArrayDeque<>(Arrays.asList(0x2001)));
            grid.put("handle",first+1);
            String fallback=(String)call(camera,"camera.thumbnail",grid,"grid-empty-compact-fallback").get("path");
            yes(Arrays.equals(Files.readAllBytes(Paths.get(fallback)),peer.catalogPreview));
            yes(Boolean.TRUE.equals(status(camera).get("connected")));
            grid.put("handle",first+2);
            String next=(String)call(camera,"camera.thumbnail",grid,"grid-next-is-compact").get("path");
            yes(Arrays.equals(Files.readAllBytes(Paths.get(next)),peer.smallPreview));
            yes(peer.count(0x100a)==3&&peer.count(0x90c4)==1&&peer.count(0x9530)==2&&peer.count(0x1009)==0);

            grid.put("refresh",true);peer.stalledPreviewOp=0x100a;
            long start=System.nanoTime();
            Map<String,Object> stalled=call(camera,"camera.thumbnail",grid,"grid-timeout");
            yes(System.nanoTime()-start<TimeUnit.SECONDS.toNanos(20));
            yes(Boolean.TRUE.equals(stalled.get("catalogPreviewTransportLost")));
            yes(session.equals(status(camera).get("previewRecoverySession")));
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotNewShots(File root,boolean stopBeforePoll)throws Exception{
        Peer first=new Peer(),second=new Peer();
        first.queuePhoto=new byte[]{(byte)0xff,(byte)0xd8,1,2,(byte)0xff,(byte)0xd9};
        second.queuePhoto=CameraRawBoundaryTest.nef();second.queueRaw=true;
        File directory=new File(root,stopBeforePoll?"hotspot-queue-prefetched-stop":"hotspot-new-shots");yes(directory.mkdirs());
        SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return first::socket;}
            public PtpIpClient.SocketConnector createHotspot(String host,int port){return first.closed()==2?second::socket:first::socket;}
        });
        try{
            Map<String,Object> connection=call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"new-shots-connect");
            Object session=connection.get("session");
            Map<String,Object> start=SharedRuntime.map("session",session,"format","mixed","queueScope","newPhotos");
            Map<String,Object> watch=call(camera,"camera.live.start",start,"new-shots-start");
            yes("newPhotos".equals(map(watch.get("cursor")).get("queueScope")));
            yes(first.count(0x1007)==1&&first.operations.indexOf(0x1007)<first.operations.indexOf(0x9010));
            Map<String,Object> lease=SharedRuntime.map("session",session,"watchId",watch.get("watchId"));
            if(stopBeforePoll){
                first.sockets.get(0).input.add(Arrays.copyOf(first.queueAssignment(),8));
                yes(camera.maintain(()->false));
            }else{
                first.postQueuePhoto();
                yes(rejects(()->call(camera,"camera.live.poll",lease,"new-shots-old-item")).getMessage().contains("开拍前标记"));
            }
            yes(first.count(0x101b)==0&&first.count(0x9010)==1);
            Map<String,Object> restored=call(camera,"camera.live.stop",lease,"new-shots-stop-assigned");
            yes(Boolean.TRUE.equals(restored.get("connected"))&&!session.equals(restored.get("session")));
            yes(first.closed()==2&&second.count(0x1002)==1&&second.count(0x9010)==0);
            yes(first.queueCancels==0);
            start.put("session",restored.get("session"));
            Map<String,Object> next=call(camera,"camera.live.start",start,"new-shots-restart");
            lease.put("session",restored.get("session"));lease.put("watchId",next.get("watchId"));
            second.postQueuePhoto();
            List<?> offers=(List<?>)call(camera,"camera.live.poll",lease,"new-shots-fresh-item").get("items");
            yes(offers.size()==1&&Boolean.TRUE.equals(map(offers.get(0)).get("raw")));
        }finally{camera.disconnect();}
    }

    private static void phoneHotspotCatalogSegments(File root)throws Exception{
        verifyHotspotCatalogSegments(root, "wide", 4*1024*1024, false, false);
        verifyHotspotCatalogSegments(root, "hard-limit", 1024*1024, true, false);
        verifyHotspotCatalogSegments(root, "short-reply", 1024*1024, false, false);
        verifyHotspotCatalogSegments(root, "failed-after-data", 1024*1024, false, true);
    }

    private static void verifyHotspotCatalogSegments(File root, String scenario, int limit,
            boolean rejectOversize, boolean failAfterPayload)throws Exception{
        Peer peer=new Peer();
        peer.initialInfo=infoWithOperations(0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009,0x9421,0x9431,0x9434);
        peer.catalogSegments=jpegBytes(9*1024*1024+8);
        peer.catalogRangeLimit=limit;
        peer.rejectCatalogOversize=rejectOversize;
        peer.failCatalogAfterPayload=failAfterPayload;
        peer.catalog=concat(le32(1),le32(1),le32(0x29000025),le32(peer.catalogSegments.length),
                new byte[]{0,45,7,22,30,11},le16(2026));
        File directory=new File(root,"hotspot-catalog-segments-"+scenario);yes(directory.mkdirs());
        SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
            public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return peer::socket;}
            public PtpIpClient.SocketConnector createHotspot(String host,int port){return peer::socket;}
        });
        try{
            Map<String,Object> connection=call(camera,"camera.connect",SharedRuntime.map(
                    "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"segments-connect");
            String session=(String)connection.get("session");
            Map<String,Object> page=call(camera,"camera.page",scope(session),"segments-page");
            Map<String,Object> photo=map(((List<?>)page.get("items")).get(0));
            Map<String,Object> selection=SharedRuntime.map("session",session,"items",Collections.singletonList(photo));
            Map<String,Object> prepared=call(camera,"camera.catalog.prepareDownload",selection,"segments-select");
            yes(Boolean.FALSE.equals(prepared.get("originalsUnavailable"))&&peer.count(0x9421)==1&&peer.count(0x9431)==1);
            Map<String,Object> download=SharedRuntime.map("session",session,"handle",photo.get("handle"));
            if(failAfterPayload){
                rejects(()->call(camera,"camera.download",download,"segments-failed"));
                yes(peer.catalogOffsets.equals(Arrays.asList(0,0,1024*1024)));
                try(java.util.stream.Stream<Path> staged=Files.list(directory.toPath().resolve("originals"))){
                    yes(staged.count()==0);
                }
                return;
            }
            Map<String,Object> receipt=call(camera,"camera.download",download,"segments-download");
            yes(Arrays.equals(peer.catalogSegments,Files.readAllBytes(Paths.get((String)receipt.get("path")))));
            yes(peer.count(0x9010)==0&&peer.count(0x1009)==0);
            if(limit>1024*1024){
                yes(peer.catalogRanges.equals(Arrays.asList(4,1024*1024,4*1024*1024,4*1024*1024,8)));
            }else{
                yes(peer.count(0x9431)==(rejectOversize?12:11));
                yes(Collections.frequency(peer.catalogRanges,4*1024*1024)==1);
                if(rejectOversize)yes(peer.catalogOffsets.get(2).equals(peer.catalogOffsets.get(3)));
                peer.catalogRanges.clear();
                call(camera,"camera.download",download,"segments-remember-limit");
                yes(peer.catalogRanges.size()==10&&Collections.max(peer.catalogRanges)==1024*1024);
            }
            yes(Boolean.FALSE.equals(status(camera).get("live")));
        }finally{camera.disconnect();}
    }

    private static byte[] jpegBytes(int length){
        byte[] bytes=new byte[length];
        for(int offset=2;offset<length-2;offset+=997)bytes[offset]=(byte)(offset>>>10);
        bytes[0]=(byte)0xff;bytes[1]=(byte)0xd8;
        bytes[length-2]=(byte)0xff;bytes[length-1]=(byte)0xd9;
        return bytes;
    }

    private static void z30PhoneHotspotAlbum(File root) throws Exception {
        for(int deniedOperation:new int[]{0x1004,0x1007,0x1008,0x9434}){
            Peer peer=new Peer();
            peer.initialInfo=infoWithModelAndProperties("Z 30",new int[0],
                    0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009,0x9434);
            peer.catalog=concat(le32(1),le32(2),
                    le32(0x29000025),le32(3500),new byte[]{0,45,7,22,30,11},le16(2026),
                    le32(0x09000025),le32(10000),new byte[]{0,45,7,22,30,11},le16(2026));
            peer.albumDenials.add(deniedOperation);
            if(deniedOperation==0x9434)peer.albumDenials.add(0x1008);
            File directory=new File(root,"z30-hotspot-"+Integer.toHexString(deniedOperation));
            yes(directory.mkdirs());
            SharedCamera camera=new SharedCamera(directory.getPath(),new SharedCamera.Connectors(){
                public PtpIpClient.SocketConnector create(String host,int port,boolean fuji){return peer::socket;}
                public PtpIpClient.SocketConnector createHotspot(String host,int port){return peer::socket;}
            });
            try{
                Map<String,Object> connected=call(camera,"camera.connect",SharedRuntime.map(
                        "host","10.35.173.233","port",15740,"protocol","nikon","wifiMode","phoneHotspot"),"z30-connect");
                String session=(String)connected.get("session");
                yes("Z 30".equals(connected.get("model"))&&"photos".equals(connected.get("mode")));
                if(deniedOperation==0x1007||deniedOperation==0x1008){
                    Map<String,Object> jpg=call(camera,"camera.page",scope(session),"z30-jpg");
                    yes(Boolean.TRUE.equals(jpg.get("catalogOnly"))&&((List<?>)jpg.get("items")).size()==1);
                    yes(peer.count(0x1004)==(deniedOperation==0x1007?1:2));
                    Map<String,Object> nef=call(camera,"camera.page",SharedRuntime.map("session",session,"raw",true),"z30-nef");
                    yes(Boolean.TRUE.equals(map(((List<?>)nef.get("items")).get(0)).get("raw")));
                    yes(peer.count(0x9434)==2&&"photos".equals(status(camera).get("mode")));
                }else{
                    Throwable denied=rejects(()->call(camera,"camera.page",scope(session),"z30-denied"));
                    yes(denied.getMessage().contains("USB 有线")&&denied.getCause() instanceof PtpResponseException);
                    Map<String,Object> status=status(camera);
                    yes(session.equals(status.get("session"))&&"controls".equals(status.get("mode")));
                    yes(Boolean.TRUE.equals(status.get("hotspotAlbumDenied")));
                    yes(peer.count(0x9434)==(deniedOperation==0x1004?0:1));
                }
                yes(Boolean.FALSE.equals(status(camera).get("nikonSendQueue"))&&peer.count(0x9010)==0);
            }finally{camera.disconnect();}
        }
    }

    private static void legacyFujiErrorUsesSharedCopy(File root) throws Exception {
        IOException original=new IOException("等待相机确认超时，请在 X-T20 上按 OK。");
        SharedCamera camera=new SharedCamera(root.getPath(),(host,port,fuji)->{throw original;});
        try{
            Throwable failure=rejects(()->call(camera,"camera.connect",SharedRuntime.map(
                    "host","192.168.0.1","port",55740,"protocol","fujifilm"),"fuji-message"));
            yes("等待相机确认超时，请在相机上按 OK 确认。".equals(failure.getMessage()));
            yes(failure.getCause()==original);
        }finally{camera.disconnect();}
    }

    private static final class Peer {
        final List<FakeSocket> sockets=new ArrayList<>();final List<Integer> operations=new ArrayList<>();final List<Long> transactions=new ArrayList<>();
        final Map<Integer,byte[]> items=new LinkedHashMap<>();final CountDownLatch entered=new CountDownLatch(1);final ByteArrayOutputStream upload=new ByteArrayOutputStream();
        boolean supportsSlots=true,wrongTransaction,blockSlots,blockSocket;int slotResponse,writeMode,writes,lastOperation,target;long lastTransaction;
        byte[] initialInfo,sessionInfo,initiatorGuid;
        final byte[] responderGuid=new byte[16];
        byte[] queuePhoto,catalog,catalogPreview,catalogOriginal,catalogSegments,remoteFrame;
        byte[] smallPreview;
        int disconnectPreviewOp;
        boolean invalidPreviewTotal;
        final Map<Integer,Deque<Integer>> previewResponses=new HashMap<>();
        int stalledPreviewOp=-1;
        boolean remoteCaptureInventory,remoteNewPhoto;
        int shutterResponse=0x2001;
        final List<Integer> catalogRanges=new ArrayList<>(), catalogOffsets=new ArrayList<>(), queueRanges=new ArrayList<>();
        int catalogRangeLimit=4*1024*1024;
        boolean rejectCatalogOversize,failCatalogAfterPayload;
        final Set<Integer> albumDenials=new HashSet<>();
        int queueCancels,commandPongs;
        long queueTransaction;
        boolean queueAssigned,queueRaw,queueRead,catalogPreviewWhole,catalogPreviewDropsTransport;
        int queueHandle(){return queueRaw?38:37;}
        final CountDownLatch socketEntered=new CountDownLatch(1),socketRelease=new CountDownLatch(1);
        Peer(){for(int i=201;i<=209;i++)items.put(i,i==201?profile():new byte[36]);}
        SharedCamera camera(File root)throws IOException{Files.createDirectories(root.toPath());return new SharedCamera(root.getPath(),(h,p,f)->this::socket);}
        Socket socket(String host,int port,int timeout)throws IOException{if(blockSocket&&sockets.isEmpty()){socketEntered.countDown();try{if(!socketRelease.await(3,TimeUnit.SECONDS))throw new IOException("Unpublished connector did not release");}catch(InterruptedException e){Thread.currentThread().interrupt();throw new InterruptedIOException();}}if(sockets.size()>=2)throw new IOException("Unexpected extra physical camera connection");FakeSocket socket=new FakeSocket(this,!sockets.isEmpty());sockets.add(socket);return socket;}
        int count(int op){int result=0;for(int value:operations)if(value==op)result++;return result;}
        int closed(){int result=0;for(FakeSocket socket:sockets)if(socket.closed)result++;return result;}
        void postQueuePhoto(){sockets.get(0).input.add(queueAssignment());}
        byte[] queueAssignment(){
            queueAssigned=true;
            byte[] descriptor=concat(new byte[]{1},le32(queueHandle()));
            return concat(frame(9,concat(le32(queueTransaction),le64(descriptor.length))),
                    frame(12,concat(le32(queueTransaction),descriptor)),response(queueTransaction,0x2001));
        }
        boolean orderedTransactions(){long previous=0;for(long tx:transactions){if(tx==0&&previous==0)continue;if(tx<=previous)return false;previous=tx;}return true;}
        void packet(FakeSocket socket,byte[] bytes)throws IOException{
            long type=u32(bytes,4);
            if(socket.event){if(type==3)socket.input.add(frame(4,new byte[0]));return;}
            if(type==14&&bytes.length==8){commandPongs++;return;}
            if(type==1){initiatorGuid=Arrays.copyOfRange(bytes,8,24);socket.input.add(frame(2,concat(le32(1),responderGuid,"Fixture\0".getBytes(StandardCharsets.UTF_16LE),le32(0x10000))));return;}
            if(type==11){yes(u32(bytes,8)==queueTransaction&&!queueAssigned);queueCancels++;socket.input.add(response(queueTransaction,0x201f));return;}
            if(type==9)return;
            if(type==10||type==12){upload.write(bytes,12,bytes.length-12);if(type==12){writes++;if(writeMode!=2)items.put(target,upload.toByteArray());if(writeMode==1)throw new IOException("Synthetic lost write acknowledgement");socket.input.add(response(lastTransaction,writeMode==2?0x200f:0x2001));}return;}
            if(type!=6)throw new IOException("Unexpected client frame");
            int op=u16(bytes,12);long tx=u32(bytes,14);operations.add(op);transactions.add(tx);lastOperation=op;lastTransaction=tx;
            if(op==disconnectPreviewOp){socket.close();return;}
            if(op==stalledPreviewOp)return;
            Deque<Integer> replies=previewResponses.get(op);
            if(replies!=null&&!replies.isEmpty()){socket.input.add(response(tx,replies.removeFirst()));return;}
            if(albumDenials.contains(op)){socket.input.add(response(tx,0x200f));return;}
            if(op==0x9207){socket.input.add(response(tx,shutterResponse));return;}
            if(op==0x1002||op==0x1003||op==0x9201||op==0x9202){socket.input.add(response(tx,0x2001));return;}
            if(op==0x9010){yes(u32(bytes,18)==0x2001);yes(!queueAssigned||queueRead);queueTransaction=tx;queueAssigned=false;queueRead=false;return;}
            if(op==0x935a){yes(bytes.length==22&&u32(bytes,18)==0x2001);socket.input.add(response(tx,0x2001));return;}
            if(op==0x90cd){target=(int)u32(bytes,18);upload.reset();return;}
            if(op==0x90cc){if(blockSlots){entered.countDown();return;}if(slotResponse!=0){socket.input.add(response(tx,slotResponse));return;}}
            byte[] data;
            if(op==0x1001){
                byte[] configured = tx==0 ? initialInfo : sessionInfo;
                data = configured==null ? info(supportsSlots) : configured;
            }
            else if(op==0x952b)data=concat(le32(4),new byte[]{0,7,1,2});
            else if(op==0x9203&&remoteFrame!=null)data=remoteFrame;
            else if(remoteCaptureInventory&&op==0x1004)data=concat(le32(1),le32(1));
            else if(remoteCaptureInventory&&op==0x1007)data=remoteNewPhoto
                    ?concat(le32(2),le32(37),le32(38)):concat(le32(1),le32(37));
            else if(remoteCaptureInventory&&op==0x1008){
                yes(u32(bytes,18)==38);
                socket.input.add(response(tx,0x200f));return;
            }
            else if(op==0x1004||op==0x1007)data=queuePhoto==null&&catalog==null?le32(0):concat(le32(1),le32(op==0x1004?1:37));
            else if(op==0x9434&&catalog!=null){
                yes(u32(bytes,18)==1&&u32(bytes,22)==0&&u32(bytes,26)==0);
                data=catalog;
            }
            else if(op==0x1008&&catalog!=null){
                if(catalogOriginal==null){socket.input.add(response(tx,0x200f));return;}
                data=new PtpObjectInfo.Builder().storageId(1).objectFormat(0x3801)
                        .compressedSize(catalogOriginal.length).filename("DSC_0037.JPG").build().toBytes();
            }
            else if(op==0x1009&&catalogOriginal!=null)data=catalogOriginal;
            else if(op==0x9421&&catalogSegments!=null){yes(u32(bytes,18)==0x29000025);data=le64(catalogSegments.length);}
            else if(op==0x9431&&catalogSegments!=null){
                yes(u32(bytes,18)==0x29000025&&u32(bytes,26)==0&&u32(bytes,34)==0);
                int offset=(int)u32(bytes,22),length=(int)u32(bytes,30);
                catalogOffsets.add(offset);catalogRanges.add(length);
                boolean oversized=length>catalogRangeLimit;
                if(oversized&&rejectCatalogOversize){
                    socket.input.add(response(tx,0x201d));return;
                }
                data=Arrays.copyOfRange(catalogSegments,offset,offset+Math.min(length,catalogRangeLimit));
                socket.input.add(frame(9,concat(le32(tx),le64(data.length))));
                socket.input.add(frame(12,concat(le32(tx),data)));
                socket.input.add(oversized&&failCatalogAfterPayload ? response(tx,0x201d)
                        : frame(7,concat(le16(0x2001),le32(tx),le32(data.length),le32(0))));
                return;
            }
            else if(op==0x100a&&smallPreview!=null)data=smallPreview;
            else if(op==0x100a&&catalog!=null){socket.input.add(response(tx,0x200f));return;}
            else if(op==0x90c4&&catalog!=null){socket.input.add(response(tx,0x2010));return;}
            else if(op==0x9530&&catalogPreview!=null){
                if(catalogPreviewDropsTransport){socket.close();return;}
                int offset=(int)u32(bytes,26),count=(int)u32(bytes,30);
                long handle=u32(bytes,18);
                yes(handle>=0x29000025L&&handle<=0x29000027L&&u32(bytes,22)==0&&count==10240);
                data=Arrays.copyOfRange(catalogPreview,offset,catalogPreviewWhole?catalogPreview.length:Math.min(offset+count,catalogPreview.length));
                socket.input.add(frame(9,concat(le32(tx),le64(catalogPreviewWhole?-1:data.length))));
                socket.input.add(frame(12,concat(le32(tx),data)));
                socket.input.add(frame(7,concat(le16(0x2001),le32(tx),le32(data.length),le32(invalidPreviewTotal?1:catalogPreview.length))));
                return;
            }
            else if(op==0x1008&&queuePhoto!=null){
                yes(u32(bytes,18)==queueHandle());
                if(!queueAssigned||queueRead){socket.input.add(response(tx,0x200f));return;}
                data=new PtpObjectInfo.Builder().storageId(1).objectFormat(queueRaw?0x380d:0x3801)
                        .compressedSize(queuePhoto.length).filename(queueRaw?"DSC_0037.NEF":"DSC_0037.JPG").build().toBytes();
            }
            else if(op==0x101b&&queuePhoto!=null){
                int offset=(int)u32(bytes,22),length=(int)u32(bytes,26);
                yes(queueAssigned&&!queueRead&&u32(bytes,18)==queueHandle()
                        &&offset<queuePhoto.length&&length<=queuePhoto.length-offset);
                queueRanges.add(length);
                queueRead=offset+length==queuePhoto.length;
                data=Arrays.copyOfRange(queuePhoto,offset,offset+length);
            }
            else if(op==0x90cf)data=new byte[28];
            else if(op==0x90cc)data=items.get((int)u32(bytes,18));
            else if(op==0x1014||op==0x1015){
                int code=(int)u32(bytes,18);
                byte[] value=code==0x500d?le32(100):le16(1);
                data=op==0x1015?value:concat(le16(code),le16(code==0x500d?6:4),new byte[]{0},value,value,new byte[]{0});
            }
            else throw new IOException("Unexpected test operation "+Integer.toHexString(op));
            socket.input.add(frame(9,concat(le32(tx),le64(data.length))));socket.input.add(frame(12,concat(le32(tx),data)));
            socket.input.add(response(tx+(wrongTransaction&&op==0x90cf?1:0),0x2001));
        }
    }
    private static final class FakeSocket extends Socket {
        final Peer peer;final boolean event;final QueuedInput input=new QueuedInput();final ByteArrayOutputStream pending=new ByteArrayOutputStream();volatile boolean closed;
        FakeSocket(Peer peer,boolean event){this.peer=peer;this.event=event;}
        public InputStream getInputStream(){return input;}
        public OutputStream getOutputStream(){return new OutputStream(){public void write(int b)throws IOException{write(new byte[]{(byte)b});}public void write(byte[] b,int off,int length)throws IOException{if(closed)throw new IOException("Closed fixture socket");pending.write(b,off,length);while(pending.size()>=8){byte[] all=pending.toByteArray();int size=(int)u32(all,0);if(size<8||size>1048576)throw new IOException("Invalid client frame");if(all.length<size)return;pending.reset();pending.write(all,size,all.length-size);peer.packet(FakeSocket.this,Arrays.copyOf(all,size));}}};}
        public void setSoTimeout(int timeout){input.setTimeout(timeout);}public void setTcpNoDelay(boolean value){}public boolean isConnected(){return true;}public boolean isClosed(){return closed;}
        public void close(){closed=true;input.close();}
    }
    private static final class QueuedInput extends InputStream {
        final ArrayDeque<Byte> bytes=new ArrayDeque<>();boolean closed,partialTimeout;int timeout=100;
        synchronized void setTimeout(int millis){timeout=Math.min(millis,100);}
        synchronized void add(byte[] value){for(byte b:value)bytes.addLast(b);notifyAll();}
        public synchronized int available(){return bytes.size();}
        public synchronized int read()throws IOException{while(bytes.isEmpty()&&!closed){try{wait(timeout);}catch(InterruptedException e){Thread.currentThread().interrupt();throw new InterruptedIOException();}if(timeout>0&&bytes.isEmpty()&&!closed)throw new SocketTimeoutException("Fixture input wait");}return bytes.isEmpty()?-1:bytes.removeFirst()&255;}
        public synchronized int read(byte[] out,int off,int length)throws IOException{if(length==0)return 0;int first=read();if(first<0)return -1;out[off]=(byte)first;if(partialTimeout){partialTimeout=false;SocketTimeoutException pause=new SocketTimeoutException("Delayed heartbeat frame");pause.bytesTransferred=1;throw pause;}int count=1;while(count<length&&!bytes.isEmpty())out[off+count++]=bytes.removeFirst();return count;}
        public synchronized void close(){closed=true;bytes.clear();notifyAll();}
    }
    private static byte[] profile(){byte[] bytes=new byte[36];bytes[0]=1;byte[] name="SOURCE".getBytes(StandardCharsets.US_ASCII);System.arraycopy(name,0,bytes,2,name.length);return bytes;}
    private static byte[] info(boolean slots){
        return slots
                ? infoWithOperations(0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009,0x90cc,0x90cd,0x90ce,0x90cf,0x1015)
                : infoWithOperations(0x1001,0x1002,0x1003,0x1004,0x1007,0x1008,0x1009);
    }
    private static byte[] infoWithOperations(int... operations){
        return infoWithProperties(new int[0],operations);
    }
    private static byte[] infoWithProperties(int[] properties,int... operations){
        return infoWithModelAndProperties("Z 6_2",properties,operations);
    }
    private static byte[] infoWithModelAndProperties(String model,int[] properties,int... operations){
        ByteArrayOutputStream ops=new ByteArrayOutputStream();
        put(ops,le32(operations.length));
        for(int op:operations)put(ops,le16(op));
        ByteArrayOutputStream props=new ByteArrayOutputStream();
        put(props,le32(properties.length));
        for(int property:properties)put(props,le16(property));
        return concat(le16(100),le32(10),le16(100),text("Fixture"),le16(0),ops.toByteArray(),le32(0),props.toByteArray(),le32(0),le32(0),text("NIKON CORPORATION"),text(model),text("1"),text("SERIAL-FIXTURE"));
    }
    private static byte[] text(String s){return s.isEmpty()?new byte[]{0}:concat(new byte[]{(byte)(s.length()+1)},(s+'\0').getBytes(StandardCharsets.UTF_16LE));}
    private static byte[] response(long tx,int code){return frame(7,concat(le16(code),le32(tx)));}
    private static byte[] frame(long type,byte[] payload){return concat(le32(payload.length+8),le32(type),payload);}
    private static byte[] le16(long n){return new byte[]{(byte)n,(byte)(n>>>8)};}private static byte[] le32(long n){return new byte[]{(byte)n,(byte)(n>>>8),(byte)(n>>>16),(byte)(n>>>24)};}private static byte[] le64(long n){return concat(le32(n),le32(n>>>32));}
    private static long u32(byte[] b,int o){return (b[o]&255L)|(b[o+1]&255L)<<8|(b[o+2]&255L)<<16|(b[o+3]&255L)<<24;}private static int u16(byte[] b,int o){return (b[o]&255)|(b[o+1]&255)<<8;}
    private static void put(ByteArrayOutputStream out,byte[] b){out.write(b,0,b.length);}private static byte[] concat(byte[]...parts){ByteArrayOutputStream out=new ByteArrayOutputStream();for(byte[] part:parts)put(out,part);return out.toByteArray();}
}
