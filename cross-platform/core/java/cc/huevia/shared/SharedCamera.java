package cc.huevia.shared;

import cc.huevia.album.*;
import cc.huevia.library.SharedJson;
import cc.huevia.ptp.*;
import java.io.*;
import java.net.SocketTimeoutException;
import java.nio.file.*;
import java.security.*;
import java.util.*;
import java.util.function.*;

/** Shared read-only photo session. Handles are scoped to the connection that enumerated them. */
public final class SharedCamera {
    private static final int[] ALBUM_READ_OPERATIONS = {
        PtpConstants.GET_STORAGE_IDS, PtpConstants.GET_OBJECT_HANDLES,
        PtpConstants.GET_OBJECT_INFO, PtpConstants.GET_OBJECT
    };

    public interface Connectors {
        PtpIpClient.SocketConnector create(String host,int port,boolean fuji)throws IOException;
        default PtpIpClient.SocketConnector createHotspot(String host,int port)throws IOException {
            throw new IOException("当前平台尚未提供手机热点连接通道。");
        }
    }
    public interface FujifilmRoute { WifiEndpoint select(int port)throws IOException; }
    public interface FujifilmWifiJoin {
        WifiEndpoint select(String ssid,String password,int port,BooleanSupplier cancel)throws IOException;
    }
    public static final class WifiEndpoint implements AutoCloseable {
        public final String host;
        public final PtpIpClient.SocketConnector connector;
        private final Runnable release;
        public WifiEndpoint(String host,PtpIpClient.SocketConnector connector){this(host,connector,()->{});}
        public WifiEndpoint(String host,PtpIpClient.SocketConnector connector,Runnable release){this.host=host;this.connector=connector;this.release=release;}
        @Override public void close(){release.run();}
    }
    public interface WiredConnections {
        String devices()throws IOException;
        PhotoCameraClient create(String id)throws IOException;
        default PhotoCameraClient createForRecovery(String id)throws IOException{throw new IOException("当前平台未提供 USB 会话恢复。");}
        default SharedSlots.Transport openSlots(String id)throws IOException{throw new IOException("此设备未提供原始 PTP 优化校准通道。");}
        default SharedSlots.Transport adoptSlots(String id,PhotoCameraClient photo)throws IOException{return null;}
        default SharedWiredRemote.Wire remoteWire(PhotoCameraClient photo)throws IOException{return null;}
    }
    private WiredConnections wired;
    private volatile String transport="wifi";
    private volatile boolean phoneHotspot;
    private volatile SharedCameraMaintenance maintenance;
    private volatile Runnable maintenanceObserver;
    private volatile boolean maintenanceConnecting;
    private volatile String maintenanceJob="",connectionNotice="";
    interface Clients { PhotoCameraClient create(PtpIpClient.SocketConnector connector,boolean fuji); }
    private final File root;
    private final Connectors connectors;
    private FujifilmRoute fujifilmRoute;
    private FujifilmWifiJoin fujifilmWifiJoin;
    private WifiEndpoint joinedWifi;
    private final Clients clients;
    private final SharedCameraPreviews previews;
    private final LongSupplier clock;
    private SharedCameraLiveDiscovery live;
    private SharedRemote remote;
    private volatile SharedSlots slots;
    private SharedCameraRawPairing rawPairing;
    private String slotsSession="",slotsHost="",slotsDevice="",slotsCameraId="",slotsTransport="";
    private int slotsPort;
    private volatile PhotoCameraClient client;
    private ActiveRequest activeRequest;
    private static final class ActiveRequest {
        final String job;final boolean transportWork;volatile boolean cancelled;boolean transportFinished;
        ActiveRequest(String job,String operation){this.job=job==null?"":job;transportWork=!operation.equals("camera.status")&&!operation.equals("camera.diagnostics")&&!operation.equals("camera.usb.devices")&&!operation.equals("camera.slots.status")&&!operation.equals("camera.disconnect");}
    }
    // Only memory ownership transitions hold this lock; wire I/O and close run outside.
    private final Object transportOwnership=new Object();
    private volatile long transportRevision;
    private int transportsClosing;
    private String session="";
    private String heartbeatSession="";
    private int heartbeatFailures;
    private static final int MAX_HEARTBEAT_FAILURES=3;
    private RecoveryTarget recoveryTarget;
    private static final class RecoveryTarget {
        final String session, cameraId, host, protocol, wifiMode, recoveredFrom;
        final int port;
        RecoveryTarget(String session,String cameraId,String host,int port,String protocol,String wifiMode,String recoveredFrom){
            this.session=session;this.cameraId=cameraId;this.host=host;this.port=port;this.protocol=protocol;this.wifiMode=wifiMode;this.recoveredFrom=recoveredFrom;
        }
    }
    private String downloadCameraId="";
    private boolean downloadTrusted;
    private List<Long> resolveHandles;
    private PtpDeviceInfo device;
    private volatile HotspotPairing pendingHotspotPairing;
    private static final class HotspotPairing {
        final PtpIpClient client;
        final String id=UUID.randomUUID().toString();
        final String code;
        final long created;
        HotspotPairing(PtpIpClient client,String code,long created){this.client=client;this.code=code;this.created=created;}
        boolean expired(long now){return now-created>=60_000_000_000L;}
    }
    private boolean largeThumbnailUnavailable;
    private boolean indexedRaw,indexReady,photoReadsAvailable,nikonHotspotAlbumDenied;
    private int unavailableStorages;
    private final List<Long> handles=new ArrayList<>();
    private final Map<Long,PtpObjectInfo> observed=new LinkedHashMap<>();
    private static final class CatalogOriginal {
        final PtpObjectInfo info,listed;
        final int operation;
        CatalogOriginal(PtpObjectInfo info,PtpObjectInfo listed,int operation){this.info=info;this.listed=listed;this.operation=operation;}
    }
    private final Map<Long,CatalogOriginal> catalogOriginals=new LinkedHashMap<>();
    private Map<Long,PtpObjectInfo> nikonCatalog;
    private static final int[] CATALOG_PREVIEW_OPS={PtpIpClient.NIKON_CATALOG_PREVIEW,0x90c4,0x100a};
    private static final int[] CATALOG_GRID_OPS={0x100a,0x90c4,PtpIpClient.NIKON_CATALOG_PREVIEW};
    private static final long CATALOG_COMPACT_TIMEOUT_NANOS=8_000_000_000L;
    private final Set<Integer> unsupportedCatalogPreviews=new HashSet<>(),disconnectedCatalogPreviews=new HashSet<>();
    private int preferredCatalogPreview;
    private String failedNikonPreviewEndpoint="",failedPreviewCameraId="",previewRecoverySession="";
    public SharedCamera(String root,Connectors connectors)throws IOException{this(root,connectors,(connector,fuji)->fuji?new FujifilmPhotoClient(connector):new PtpIpClient(connector));ConnectionTrace.configure(new File(this.root,"camera-trace.log"));}
    public SharedCamera(String root,Connectors connectors,WiredConnections wired)throws IOException{this(root,connectors);this.wired=wired;}
    public void setFujifilmRoute(FujifilmRoute route){fujifilmRoute=route;}
    public void setFujifilmWifiJoin(FujifilmWifiJoin join){fujifilmWifiJoin=join;}
    SharedCamera(String root,Connectors connectors,WiredConnections wired,LongSupplier clock)throws IOException{this(root,connectors,(connector,fuji)->fuji?new FujifilmPhotoClient(connector):new PtpIpClient(connector),clock);this.wired=wired;}
    SharedCamera(String root,Connectors connectors,Clients clients)throws IOException{this(root,connectors,clients,System::nanoTime);}
    SharedCamera(String root,Connectors connectors,Clients clients,LongSupplier clock)throws IOException{this.root=new File(root).getCanonicalFile();this.connectors=connectors;this.clients=clients;this.clock=clock;previews=new SharedCameraPreviews(this.root);}
    public void cancel(String job){if(job!=null&&!job.isEmpty())abortTransport(job);maintenanceChanged();}
    /** Can run from the host lifecycle thread without changing worker-owned indexes. */
    public void closeTransport(){abortTransport(null);maintenanceChanged();}
    public void setMaintenanceObserver(Runnable observer){maintenanceObserver=observer;notifyMaintenanceObserver();}
    public void setMaintenanceAllowed(boolean allowed){
        SharedCameraMaintenance clock=maintenance;
        if(clock==null&&allowed)synchronized(transportOwnership){if(maintenance==null)maintenance=new SharedCameraMaintenance(this);clock=maintenance;}
        if(clock!=null)clock.setAllowed(allowed);
    }
    /** Includes Wi-Fi connection preparation for Android's local-network demand, never heartbeats before readiness. */
    public boolean maintenanceActive(){SharedCameraMaintenance clock=maintenance;return clock!=null&&clock.allowed()&&(clock.active()||maintenanceConnecting&&transport.equals("wifi"));}
    /** A phone-hosted AP has no client Wi-Fi Network to request or retain. */
    public boolean requiresCameraWifiNetwork(){return maintenanceActive()&&!phoneHotspot;}
    public boolean cameraConnected(){PhotoCameraClient photo=client;SharedSlots control=slots;return photo!=null&&photo.isOpen()||control!=null&&control.isConnected();}
    public boolean maintenanceConnection(){return transport.equals("wifi")&&cameraConnected();}
    public boolean maintenancePhoneHotspot(){return phoneHotspot&&maintenanceConnection();}
    boolean maintenancePreparing(){return transport.equals("wifi")&&maintenanceConnecting;}
    void notifyMaintenanceObserver(){Runnable observer=maintenanceObserver;if(observer!=null)try{observer.run();}catch(RuntimeException ignored){}}
    private void maintenanceChanged(){SharedCameraMaintenance clock=maintenance;if(clock!=null)clock.reconcile();}
    String maintenanceJob(){return maintenanceJob;}
    private void heartbeatResponse(String expected,PtpResponseException response){
        heartbeatFailures=0;
        // A complete busy/refused response proves liveness. These two instead invalidate the session.
        if(response.responseCode()==0x2003||response.responseCode()==0x2004)heartbeatFailure(expected,false);
    }
    private void heartbeatFailure(String expected,boolean usable){
        if(!heartbeatSession.equals(expected)){heartbeatSession=expected;heartbeatFailures=0;}
        if(usable&&++heartbeatFailures<MAX_HEARTBEAT_FAILURES){
            ConnectionTrace.mark("WIFI_HEARTBEAT_RETRY");
            return;
        }
        String owned;
        synchronized(transportOwnership){
            if(activeRequest==null||activeRequest.cancelled)return;
            connectionNotice="相机 Wi-Fi 连接已中断。";owned=activeRequest.job;
        }
        abortTransport(owned);
    }
    /** Skip busy actors; a stale clock must recheck ownership after acquiring the worker monitor. */
    boolean maintain(BooleanSupplier cancelled)throws IOException{
        long revision;
        synchronized(transportOwnership){if(activeRequest!=null||transportsClosing>0||!maintenanceConnection())return false;revision=transportRevision;}
        synchronized(this){
            synchronized(transportOwnership){if(activeRequest!=null||transportsClosing>0||revision!=transportRevision||!maintenanceConnection()||cancelled.getAsBoolean())return false;}
            if(remote!=null&&remote.isViewing())return false;
            String expected=slots!=null&&slots.isConnected()?slotsSession:session;
            String job="camera-heartbeat-"+UUID.randomUUID();maintenanceJob=job;
            try{request("camera.keepAlive",SharedJson.encode(SharedRuntime.map("session",expected)),job,()->false,value->{});return true;}
            finally{if(maintenanceJob.equals(job))maintenanceJob="";}
        }
    }
    private void abortTransport(String expectedJob){
        PhotoCameraClient current;SharedSlots.Transport channel;WifiEndpoint wifi;
        synchronized(transportOwnership){
            ActiveRequest request=activeRequest;
            if(expectedJob!=null){
                if(request==null||!expectedJob.equals(request.job)||request.cancelled)return;
                request.cancelled=true;if(!request.transportWork||request.transportFinished)return;
            }else if(request!=null)request.cancelled=true;
            // Detach before closing so no later operation can reuse an in-flight owner.
            maintenanceConnecting=false;transportRevision++;current=client;client=null;channel=slots==null?null:slots.transportSnapshot();
            wifi=joinedWifi;joinedWifi=null;
            if(channel!=null)slots.detachTransport(channel);
            if(current!=null||channel!=null||wifi!=null)transportsClosing++;
        }
        closeDetachedTransport(current,channel,wifi);
    }
    /** The caller has already detached and registered these exact owners. */
    private void closeDetachedTransport(PhotoCameraClient current,SharedSlots.Transport channel,WifiEndpoint wifi){
        if(current==null&&channel==null&&wifi==null)return;
        try{try{if(current!=null)current.close();}finally{try{if(channel!=null)channel.close();}finally{if(wifi!=null)wifi.close();}}}
        finally{synchronized(transportOwnership){transportsClosing--;transportOwnership.notifyAll();}}
    }
    public synchronized String request(String operation,String json,String job,BooleanSupplier cancel,DoubleConsumer progress)throws IOException{
        ActiveRequest request=new ActiveRequest(job,operation);
        synchronized(transportOwnership){
            // Native wired factories may return the same facade after its close completes.
            long deadline=System.nanoTime()+5_000_000_000L;
            while(transportsClosing>0){check(cancel);if(System.nanoTime()>=deadline)throw new java.net.SocketTimeoutException("等待上一相机通道关闭超时，请重试。");try{transportOwnership.wait(100);}catch(InterruptedException e){Thread.currentThread().interrupt();throw new InterruptedIOException("等待相机通道关闭已取消。");}}
            activeRequest=request;
        }
        BooleanSupplier stopped=()->cancel.getAsBoolean()||request.cancelled;
        boolean connecting=operation.equals("camera.connect")||operation.equals("camera.recover");
        String stage=connecting?"SHARED_CONNECT":operation.equals("camera.page")?"SHARED_PHOTO_PAGE":operation.equals("camera.thumbnail")?"SHARED_THUMBNAIL":operation.equals("camera.download")?"SHARED_DOWNLOAD":"SHARED_CAMERA_REQUEST";
        boolean traced=connecting||operation.equals("camera.page")||operation.equals("camera.download")||operation.equals("camera.thumbnail");
        if(traced)ConnectionTrace.mark(stage+"_BEGIN");
        try{Object value;try{value=execute(operation,SharedJson.object(json),stopped,progress);}finally{synchronized(transportOwnership){request.transportFinished=true;}}check(stopped);String result=SharedJson.encode(value);if(traced)ConnectionTrace.mark(stage+"_COMPLETE");return result;}
        catch(IOException|RuntimeException failure){
            if(traced)ConnectionTrace.mark(stage+"_FAILED");
            if(failure instanceof IOException)throw modelNeutralError((IOException)failure);
            throw failure;
        }
        finally{synchronized(transportOwnership){if(activeRequest==request)activeRequest=null;}if(connecting||operation.equals("camera.slots.open")||operation.equals("camera.slots.close"))maintenanceConnecting=false;maintenanceChanged();}
    }
    // The frozen Fujifilm driver reports these errors as plain text.
    private static IOException modelNeutralError(IOException failure){
        String message=failure.getMessage();
        if(message==null)return failure;
        switch(message){
            case "富士实验适配仅支持相机实际返回的 X-T20；请检查机型。":
                return new IOException("当前富士无线传图方式与这台相机不兼容。",failure);
            case "等待相机确认超时，请在 X-T20 上按 OK。":
                return new IOException("等待相机确认超时，请在相机上按 OK 确认。",failure);
            case "此富士无线协议版本暂未验证；当前适配面向 X-T20。":
                return new IOException("当前连接暂不支持这台相机的无线传图协议版本。",failure);
            case "相机未进入 X-T20 远程照片浏览模式，请重新连接。":
                return new IOException("相机未进入无线照片浏览模式，请重新开启「无线通信」并连接。",failure);
            case "富士 X-T20 不支持尼康大缩略图操作。":
                return new IOException("当前富士连接不支持大缩略图读取。",failure);
            case "富士 X-T20 当前仅支持 JPEG 下载。":
                return new IOException("当前富士连接仅支持 JPEG 下载。",failure);
            default:
                return failure;
        }
    }
    private Object execute(String operation,Map<String,Object> p,BooleanSupplier cancel,DoubleConsumer progress)throws IOException{
        return execute(operation,p,cancel,progress,null);
    }
    private Object execute(String operation,Map<String,Object> p,BooleanSupplier cancel,DoubleConsumer progress,RecoveryTarget recovering)throws IOException{
        if(operation.equals("camera.usb.devices")){if(wired==null)throw new IOException("本平台未提供 USB 相机接口。");return SharedJson.object(wired.devices());}
        if(operation.equals("camera.diagnostics"))return SharedRuntime.map("connected",client!=null&&client.isOpen(),"totalHandles",handles.size(),"observedObjects",observed.size(),"trace",ConnectionTrace.snapshot());
        if(operation.equals("camera.keepAlive")){
            check(cancel);
            HotspotPairing pairing=pendingHotspotPairing;
            if(!transport.equals("wifi")||remote!=null&&remote.isViewing()
                    ||pairing!=null&&!pairing.expired(clock.getAsLong()))return status();
            String expected=SharedRuntime.text(p,"session",64);
            if(slots!=null&&slots.isConnected()){
                if(!expected.equals(slotsSession))return status();
                try{slots.keepAlive(expected,cancel);}
                catch(PtpResponseException response){heartbeatResponse(expected,response);throw response;}
                catch(IOException|RuntimeException failure){heartbeatFailure(expected,slots.isConnected());throw failure;}
            }else{
                require(p);PhotoCameraClient photo=client;
                try{
                    if(photo instanceof PtpIpClient&&live!=null&&live.usesNikonQueue()){
                        ((PtpIpClient)photo).serviceNikonQueuePings();
                    }else if(photo instanceof PtpIpClient){
                        boolean storage=remote==null&&photoReadsAvailable;
                        byte[] bytes=((PtpIpClient)photo).readAlbumHeartbeat(storage);
                        if(storage){if(PtpStorageIds.parse(bytes).length>64)throw new IOException("相机存储空间数量超过浏览上限。");}
                        else PtpDeviceInfo.parseRedacted(bytes);
                    }else PtpDeviceInfo.parseRedacted(photo.readAlbumDeviceInfo());
                }catch(PtpResponseException response){heartbeatResponse(expected,response);throw response;}
                catch(IOException|RuntimeException failure){heartbeatFailure(expected,photo.isOpen()&&!photo.isProtocolUnconfirmed());throw failure;}
            }
            heartbeatFailures=0;
            check(cancel);return status();
        }
        if(operation.equals("camera.recover")){
            String expected=SharedRuntime.text(p,"session",64);
            Map<String,Object> current=status();
            if(!expected.isEmpty()&&expected.equals(current.get("session"))&&Boolean.TRUE.equals(current.get("connected")))return current;
            RecoveryTarget target=recoveryTarget;
            if(target==null||!target.session.equals(expected)||Boolean.TRUE.equals(current.get("connected")))
                throw new IOException("原相机会话已改变，请手动连接相机。");
            return execute("camera.connect",SharedRuntime.map("transport","wifi","wifiMode",target.wifiMode,
                    "protocol",target.protocol,"host",target.host,"port",target.port,"requireDisconnected",true),cancel,progress,target);
        }
        if(operation.equals("camera.disconnect")){
            // This check and close share the request monitor; stale callers never own a close.
            String expected=SharedRuntime.text(p,"session",64);Map<String,Object> current=status();
            boolean connected=Boolean.TRUE.equals(current.get("connected"));
            String ownedSession=connected?(String)current.get("session"):recoveryTarget==null?"":recoveryTarget.session;
            boolean directRecovery=Boolean.TRUE.equals(p.get("includeRecovered"))&&recoveryTarget!=null
                    &&recoveryTarget.session.equals(ownedSession)&&expected.equals(recoveryTarget.recoveredFrom);
            if(expected.isEmpty()||!expected.equals(ownedSession)&&!directRecovery){current.put("disconnected",false);current.put("stale",true);return current;}
            clearPreviewRecovery();disconnect();Map<String,Object> closed=status();closed.put("disconnected",true);closed.put("stale",false);return closed;
        }
        if(operation.equals("camera.connect")){
            String selected=SharedRuntime.text(p,"transport",16);boolean usb=selected.equals("usb");
            boolean recoverUsb=Boolean.TRUE.equals(p.get("recoverUsbSession"));
            if(!selected.isEmpty()&&!selected.equals("wifi")&&!usb)throw new IOException("相机连接方式无效。");
            String protocol=SharedRuntime.text(p,"protocol",32);if(!protocol.equals("nikon")&&!protocol.equals("fujifilm")||usb&&!protocol.equals("nikon"))throw new IOException("请选择受支持的相机协议。");
            boolean fuji=protocol.equals("fujifilm");
            String wifiMode=SharedRuntime.text(p,"wifiMode",32);
            if(!wifiMode.isEmpty()&&!wifiMode.equals("cameraHotspot")&&!wifiMode.equals("phoneHotspot"))throw new IOException("请选择受支持的 Wi-Fi 连接方式。");
            boolean hotspot=!usb&&wifiMode.equals("phoneHotspot");
            if(hotspot&&fuji)throw new IOException("手机热点连接目前仅用于尼康相机。");
            String ssid=fuji?SharedRuntime.text(p,"wifiSsid",32):"";
            if(!ssid.isEmpty()&&fujifilmWifiJoin==null)throw new IOException("当前系统请通过 Wi-Fi 设置连接相机热点。");
            String host=usb?"usb":SharedRuntime.text(p,"host",253).trim();
            if(!usb&&fuji&&host.isEmpty())host="192.168.0.1";
            int port=usb?0:SharedRuntime.integer(p,"port",fuji?55740:15740);
            if(!usb&&(host.isEmpty()||port<1||port>65535))throw new IOException("相机地址或端口无效。");
            String previewLease=SharedRuntime.text(p,"previewRecoverySession",64);
            boolean resumePreview=!previewLease.isEmpty();
            if(resumePreview&&(!hotspot||cameraConnected()||!previewLease.equals(previewRecoverySession)
                    ||!failedNikonPreviewEndpoint.equals(host+":"+port)))
                throw new IOException("原预览会话已改变，请手动连接相机。");
            if(resumePreview&&failedPreviewCameraId.isEmpty())
                throw new IOException("无法确认原相机身份，请手动重新连接相机。");
            if(usb&&wired==null)throw new IOException("本平台未提供 USB 相机接口。");
            if(recoverUsb&&!usb)throw new IOException("仅 USB 连接支持此会话恢复。");
            if((recoverUsb||Boolean.TRUE.equals(p.get("requireDisconnected")))&&Boolean.TRUE.equals(status().get("connected")))throw new IOException("已有相机连接，请断开后再连接这台相机。");
            if(usb&&live!=null)throw new IOException("请先停止边拍边传，再切换为有线连接。");
            String usbId=usb?SharedRuntime.text(p,"deviceId",256):"";if(usb&&usbId.isEmpty())throw new IOException("请选择 USB 相机。");
            String replaceSession=SharedRuntime.text(p,"replaceSession",64);
            if(!replaceSession.isEmpty()){
                Map<String,Object> current=status();
                if(Boolean.TRUE.equals(current.get("connected"))&&!replaceSession.equals(current.get("session")))throw new IOException("相机连接已改变，请确认后重试连接。");
            }
            if(resumePreview)ConnectionTrace.mark("HOTSPOT_PREVIEW_RECOVERY");
            else if(recovering!=null)ConnectionTrace.mark("WIFI_SESSION_RECOVERY");
            // Reject an invalid local route before replacing a healthy session.
            PtpIpClient.SocketConnector hotspotConnector=hotspot?connectors.createHotspot(host,port):null;
            if(!resumePreview&&recovering==null)clearPreviewRecovery();
            if(resumePreview)previewRecoverySession=""; // A delayed second recovery cannot replace a newer connection.
            disconnect(recovering==null);transport=usb?"usb":"wifi";phoneHotspot=hotspot;maintenanceConnecting=!usb;notifyMaintenanceObserver();
            ConnectAttempt attempt=new ConnectAttempt(cancel,progress);PhotoCameraClient next=null;WifiEndpoint joined=null;
            try{
                attempt.stage(usb?"等待外接相机授权":"检查相机 Wi-Fi 通道",.05);check(attempt);
                if(!ssid.isEmpty()){
                    attempt.stage("等待系统连接相机 Wi-Fi",.065);
                    joined=fujifilmWifiJoin.select(ssid,SharedRuntime.text(p,"wifiPassword",64),port,attempt);
                    host=joined.host;next=clients.create(joined.connector,true);
                }else if(!usb&&fuji&&Boolean.TRUE.equals(p.get("automaticHost"))&&fujifilmRoute!=null){
                    WifiEndpoint endpoint=fujifilmRoute.select(port);
                    host=endpoint.host;
                    next=clients.create(endpoint.connector,true);
                }else if(usb){
                    next=recoverUsb?wired.createForRecovery(usbId):wired.create(usbId);
                }else next=clients.create(hotspot?hotspotConnector:connectors.create(host,port,fuji),fuji);
                attempt.own(next);check(attempt);
                attempt.stage(usb?"打开外接相机会话并准备目录":"连接相机通道",usb?.4:.1);
                final int[] channels={0};
                next.setConnectionStageListener(stage->{
                    if(stage==PhotoCameraClient.ConnectionStage.WAITING_CONFIRMATION)attempt.stage("等待相机确认连接",.2);
                    else if(stage==PhotoCameraClient.ConnectionStage.READING_PHOTOS)attempt.stage("准备读取相机照片",.55);
                    else if(fuji)attempt.stage("建立富士传图会话",.4);
                    else attempt.stage(channels[0]++==0?"连接相机通道":"建立事件通道与相机会话",channels[0]==1?.1:.4);
                });
                byte[] guid=guid(),info=next.connect(host,port,guid,"Huevia");
                PtpDeviceInfo capabilities=PtpDeviceInfo.parseRedacted(info);
                check(attempt);attempt.stage("检查相机读取能力",.6);
                if(!fuji&&!capabilities.isNikonCamera())throw new IOException("相机未确认尼康协议身份。");
                boolean canReadAlbum=hasAlbumReadOperations(capabilities,hotspot?"HOTSPOT_ALBUM_INITIAL_MISSING":null);
                if(hotspot&&!canReadAlbum){
                    // The first GetDeviceInfo preceded OpenSession. Recheck capabilities in the open session.
                    info=next.readAlbumDeviceInfo();
                    check(attempt);
                    capabilities=PtpDeviceInfo.parseRedacted(info);
                    if(!capabilities.isNikonCamera())throw new IOException("相机未确认尼康协议身份。");
                    canReadAlbum=hasAlbumReadOperations(capabilities,"HOTSPOT_ALBUM_SESSION_MISSING");
                }
                if(!canReadAlbum&&!hotspot)throw new IOException("相机未提供照片读取能力。");
                photoReadsAvailable=canReadAlbum;
                if(hotspot)traceHotspotToolCapabilities(capabilities);
                device=capabilities;
                session=UUID.randomUUID().toString();PtpDeviceInfo identityInfo=device;
                try{identityInfo=PtpDeviceInfo.parse(info);}catch(PtpProtocolException optionalSerial){}
                downloadIdentity(next,identityInfo);resolveHandles=null;largeThumbnailUnavailable=false;
                if(recovering!=null&&(!downloadTrusted||!recovering.cameraId.equals(downloadCameraId))){
                    recoveryTarget=null;
                    throw new IOException("此地址的相机身份已改变，请手动选择相机。");
                }
                nikonCatalog=null;catalogOriginals.clear();preferredCatalogPreview=0;
                unsupportedCatalogPreviews.clear();
                boolean samePreviewCamera=downloadTrusted&&downloadCameraId.equals(failedPreviewCameraId)
                        &&failedNikonPreviewEndpoint.equals(nikonPreviewEndpoint(next));
                if(resumePreview&&!samePreviewCamera)
                    throw new IOException("此地址的相机身份已改变，请手动选择相机。");
                if((resumePreview||recovering!=null)&&samePreviewCamera)
                    unsupportedCatalogPreviews.addAll(disconnectedCatalogPreviews);
                previewRecoverySession="";
                attempt.stage("相机连接已建立",.7);check(attempt);
                attempt.complete(joined);joined=null;
                recoveryTarget=!usb&&downloadTrusted?new RecoveryTarget(session,downloadCameraId,host,port,protocol,hotspot?"phoneHotspot":"cameraHotspot",recovering==null?"":recovering.session):null;
                connectionNotice="";progress.accept(1);return status();
            }catch(IOException|RuntimeException failure){if(next!=null)next.close();client=null;session="";attempt.rethrowIfStopped();throw failure;}
            finally{attempt.close();if(next!=null)next.setConnectionStageListener(null);if(joined!=null)joined.close();}
        }
        if(operation.equals("camera.status"))return status();
        if(operation.startsWith("camera.pairing."))return hotspotPairing(operation,p,cancel);
        // Remote and Picture Control each own a separate, explicitly granted state machine.
        if(operation.equals("camera.slots.open")){maintenanceConnecting=transport.equals("wifi");return openSlots(p,cancel);}
        if(operation.startsWith("camera.slots.")){
            if(slots==null)throw new IOException("预设槽位尚未读取。");
            if(operation.equals("camera.slots.close")){
                maintenanceConnecting=transport.equals("wifi");
                long revision=transportRevision;
                PhotoCameraClient album=slots.releaseAlbum(SharedRuntime.text(p,"session",64));
                Object closed=slots.request(operation,p,cancel);slots=null;
                if(restoreAlbum(album,revision,cancel))slotsSession="";return closed;
            }
            return slots.request(operation,p,cancel);
        }
        if(operation.equals("camera.remote.open")){
            require(p);if(live!=null)throw new IOException("请先停止边拍边传，再打开遥控拍摄。");
            if(remote!=null){remote.close();remote=null;}
            rawPairing=null;
            SharedRemote next=new SharedRemote(root);
            try{Object opened=transport.equals("usb")&&wired!=null
                    ?next.openWired(client,wired.remoteWire(client),session):next.open(client,device,session,phoneHotspot);
                remote=next;return opened;}
            catch(IOException|RuntimeException error){next.close();throw error;}
        }
        if(operation.startsWith("camera.remote.")){
            if(remote==null)throw new IOException("遥控会话尚未打开。");
            Object result=remote.request(operation,p,cancel);if(operation.equals("camera.remote.close"))remote=null;return result;
        }
        if(remote!=null)throw new IOException("遥控正在使用此会话，请返回相册后再操作。");
        require(p);PhotoCameraClient current=client;
        if(operation.equals("camera.live.start")){
            if(!device.isNikonCamera())throw new IOException("富士相机的无线模式暂不支持边拍边传，请拍摄后手动接收。");
            if(live!=null)throw new IOException("边拍边传已开启，请先停止当前拍摄项目。");
            PtpIpClient queue=usesNikonHotspotTransfer()? (PtpIpClient)current : null;
            if(queue==null&&!photoReadsAvailable)throw new IOException("当前连接未开放照片接收。");
            SharedCameraLiveDiscovery next=new SharedCameraLiveDiscovery(current,session,clock,liveCameraId(),liveTrusted(),queue);
            Map<String,Object> result=next.start(p,cancel);live=next;return result;
        }
        if(operation.startsWith("camera.live.")){
            if(live==null)throw new IOException("边拍边传尚未开启。");
            if(operation.equals("camera.live.poll"))return live.poll(p,cancel);
            if(operation.equals("camera.live.ack")){
                live.require(p);
                String original=live.usesNikonQueue()?new SharedLiveIngest(root).committedOriginalHash(p,live.cameraId()):null;
                if(live.usesNikonQueue()&&original==null)
                    throw new IOException("原片尚未保存到本次拍摄项目。已保留相机端的发送记录。");
                return live.ack(p,original,cancel,progress);
            }
            if(operation.equals("camera.live.stop")){
                live.require(p);
                return stopLive(current,!Boolean.FALSE.equals(p.get("preserveConnection")),cancel,progress);
            }
            throw new IOException("未知的边拍边传操作。");
        }
        boolean queuedDownload=live!=null&&live.usesNikonQueue()
                &&operation.equals("camera.download")&&p.containsKey("watchId");
        if(live!=null&&live.usesNikonQueue()&&!queuedDownload)
            throw new IOException("相机正在发送照片，请先停止边拍边传。");
        if(!photoReadsAvailable&&!queuedDownload)
            throw new IOException(usesNikonHotspotTransfer()
                    ?"当前手机热点连接只接收相机发送的照片。请使用「边拍边传」，或切换到相机热点浏览存储卡。"
                    :"当前连接未开放照片读取。要浏览或传照片，请使用相机热点或 USB 有线连接。");
        if(operation.equals("camera.catalog.prepareDownload"))return prepareCatalogDownloads(p,cancel);
        if(nikonCatalog!=null&&operation.startsWith("camera.raw."))
            throw new IOException("请切换到 RAW 原片查看，再选择要接收的照片。");
        if(operation.equals("camera.resolve"))return resolve(p,cancel);
        if(operation.equals("camera.raw.pair")){
            if(live!=null)throw new IOException("请先停止边拍边传，再核对 RAW 原文件。");
            long handle=number(p,"handle");PtpObjectInfo jpeg=observed.get(handle);if(jpeg==null)throw new IOException("请从当前相机照片选择 JPEG。");
            SharedCameraRawPairing next=new SharedCameraRawPairing(current,session,downloadTrusted,downloadCameraId);
            Object result=next.open(handle,jpeg,cancel);rawPairing=next;return result;
        }
        if(operation.startsWith("camera.raw.")){
            if(rawPairing==null)throw new IOException("RAW 配对库存尚未读取。");
            if(operation.equals("camera.raw.page"))return rawPairing.page(p);
            if(operation.equals("camera.raw.select")){PtpObjectInfo selected=rawPairing.select(p,cancel);long handle=number(p,"handle");observed.put(handle,selected);return SharedRuntime.map("session",session,"item",SharedCameraRawPairing.row(handle,selected));}
            throw new IOException("未知的 RAW 配对操作。");
        }
        if(operation.equals("camera.page")){
            int offset=SharedRuntime.integer(p,"offset",0),limit=SharedRuntime.integer(p,"limit",24);
            boolean raw=Boolean.TRUE.equals(p.get("raw")),refresh=Boolean.TRUE.equals(p.get("refresh"));
            if(refresh||!indexReady||indexedRaw!=raw){if(offset!=0)throw new IOException("刷新或切换相机格式须从第一页开始。");inventory(cancel,raw);}
            if(offset<0||offset>handles.size()||limit<1||limit>60)throw new IOException("相机分页参数无效。");
            if(nikonCatalog!=null)return nikonCatalogPage(offset,limit,cancel);
            List<Object> rows=new ArrayList<>();int cursor=offset,scanned=0;
            current.beginPhotoPage();try{
                while(cursor<handles.size()&&rows.size()<limit&&scanned++<300){check(cancel);long handle=handles.get(cursor++);PtpObjectInfo info;
                    try{info=PtpObjectInfo.parse(current.getData(0x1008,65536,handle));}
                    catch(PtpResponseException rejected){
                        if(rejected.responseCode()==0x2009)continue;
                        if(rejected.responseCode()==0x200f&&isNikonPhoneHotspot()){
                            ConnectionTrace.diagnosticReason("HOTSPOT_ALBUM_READ_REFUSED",0x1008,rejected.responseCode());
                            if(offset==0&&openNikonCatalog(null,cancel,raw)){
                                // The catalog is independently advertised. It does not authorize original-file reads.
                                return nikonCatalogPage(0,limit,cancel);
                            }
                            throw denyHotspotAlbum(rejected);
                        }
                        throw rejected;
                    }
                    PhotoFormat format=photoFormat(info);if(format!=(raw?PhotoFormat.NEF:PhotoFormat.JPEG))continue;
                    observed.put(handle,info);rows.add(row(handle,info));
                }
            }finally{current.endPhotoPage();}
            return photoPage(rows,cursor,false);
        }
        if(operation.equals("camera.thumbnail")){
            check(cancel);long handle=number(p,"handle");PtpObjectInfo info=observed.get(handle);
            if(info==null)throw new IOException("照片不属于当前浏览会话。");
            boolean grid=nikonCatalog!=null&&Boolean.TRUE.equals(p.get("gridPreview"));
            String key=previews.key(grid?session+"\nlist":session,handle,info.toBytes());
            File cached=Boolean.TRUE.equals(p.get("refresh"))?null:previews.cached(key);
            if(cached!=null)return SharedRuntime.map("session",session,"handle",handle,"path",cached.getPath());
            if(nikonCatalog!=null)return catalogThumbnail((PtpIpClient)current,handle,key,grid,cancel);
            same(info,PtpObjectInfo.parse(current.getData(0x1008,65536,handle)));
            check(cancel);
            byte[] jpeg=null;
            if(device.isNikonCamera()&&device.supportsOperation(0x90c4)&&!largeThumbnailUnavailable){
                try{jpeg=current.getLargeThumbnail(handle);}
                catch(PtpResponseException unsupported){
                    int code=unsupported.responseCode();
                    if(code!=0x2005&&code!=0x2010)throw unsupported;
                    if(code==0x2005)largeThumbnailUnavailable=true;
                }
            }
            if(jpeg==null){
                check(cancel);
                if(!device.supportsOperation(0x100a)){
                    throw new IOException("相机未提供缩略图，可接收原文件后查看。");
                }
                jpeg=current.getData(0x100a,SharedCameraPreviews.MAX_BYTES,handle);
            }
            check(cancel);
            same(info,PtpObjectInfo.parse(current.getData(0x1008,65536,handle)));
            check(cancel);
            File preview=previews.store(key,jpeg,cancel);return SharedRuntime.map("session",session,"handle",handle,"path",preview.getPath());
        }
        if(operation.equals("camera.download")){
            long handle=number(p,"handle");boolean liveDownload=p.containsKey("objectKey")||p.containsKey("watchId");
            CatalogOriginal catalog=nikonCatalog!=null&&!liveDownload?catalogOriginals.get(handle):null;
            PtpObjectInfo before=liveDownload?(live==null?null:live.authorize(p,handle))
                    :nikonCatalog==null?observed.get(handle):catalog==null?null:catalog.info;
            if(before==null&&nikonCatalog!=null&&!liveDownload)
                throw new IOException("请在相机照片中重新选择要下载的原片。");
            if(before==null)throw new IOException("照片不属于当前浏览会话。");
            PhotoFormat format=photoFormat(before);if(format==PhotoFormat.NEF&&!Boolean.TRUE.equals(p.get("raw")))throw new IOException("请明确选择下载 RAW 原文件。");
            if(before.compressedSize()<4||before.compressedSize()>512L*1024*1024)throw new IOException("相机照片大小超出范围。");
            boolean catalogSegments=catalog!=null&&catalog.operation!=0x1009;
            if(catalogSegments) verifyCatalogOriginal(handle,catalog,cancel);
            else{
                PtpObjectInfo fresh=downloadInfo(current,handle,liveDownload);
                try{same(before,fresh);}catch(IOException changed){if(liveDownload)live.invalidate(handle);throw changed;}
            }
            if(liveDownload&&p.containsKey("queueId"))throw new IOException("边拍边传与手动接收队列不能混用。");
            File directory=SharedDownloads.validateTransfer(root,p,downloadCameraId,downloadTrusted,session,before);
            boolean staged=!directory.getName().equals("originals");
            if(!directory.isDirectory()&&!directory.mkdirs())throw new IOException("无法创建照片目录。");
            File temporary=File.createTempFile("camera-",".part",directory);MessageDigest digest;
            try{digest=MessageDigest.getInstance("SHA-256");}catch(NoSuchAlgorithmException impossible){throw new AssertionError(impossible);}
            try{
                try(FileOutputStream output=new FileOutputStream(temporary);OutputStream bytes=new BufferedOutputStream(new DigestOutputStream(output,digest),65536)){
                    PhotoCameraClient.Progress transferProgress=(received,total)->{
                        if(total!=before.compressedSize()||received<0||received>total){current.close();throw new TransferSizeChanged();}
                        if(cancel.getAsBoolean())current.close();progress.accept(received/(double)total);
                    };
                    try{
                        if(queuedDownload)((PtpIpClient)current).readNikonAssignedPhotoTo(handle,before.compressedSize(),bytes,transferProgress);
                        else if(catalogSegments)((PtpIpClient)current).readNikonCatalogPhotoTo(device,catalog.operation,
                                handle,before.compressedSize(),bytes,transferProgress);
                        else current.readTo(0x1009,bytes,512L*1024*1024,before.compressedSize(),transferProgress,handle);
                    }catch(TransferSizeChanged changed){throw new IOException("相机文件大小已变化，请刷新目录后重试。",changed);}
                    catch(PtpResponseException denied){
                        if(!liveDownload&&nikonCatalog!=null&&denied.responseCode()==0x200f)
                            throw new IOException("相机拒绝读取所选原片。请刷新目录后重试。",denied);
                        throw denied;
                    }
                    bytes.flush();output.getFD().sync();
                }
                check(cancel);if(temporary.length()!=before.compressedSize())throw new IOException("原文件接收不完整。");
                // Nikon may retire the queue's one-file read grant as soon as its
                // last byte is served. The assigned handle and complete byte
                // count were verified during this transfer.
                if(catalogSegments)verifyCatalogOriginal(handle,catalog,cancel);
                else if(!queuedDownload){
                    PtpObjectInfo after=downloadInfo(current,handle,liveDownload);
                    try{same(before,after);}catch(IOException changed){if(liveDownload)live.invalidate(handle);throw changed;}
                }
                if(format==PhotoFormat.NEF)PhotoFormat.validateNef(temporary,before.compressedSize());else validateJpeg(temporary);
                StringBuilder hash=new StringBuilder();for(byte value:digest.digest())hash.append(String.format(Locale.ROOT,"%02x",value&255));
                check(cancel);String stem=staged?SharedRuntime.text(p,"itemId",32)+"-"+hash:hash.toString();
                File target=new File(directory,stem+(format==PhotoFormat.NEF?".nef":".jpg"));
                if(Files.isSymbolicLink(target.toPath()))throw new IOException("照片保存位置已变化。");
                if(target.exists()){if(!sameBytes(temporary,target))throw new IOException("已有原文件校验失败。");}else Files.move(temporary.toPath(),target.toPath(),StandardCopyOption.ATOMIC_MOVE);
                Map<String,Object> result=SharedRuntime.map("path",target.getPath(),"name",before.filename(),"sha256",hash.toString(),"bytes",target.length(),"raw",format==PhotoFormat.NEF);
                result.put("downloadCameraId",downloadCameraId);result.put("downloadTrusted",downloadTrusted);result.put("descriptor",SharedCameraMutationStore.sha(before.toBytes()));result.put("storage",before.storageId());result.put("capturedAt",before.captureDate());
                if(liveDownload){result.put("cameraId",live.cameraId());result.put("watchId",live.watchId());result.put("session",session);result.put("objectKey",p.get("objectKey"));result.put("storage",before.storageId());result.put("handle",handle);}
                try{if(!SharedDownloads.recordTransfer(root,p,result)&&staged)Files.deleteIfExists(target.toPath());}
                catch(IOException failure){if(staged)Files.deleteIfExists(target.toPath());throw failure;}
                if(queuedDownload)live.verifiedTransfer(handle,hash.toString());
                return result;
            }finally{Files.deleteIfExists(temporary.toPath());}
        }
        throw new IOException("未知的相机操作。");
    }
    private Map<String,Object> stopLive(PhotoCameraClient current,boolean preserveConnection,
                                        BooleanSupplier cancel,DoubleConsumer progress)throws IOException{
        boolean hotspotQueue=live.usesNikonQueue();
        live.stop(preserveConnection);
        live=null;
        if(preserveConnection&&hotspotQueue&&!current.isOpen()){
            check(cancel);
            String model=device.model(),cameraId=downloadCameraId;
            boolean trusted=downloadTrusted;
            long until=System.nanoTime()+10_000_000_000L;
            try{
                execute("camera.connect",SharedRuntime.map("transport","wifi","wifiMode","phoneHotspot","protocol","nikon",
                        "host",current.connectedHost(),"port",current.connectedPort()),
                        ()->cancel.getAsBoolean()||System.nanoTime()>=until,progress);
                if(!model.equals(device.model())||trusted&&(!downloadTrusted||!cameraId.equals(downloadCameraId)))
                    throw new IOException("恢复时相机身份已改变。");
                ConnectionTrace.mark("NIKON_QUEUE_STOP_RECONNECTED");
            }catch(IOException failure){
                disconnect();
                check(cancel);
                connectionNotice="边拍边传已停止，未能恢复手机热点连接，请重新连接相机。";
                ConnectionTrace.mark("NIKON_QUEUE_STOP_RECONNECT_FAILED");
            }finally{maintenanceConnecting=false;}
        }
        Map<String,Object> result=status();
        result.put("stopped",true);
        return result;
    }

    private void inventory(BooleanSupplier cancel,boolean raw)throws IOException{
        ConnectionTrace.mark("SHARED_INVENTORY_BEGIN");
        long[] storages=null;
        boolean catalog=nikonCatalog!=null;
        try{
            storages=photoStorageIds();
            if(catalog){
                readNikonCatalog(storages,cancel,raw);
            }else{
                readStandardPhotoIndex(storages,cancel,raw);
            }
        }catch(PtpResponseException rejected){
            int code=rejected.responseCode();
            if(!isNikonPhoneHotspot()||code!=0x200f&&!(catalog&&code==0x2005))throw rejected;
            int operation=storages==null?0x1004:catalog?0x9434:0x1007;
            ConnectionTrace.diagnosticReason("HOTSPOT_ALBUM_READ_REFUSED",operation,code);
            if(catalog||storages==null||!openNikonCatalog(storages,cancel,raw))throw denyHotspotAlbum(rejected);
        }
        ConnectionTrace.mark("SHARED_INVENTORY_COMPLETE");
    }
    private long[] photoStorageIds()throws IOException{
        long[] storages=PtpStorageIds.parse(client.getData(0x1004,4096));
        if(storages.length>64)throw new IOException("相机存储空间数量过多。");
        return storages;
    }
    private void readStandardPhotoIndex(long[] storages,BooleanSupplier cancel,boolean raw)throws IOException{
        Set<Long> unique=new LinkedHashSet<>();int unavailable=0;
        for(long storage:storages){check(cancel);long[] values;
            try{
                if(raw)values=PtpObjectHandles.parse(client.getData(0x1007,1024*1024,storage,0,0));
                else{
                    boolean filtered=true;
                    try{values=PtpObjectHandles.parse(client.getData(0x1007,1024*1024,storage,0x3801,0));}
                    catch(PtpResponseException unsupported){if(unsupported.responseCode()!=0x2014)throw unsupported;filtered=false;values=PtpObjectHandles.parse(client.getData(0x1007,1024*1024,storage,0,0));}
                    if(filtered&&values.length==0)values=PtpObjectHandles.parse(client.getData(0x1007,1024*1024,storage,0,0));
                }
            }catch(PtpResponseException error){if(error.responseCode()==0x2013){unavailable++;continue;}throw error;}
            for(long handle:values){if(handle==0||handle==0xffffffffL)throw new IOException("相机返回无效照片索引。");unique.add(handle);if(unique.size()>20000)throw new IOException("本版最多浏览 20000 个相机对象。");}}
        check(cancel);handles.clear();observed.clear();handles.addAll(unique);Collections.reverse(handles);
        indexedRaw=raw;indexReady=true;unavailableStorages=unavailable;
    }
    private boolean openNikonCatalog(long[] storages,BooleanSupplier cancel,boolean raw)throws IOException{
        if(!isNikonPhoneHotspot()||!device.supportsOperation(0x9434))return false;
        try{
            check(cancel);
            readNikonCatalog(storages==null?photoStorageIds():storages,cancel,raw);
            return true;
        }catch(PtpResponseException rejected){
            if(rejected.responseCode()==0x2005||rejected.responseCode()==0x200f)return false;
            throw rejected;
        }
    }
    private IOException denyHotspotAlbum(PtpResponseException cause){
        nikonHotspotAlbumDenied=true;
        photoReadsAvailable=false;
        indexReady=false;
        nikonCatalog=null;
        catalogOriginals.clear();
        handles.clear();
        observed.clear();
        ConnectionTrace.mark("NIKON_PC_ALBUM_READ_DENIED");
        return new IOException(usesNikonHotspotTransfer()
                ?"当前手机热点连接只接收相机发送的照片。打开「边拍边传」后拍摄新照片，或从机身回放菜单选片发送。"
                :"相机未向当前手机热点连接开放照片浏览。请切换到「相机热点」或「USB 有线」读取照片。",cause);
    }
    private Map<String,Object> nikonCatalogPage(int offset,int limit,BooleanSupplier cancel)throws IOException{
        List<Object> rows=new ArrayList<>();
        int end=Math.min(offset+limit,handles.size());
        for(int cursor=offset;cursor<end;cursor++){
            check(cancel);
            long handle=handles.get(cursor);
            PtpObjectInfo info=nikonCatalog.get(handle);
            observed.put(handle,info);
            Map<String,Object> photo=row(handle,info);
            photo.put("catalogOnly",true);
            rows.add(photo);
        }
        return photoPage(rows,end,true);
    }
    private Map<String,Object> prepareCatalogDownloads(Map<String,Object> p,BooleanSupplier cancel)throws IOException{
        if(nikonCatalog==null||live!=null)throw new IOException("相机目录已改变，请刷新后重新选择照片。");
        Object items=p.get("items");
        if(!(items instanceof List)||((List<?>)items).isEmpty()||((List<?>)items).size()>100)
            throw new IOException("每次请选择 1–100 张照片。");
        Map<Long,CatalogOriginal> granted=new LinkedHashMap<>();
        List<Object> result=new ArrayList<>();
        for(Object item:(List<?>)items){
            Map<String,Object> selection=SharedRuntime.object(item);
            long handle=number(selection,"handle");
            PtpObjectInfo listed=observed.get(handle);
            String descriptor=SharedRuntime.text(selection,"descriptor",64);
            if(listed==null||!descriptor.equals(SharedCameraMutationStore.sha(listed.toBytes()))
                    ||granted.containsKey(handle))
                throw new IOException("照片目录已改变，请刷新后重新选择。");
            CatalogOriginal original=resolveCatalogOriginal(handle,listed,cancel);
            if(original==null)return SharedRuntime.map("session",session,"originalsUnavailable",true);
            granted.put(handle,original);
            result.add(row(handle,original.info));
        }
        check(cancel);
        catalogOriginals.putAll(granted);
        return SharedRuntime.map("session",session,"items",result,"originalsUnavailable",false);
    }

    private CatalogOriginal resolveCatalogOriginal(long handle,PtpObjectInfo listed,BooleanSupplier cancel)throws IOException{
        PtpObjectInfo original=null;
        try{
            original=resolveInfo(handle,cancel);
            if(original==null||original.storageId()!=listed.storageId()||photoFormat(original)!=photoFormat(listed)
                    ||listed.compressedSize()>0&&listed.compressedSize()!=original.compressedSize()
                    ||!listed.captureDate().isEmpty()&&!original.captureDate().isEmpty()
                        &&!original.captureDate().startsWith(listed.captureDate()))
                throw new IOException("相机照片已变化，请刷新后重新选择。");
        }catch(PtpResponseException rejected){if(!catalogReadRejected(rejected))throw rejected;}

        PtpIpClient camera=(PtpIpClient)client;
        long size=original==null?listed.compressedSize():original.compressedSize();
        if(device.supportsOperation(PtpIpClient.NIKON_GET_OBJECT_SIZE)){
            check(cancel);
            try{
                long reported=camera.getNikonCatalogObjectSize(device,handle);
                if(reported<4||size>0&&reported!=size)throw new IOException("相机原片大小已变化，请刷新目录后重试。");
                size=reported;
            }catch(PtpResponseException rejected){if(!catalogReadRejected(rejected))throw rejected;}
        }
        if(size>=4&&size<=512L*1024*1024){
            for(int operation:new int[]{PtpIpClient.NIKON_GET_PARTIAL_OBJECT_EX,0x101b}){
                if(!device.supportsOperation(operation))continue;
                check(cancel);
                try{
                    byte[] header=camera.readNikonCatalogSegment(device,operation,handle,0,4);
                    if(!originalHeader(photoFormat(listed),header))
                        throw new IOException("相机返回的原片格式与所选照片不符。");
                    PtpObjectInfo info=original!=null?original:size==listed.compressedSize()?listed:
                            new PtpObjectInfo.Builder().storageId(listed.storageId()).objectFormat(listed.objectFormat())
                                    .compressedSize(size).filename(listed.filename()).captureDate(listed.captureDate()).build();
                    return new CatalogOriginal(info,listed,operation);
                }catch(PtpResponseException rejected){if(!catalogReadRejected(rejected))throw rejected;}
            }
        }
        return original==null?null:new CatalogOriginal(original,listed,0x1009);
    }

    private static boolean catalogReadRejected(PtpResponseException rejected){
        int code=rejected.responseCode();return code==0x2005||code==0x200f||code==0x201d;
    }

    private static boolean originalHeader(PhotoFormat format,byte[] header){
        if(format==PhotoFormat.JPEG)return header.length>=2&&(header[0]&255)==255&&(header[1]&255)==216;
        return header.length==4&&(Arrays.equals(header,new byte[]{'I','I',42,0})||Arrays.equals(header,new byte[]{'M','M',0,42}));
    }

    private void verifyCatalogOriginal(long handle,CatalogOriginal original,BooleanSupplier cancel)throws IOException{
        check(cancel);
        long storage=original.listed.storageId();
        Map<Long,PtpObjectInfo> fresh=NikonHotspotCatalog.photos(storage,((PtpIpClient)client).getNikonObjectMetadata(device,storage));
        PtpObjectInfo current=fresh.get(handle);
        if(current==null)throw new IOException("相机照片已移除，请刷新目录。");
        same(original.listed,current);
    }

    private Map<String,Object> photoPage(List<Object> rows,int cursor,boolean catalogOnly){
        return SharedRuntime.map("session",session,"items",rows,"nextOffset",cursor,
                "hasMore",cursor<handles.size(),"totalHandles",handles.size(),
                "unavailableStorages",unavailableStorages,"catalogOnly",catalogOnly);
    }
    private Map<String,Object> catalogThumbnail(PtpIpClient current,long handle,String key,boolean grid,BooleanSupplier cancel)throws IOException{
        String endpoint=nikonPreviewEndpoint(current);
        int[] operations=grid?CATALOG_GRID_OPS:CATALOG_PREVIEW_OPS;
        // Stick to compact-first for each grid photo even if a previous one needed a fallback.
        int preferred=grid?0:preferredCatalogPreview;
        long compactDeadline=grid?System.nanoTime()+CATALOG_COMPACT_TIMEOUT_NANOS:0;
        for(int i=-1;i<operations.length;i++){
            int op=i<0?preferred:operations[i];
            if(op==0||(i>=0&&op==preferred)||!device.supportsOperation(op)||unsupportedCatalogPreviews.contains(op))continue;
            // Retain the camera's full generation budget when compact previews are unavailable.
            long until=op==PtpIpClient.NIKON_CATALOG_PREVIEW?0:compactDeadline;
            byte[] jpeg;
            try{jpeg=readCatalogThumbnail(current,op,handle,until,cancel);}
            catch(PtpResponseException failure){
                int code=failure.responseCode();
                ConnectionTrace.diagnosticReason("NIKON_PC_THUMBNAIL_UNAVAILABLE",code,op);
                if(code==0x2005){unsupportedCatalogPreviews.add(op);continue;}
                // InvalidParameter can be specific to this catalog handle and preview command.
                if(code==0x200f||code==0x2010||code==0x201d)continue;
                if(code==0x2019||code==0x2009)return catalogPreviewUnavailable(handle,false);
                throw failure;
            }catch(IOException failure){
                check(cancel);
                if(!current.isOpen()){
                    if(!endpoint.equals(failedNikonPreviewEndpoint))disconnectedCatalogPreviews.clear();
                    failedNikonPreviewEndpoint=endpoint;
                    failedPreviewCameraId=downloadTrusted?downloadCameraId:"";
                    disconnectedCatalogPreviews.add(op);
                    previewRecoverySession=session;
                    connectionNotice="相机预览通道已断开，正在恢复手机热点连接。";
                    ConnectionTrace.mark("NIKON_PC_PREVIEW_TRANSPORT_LOST");
                    return SharedRuntime.map("session",session,"handle",handle,"catalogPreviewUnavailable",true,
                            "catalogPreviewSessionUnavailable",true,"catalogPreviewTransportLost",true);
                }
                if(failure instanceof SocketTimeoutException)continue;
                if(!(failure instanceof PtpProtocolException))throw failure;
                // A complete transaction can still contain malformed preview metadata.
                ConnectionTrace.mark("NIKON_PC_THUMBNAIL_INVALID");
                continue;
            }
            if(!SharedCameraPreviews.completeJpeg(jpeg))continue;
            check(cancel);
            File file=previews.store(key,jpeg,cancel);
            if(!grid)preferredCatalogPreview=op;
            return SharedRuntime.map("session",session,"handle",handle,"path",file.getPath());
        }
        for(int op:CATALOG_PREVIEW_OPS)
            if(device.supportsOperation(op)&&!unsupportedCatalogPreviews.contains(op))return catalogPreviewUnavailable(handle,false);
        return catalogPreviewUnavailable(handle,true);
    }
    private byte[] readCatalogThumbnail(PtpIpClient current,int op,long handle,long until,BooleanSupplier cancel)throws IOException{
        for(int attempt=0;;attempt++){
            check(cancel);
            try{
                return current.getNikonCatalogThumbnail(device,op,handle,until,cancel);
            }catch(PtpResponseException busy){
                if(busy.responseCode()!=0x2019||attempt>=1)throw busy;
                try{Thread.sleep(150);}
                catch(InterruptedException interrupted){Thread.currentThread().interrupt();throw new InterruptedIOException("缩略图读取已取消。");}
            }
        }
    }
    private Map<String,Object> catalogPreviewUnavailable(long handle,boolean sessionUnavailable){
        return SharedRuntime.map("session",session,"handle",handle,"catalogPreviewUnavailable",true,
                "catalogPreviewSessionUnavailable",sessionUnavailable);
    }
    private static String nikonPreviewEndpoint(PhotoCameraClient camera){
        return camera.connectedHost()+":"+camera.connectedPort();
    }
    private void clearPreviewRecovery(){
        previewRecoverySession="";failedPreviewCameraId="";failedNikonPreviewEndpoint="";
        disconnectedCatalogPreviews.clear();
    }
    private void readNikonCatalog(long[] storages,BooleanSupplier cancel,boolean raw)throws IOException{
        Map<Long,PtpObjectInfo> photos=new LinkedHashMap<>();
        int unavailable=0;
        for(long storage:storages){
            check(cancel);
            Map<Long,PtpObjectInfo> card;
            try{
                byte[] data=((PtpIpClient)client).getNikonObjectMetadata(device,storage);
                card=NikonHotspotCatalog.photos(storage,data);
            }catch(PtpResponseException error){
                if(error.responseCode()==0x2013){unavailable++;continue;}
                throw error;
            }
            for(Map.Entry<Long,PtpObjectInfo> photo:card.entrySet()){
                if(photos.putIfAbsent(photo.getKey(),photo.getValue())!=null)
                    throw new IOException("不同存储卡返回重复照片索引。");
                if(photos.size()>NikonHotspotCatalog.MAX_ENTRIES)
                    throw new IOException("本版最多浏览 20000 个相机对象。");
            }
        }
        check(cancel);
        handles.clear();observed.clear();catalogOriginals.clear();
        PhotoFormat selected=raw?PhotoFormat.NEF:PhotoFormat.JPEG;
        for(Map.Entry<Long,PtpObjectInfo> photo:photos.entrySet()){
            if(photoFormat(photo.getValue())==selected)handles.add(photo.getKey());
        }
        Collections.reverse(handles);
        nikonCatalog=photos;indexedRaw=raw;indexReady=true;unavailableStorages=unavailable;
        ConnectionTrace.mark("NIKON_PC_CATALOG_READY");
    }
    private Object openSlots(Map<String,Object> p,BooleanSupplier cancel)throws IOException {
        String requested=SharedRuntime.text(p,"session",64);check(cancel);
        if(slots!=null&&slots.isConnected()){
            if(!slotsSession.equals(requested))throw new IOException("槽位会话已变化。");
            return slots.request("camera.slots.status",p,cancel);
        }
        PhotoCameraClient original=client;boolean photo=original!=null&&original.isOpen();
        if(photo){
            require(p);if(live!=null||remote!=null)throw new IOException("请先停止边拍边传或遥控，再读取预设槽位。");
            SharedSlots.requireReadCapabilities(device);
            slotsTransport=transport;slotsHost=original.connectedHost();slotsPort=original.connectedPort();
            slotsDevice=slotsTransport.equals("usb")?slotsHost.substring(slotsHost.indexOf(':')+1):"";
            slotsCameraId=downloadCameraId;
        }else if(slotsSession.isEmpty()||!slotsSession.equals(requested))throw new IOException("请先连接相机，再读取槽位。");
        if(slots==null)slots=new SharedSlots(root);else slots.close();
        slotsSession=requested;
        long revision=transportRevision;BooleanSupplier stopped=()->cancel.getAsBoolean()||revision!=transportRevision;
        String nextSession=UUID.randomUUID().toString();boolean adopted=false;SharedSlots.Transport dedicated=null;
        try{
            if(photo){
                if(slotsTransport.equals("wifi")&&original instanceof PtpIpClient){
                    // The original API only transfers ownership here; it sends no PTP packet.
                    synchronized(transportOwnership){check(stopped);dedicated=SharedSlots.fromAlbum((PtpIpClient)original);client=null;slots.stage(dedicated,nextSession,slotsCameraId,downloadTrusted?downloadCameraId:"");slotsSession=nextSession;adopted=true;}
                }else if(slotsTransport.equals("usb")){
                    synchronized(transportOwnership){check(stopped);dedicated=wired.adoptSlots(slotsDevice,original);if(dedicated!=null){client=null;slots.stage(dedicated,nextSession,slotsCameraId,downloadTrusted?downloadCameraId:"");slotsSession=nextSession;adopted=true;}}
                    if(dedicated==null){synchronized(transportOwnership){check(stopped);client=null;}original.close();session="";}
                }else{synchronized(transportOwnership){check(stopped);client=null;}original.close();session="";}
                handles.clear();observed.clear();resolveHandles=null;indexReady=false;
            }
            check(stopped);
            if(dedicated==null)dedicated=slotsTransport.equals("usb")?wired.openSlots(slotsDevice):SharedSlots.wifi(phoneHotspot?connectors.createHotspot(slotsHost,slotsPort):connectors.create(slotsHost,slotsPort,false),slotsHost,slotsPort,guid());
            if(!adopted){synchronized(transportOwnership){check(stopped);slots.stage(dedicated,nextSession,slotsCameraId);slotsSession=nextSession;adopted=true;}}
            Object opened=slots.openStagedSession(stopped);
            check(stopped);slotsSession=nextSession;return opened;
        }catch(IOException|RuntimeException failure){
            if(!adopted&&dedicated!=null)dedicated.close();
            PhotoCameraClient album=null;
            if(adopted&&!stopped.getAsBoolean())try{album=slots.releaseAlbum(nextSession);}catch(IOException recovery){failure.addSuppressed(recovery);}
            slots.close();
            if(restoreAlbum(album,revision,stopped))slotsSession="";
            throw failure;
        }
    }
    private boolean restoreAlbum(PhotoCameraClient album,long revision,BooleanSupplier cancel){
        if(album==null)return false;
        boolean stopped=cancel.getAsBoolean(),accepted;
        synchronized(transportOwnership){accepted=!stopped&&revision==transportRevision&&album.isOpen();if(accepted){if(session.isEmpty())session=UUID.randomUUID().toString();handles.clear();observed.clear();resolveHandles=null;indexReady=false;client=album;}}
        if(!accepted)album.close();return accepted;
    }
    private Map<String,Object> status(){
        boolean active=client!=null&&client.isOpen(),slot=slots!=null&&slots.isConnected();
        boolean photos=active&&photoReadsAvailable,supportsLive=active&&device!=null&&device.isNikonCamera()
                &&(photos||usesNikonHotspotTransfer());
        return SharedRuntime.map("connected",active||slot,"mode",photos?"photos":active?"controls":slot?"slots":"none",
                "photoConnected",photos,"slotsConnected",slot,"inventoryReady",photos&&indexReady,
                "session",active?session:slot?slotsSession:"","model",device==null?"":device.model(),
                "recoveredFromSession",active&&recoveryTarget!=null&&recoveryTarget.session.equals(session)?recoveryTarget.recoveredFrom:"",
                "manufacturer",device==null?"":device.manufacturer(),"totalHandles",handles.size(),
                "cameraId",active&&device!=null?liveCameraId():"","trustedCamera",active&&liveTrusted(),
                "downloadCameraId",photos?downloadCameraId:"","downloadTrusted",photos&&downloadTrusted,
                "host",active?client.connectedHost():slot?slotsHost:"","port",active?client.connectedPort():slot?slotsPort:0,
                "transport",transport,"wifiMode",phoneHotspot?"phoneHotspot":"cameraHotspot","connectionNotice",connectionNotice,
                "previewRecoverySession",active||slot?"":previewRecoverySession,
                "nikonSendQueue",active&&usesNikonHotspotTransfer(),
                "hotspotAlbumDenied",active&&nikonHotspotAlbumDenied,
                "hotspotPairingAvailable",active&&phoneHotspot&&!photos&&client instanceof PtpIpClient&&PtpIpClient.supportsNikonWifiPairing(device),
                "supportsLive",supportsLive,"liveFormats",supportsLive?Arrays.asList("jpeg","raw","mixed"):Collections.emptyList(),
                "liveRawFormat",supportsLive?"NEF":"","live",live!=null);
    }
    private boolean isNikonPhoneHotspot(){
        return phoneHotspot&&client instanceof PtpIpClient&&device!=null&&device.isNikonCamera();
    }
    private boolean usesNikonHotspotTransfer(){
        if(!isNikonPhoneHotspot()||!photoReadsAvailable&&!nikonHotspotAlbumDenied)return false;
        String model=device.model().toUpperCase(Locale.ROOT).replaceAll("[^A-Z0-9]","");
        return model.equals("Z62")||model.equals("Z6II");
    }
    private void require(Map<String,Object> p)throws IOException{if(client==null||!client.isOpen()||!session.equals(SharedRuntime.text(p,"session",64)))throw new IOException("相机会话已改变，请重新连接后继续。");}
    public void disconnect(){disconnect(true);}
    private void disconnect(boolean forgetRecovery){if(forgetRecovery)recoveryTarget=null;WifiEndpoint wifi;synchronized(transportOwnership){transportRevision++;wifi=joinedWifi;joinedWifi=null;}pendingHotspotPairing=null;maintenanceConnecting=false;rawPairing=null;resolveHandles=null;downloadCameraId="";downloadTrusted=false;if(remote!=null){remote.close();remote=null;}if(slots!=null){slots.close();slots=null;}slotsSession="";if(live!=null){live.stop();live=null;}PhotoCameraClient current=client;client=null;try{if(current!=null)current.close();}finally{if(wifi!=null)wifi.close();}session="";device=null;handles.clear();observed.clear();indexReady=false;indexedRaw=false;nikonHotspotAlbumDenied=false;unavailableStorages=0;maintenanceChanged();}

    private Object hotspotPairing(String operation,Map<String,Object> p,BooleanSupplier cancel)throws IOException{
        require(p);check(cancel);
        PhotoCameraClient current=client;
        if(!phoneHotspot||photoReadsAvailable||!(current instanceof PtpIpClient)||remote!=null||live!=null||slots!=null&&slots.isConnected())
            throw new IOException("请从手机热点连接页开始配对。");
        PtpIpClient camera=(PtpIpClient)current;
        if(operation.equals("camera.pairing.begin")){
            pendingHotspotPairing=null;
            String code=camera.readNikonWifiPairingCode(device);
            check(cancel);
            HotspotPairing pairing=new HotspotPairing(camera,code,clock.getAsLong());
            pendingHotspotPairing=pairing;
            return SharedRuntime.map("pairingId",pairing.id,"codeLength",code.length());
        }
        HotspotPairing pairing=pendingHotspotPairing;
        if(pairing==null||pairing.client!=camera||!pairing.id.equals(SharedRuntime.text(p,"pairingId",64)))
            throw new IOException("配对请求已变化，请重新连接相机。");
        if(operation.equals("camera.pairing.cancel")){
            pendingHotspotPairing=null;
            return SharedRuntime.map("cancelled",true);
        }
        if(!operation.equals("camera.pairing.confirm"))throw new IOException("未知的相机配对操作。");
        if(pairing.expired(clock.getAsLong())){
            pendingHotspotPairing=null;
            throw new IOException("配对验证码已过期，请重新进入机身等待配对页面。");
        }
        if(!pairing.code.equals(SharedRuntime.text(p,"code",16)))return SharedRuntime.map("matched",false);
        pendingHotspotPairing=null;
        try{
            camera.confirmNikonWifiPairing(device);
        }catch(PtpResponseException refused){
            throw new IOException("机身未接受配对。请在相机上确认配对状态后重新连接。",refused);
        }catch(IOException unconfirmed){
            throw new IOException("未收到配对回执。请在机身核对配对状态后重新连接。",unconfirmed);
        }finally{
            disconnect();
        }
        return SharedRuntime.map("matched",true);
    }
    /** Per-phase PTP deadlines do not form a total deadline. This watchdog only
     * closes transport; the worker remains the sole owner of protocol/index state. */
    private final class ConnectAttempt implements BooleanSupplier {
        private final BooleanSupplier caller;
        private final ActiveRequest request;
        private final long started;
        private static final int ACTIVE=0,SUCCESS=1,TIMED_OUT=2,CANCELLED=3,RETIRED=4;
        private volatile int terminal=ACTIVE;
        private volatile String waiting="相机连接";
        private volatile double value=.05;
        private volatile PhotoCameraClient owned;
        private final Thread watchdog;
        ConnectAttempt(BooleanSupplier caller,DoubleConsumer progress){
            this.caller=caller;synchronized(transportOwnership){request=activeRequest;}started=clock.getAsLong();
            watchdog=new Thread(()->{
                while(terminal==ACTIVE){
                    boolean cancelled=caller.getAsBoolean();long now=clock.getAsLong();
                    if(cancelled)stop(CANCELLED);
                    else if(now-started>=75_000_000_000L)stop(TIMED_OUT);
                    else if(terminal==ACTIVE)try{progress.accept(value);}catch(RuntimeException ignored){}
                    if(terminal!=ACTIVE)return;
                    try{Thread.sleep(100);}catch(InterruptedException done){return;}
                }
            },"camera-connect-deadline");watchdog.setDaemon(true);watchdog.start();
        }
        void own(PhotoCameraClient next)throws IOException{
            synchronized(transportOwnership){if(terminal==ACTIVE&&!request.cancelled){owned=next;client=next;return;}}
            rethrowIfStopped();throw new InterruptedIOException("相机连接任务已结束。");
        }
        private void stop(int outcome){
            PhotoCameraClient closing=null;
            synchronized(transportOwnership){
                if(terminal!=ACTIVE)return;
                terminal=outcome;
                PhotoCameraClient candidate=owned;owned=null;
                if(candidate!=null&&client==candidate){closing=candidate;client=null;transportRevision++;transportsClosing++;}
            }
            closeDetachedTransport(closing,null,null);
        }
        void complete(WifiEndpoint wifi)throws IOException{
            // Check time outside the ownership lock, then compete for one terminal claim.
            boolean cancelled=caller.getAsBoolean();long now=clock.getAsLong();
            if(now-started>=75_000_000_000L)stop(TIMED_OUT);
            synchronized(transportOwnership){if(terminal==ACTIVE&&!cancelled&&request==activeRequest&&!request.cancelled){terminal=SUCCESS;joinedWifi=wifi;owned=null;return;}}
            stop(CANCELLED);rethrowIfStopped();throw new InterruptedIOException("相机连接任务已结束。");
        }
        void stage(String text,double value){waiting=text;this.value=value;}
        public boolean getAsBoolean(){int state=terminal;return state==TIMED_OUT||state==CANCELLED||caller.getAsBoolean();}
        void rethrowIfStopped()throws IOException{
            if(terminal==TIMED_OUT)throw new java.net.SocketTimeoutException(waiting+"超时（本次连接已达 75 秒），已关闭相机通道。请核对 Wi-Fi、本地网络权限及机身确认后重试。");
            if(terminal==CANCELLED||caller.getAsBoolean())throw new InterruptedIOException("相机连接已取消。");
        }
        void close(){synchronized(transportOwnership){if(terminal==ACTIVE)terminal=RETIRED;}watchdog.interrupt();}
    }
    private static void check(BooleanSupplier cancel)throws IOException{if(cancel.getAsBoolean())throw new InterruptedIOException("相机操作已取消。");}
    private PtpObjectInfo downloadInfo(PhotoCameraClient current,long handle,boolean liveDownload)throws IOException{
        try{return PtpObjectInfo.parse(current.getData(0x1008,65536,handle));}
        catch(PtpResponseException failure){
            if(liveDownload&&failure.responseCode()==0x2009)live.missing(handle);
            if(!liveDownload&&nikonCatalog!=null&&failure.responseCode()==0x200f)
                throw new IOException("相机拒绝读取所选原片。请刷新目录后重试。",failure);
            throw failure;
        }
    }
    private byte[] guid()throws IOException{File file=new File(root,"camera-client-guid.bin");if(file.isFile()){byte[] value=Files.readAllBytes(file.toPath());if(value.length==16)return value;}byte[] value=new byte[16];new SecureRandom().nextBytes(value);Files.write(file.toPath(),value);return value;}
    private static long number(Map<String,Object> p,String key)throws IOException{Object value=p.get(key);if(!(value instanceof Number)||((Number)value).doubleValue()!=((Number)value).longValue()||((Number)value).longValue()<1||((Number)value).longValue()>=0xffffffffL)throw new IOException("相机照片索引无效。");return ((Number)value).longValue();}
    private static Map<String,Object> row(long handle,PtpObjectInfo info){return SharedRuntime.map("handle",handle,"name",info.filename(),"bytes",info.compressedSize(),"width",info.imagePixWidth(),"height",info.imagePixHeight(),"capturedAt",info.captureDate(),"storage",info.storageId(),"descriptor",SharedCameraMutationStore.sha(info.toBytes()),"raw",photoFormat(info)==PhotoFormat.NEF);}
    private static boolean hasAlbumReadOperations(PtpDeviceInfo capabilities,String missingTrace){
        boolean supported=true;
        for(int op:ALBUM_READ_OPERATIONS){
            if(!capabilities.supportsOperation(op)){
                supported=false;
                if(missingTrace!=null)ConnectionTrace.diagnosticReason(missingTrace,1,op);
            }
        }
        return supported;
    }
    private static void traceHotspotToolCapabilities(PtpDeviceInfo capabilities){
        for(int op:new int[]{0x9201,0x9202,0x9203,0x9207,0x90cc,0x90cf,0x90cd,0x952b,0x935a,0x9434,0x90c4,0x100a,0x101b,PtpIpClient.NIKON_GET_OBJECT_SIZE,PtpIpClient.NIKON_GET_PARTIAL_OBJECT_EX,PtpIpClient.NIKON_CATALOG_PREVIEW}){
            ConnectionTrace.diagnosticReason("HOTSPOT_TOOL_CAPABILITY",capabilities.supportsOperation(op)?1:0,op);
        }
    }

    private String liveCameraId(){return transport.equals("usb")?downloadCameraId:SharedCameraLiveDiscovery.cameraId(client,device,session);}
    private boolean liveTrusted(){return transport.equals("usb")?downloadTrusted:SharedCameraLiveDiscovery.trusted(client);}
    private void downloadIdentity(PhotoCameraClient current,PtpDeviceInfo info){
        downloadCameraId=trustedPhotoIdentity(current,info);
        downloadTrusted=!downloadCameraId.isEmpty();
        if(!downloadTrusted)downloadCameraId=photoIdentityHash("session:"+session,info);
    }
    static String trustedPhotoIdentity(PhotoCameraClient current,PtpDeviceInfo info){
        if(current!=null&&SharedCameraLiveDiscovery.trusted(current))
            return photoIdentityHash("guid:"+current.cameraIdentity().toLowerCase(Locale.ROOT),info);
        String serial=SharedCameraMutationStore.serial(info.serialNumber());
        return serial.isEmpty()?"":photoIdentityHash("serial:"+serial,info);
    }
    private static String photoIdentityHash(String identity,PtpDeviceInfo info){
        return SharedCameraMutationStore.sha(("huevia-download-camera-v1\n"+identity+"\n"+info.manufacturer()+"\n"+info.model()).getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }
    public String downloadCameraId(){return downloadCameraId;}
    public boolean downloadTrusted(){return downloadTrusted;}
    private Object resolve(Map<String,Object> p,BooleanSupplier cancel)throws IOException {
        if(live!=null)throw new IOException("请先停止边拍边传，再恢复手动接收队列。");
        String descriptor=SharedRuntime.text(p,"descriptor",64);if(!descriptor.matches("[0-9a-f]{64}"))throw new IOException("下载描述符无效。");
        int offset=SharedRuntime.integer(p,"offset",0);if(offset<0)throw new IOException("下载核对位置无效。");
        if(nikonCatalog==null&&offset==0&&p.containsKey("handle")&&usesNikonHotspotTransfer()
                &&device.supportsOperation(0x9434))openNikonCatalog(null,cancel,false);
        if(nikonCatalog!=null){
            if(offset!=0||!p.containsKey("handle"))return SharedRuntime.map("match",null,"nextOffset",0,"hasMore",false);
            long handle=number(p,"handle");
            PtpObjectInfo listed=nikonCatalog.get(handle);
            CatalogOriginal original=listed==null?null:resolveCatalogOriginal(handle,listed,cancel);
            if(original==null||!descriptor.equals(SharedCameraMutationStore.sha(original.info.toBytes())))
                return SharedRuntime.map("match",null,"nextOffset",0,"hasMore",false);
            catalogOriginals.put(handle,original);
            return SharedRuntime.map("match",row(handle,original.info),"nextOffset",0,"hasMore",false);
        }
        if(offset==0&&p.containsKey("handle")){
            long handle=number(p,"handle");PtpObjectInfo info=resolveInfo(handle,cancel);
            if(info!=null&&descriptor.equals(SharedCameraMutationStore.sha(info.toBytes()))){observed.put(handle,info);return SharedRuntime.map("match",row(handle,info),"nextOffset",0,"hasMore",false);}
        }
        if(resolveHandles==null){LinkedHashSet<Long> all=new LinkedHashSet<>();long[] storage=PtpStorageIds.parse(client.getData(0x1004,4096));if(storage.length>64)throw new IOException("相机存储空间数量过多。");
            for(long id:storage){check(cancel);long[] found;try{found=PtpObjectHandles.parse(client.getData(0x1007,1024*1024,id,0,0));}catch(PtpResponseException missing){if(missing.responseCode()!=0x2013)throw missing;continue;}
                for(long handle:found){if(handle<1||handle>=0xffffffffL)throw new IOException("相机库存索引无效。");all.add(handle);if(all.size()>20000)throw new IOException("下载恢复最多核对 20000 个对象。");}}
            resolveHandles=new ArrayList<>(all);
        }
        if(offset>resolveHandles.size())throw new IOException("下载恢复库存已变化，请重新核对。");int end=Math.min(resolveHandles.size(),offset+128);
        for(int cursor=offset;cursor<end;cursor++){long handle=resolveHandles.get(cursor);PtpObjectInfo info=resolveInfo(handle,cancel);if(info!=null&&descriptor.equals(SharedCameraMutationStore.sha(info.toBytes()))){observed.put(handle,info);return SharedRuntime.map("match",row(handle,info),"nextOffset",cursor+1,"hasMore",false);}}
        return SharedRuntime.map("match",null,"nextOffset",end,"hasMore",end<resolveHandles.size());
    }
    private PtpObjectInfo resolveInfo(long handle,BooleanSupplier cancel)throws IOException{check(cancel);try{return PtpObjectInfo.parse(client.getData(0x1008,65536,handle));}catch(PtpResponseException missing){if(missing.responseCode()!=0x2009)throw missing;return null;}}
    static PhotoFormat photoFormat(PtpObjectInfo info){PhotoFormat format=PhotoFormat.of(info);if(format!=PhotoFormat.OTHER||info.objectFormat()==0x3001||info.associationType()!=0)return format;String name=info.filename().toLowerCase(Locale.ROOT);return name.matches("[^/\\\\\\p{Cntrl}]+\\.(jpg|jpeg)")?PhotoFormat.JPEG:PhotoFormat.OTHER;}
    private static final class TransferSizeChanged extends RuntimeException {private static final long serialVersionUID=1L;}
    private static void same(PtpObjectInfo a,PtpObjectInfo b)throws IOException{if(!Arrays.equals(a.toBytes(),b.toBytes()))throw new IOException("相机原文件已发生变化，未接收。");}
    private static boolean sameBytes(File a,File b)throws IOException{if(a.length()!=b.length())return false;try(InputStream aa=new FileInputStream(a);InputStream bb=new FileInputStream(b)){byte[] x=new byte[65536],y=new byte[65536];while(true){int n=aa.read(x);if(n==-1)return bb.read()==-1;int off=0;while(off<n){int m=bb.read(y,off,n-off);if(m<1)return false;off+=m;}for(int i=0;i<n;i++)if(x[i]!=y[i])return false;}}}
    private static void validateJpeg(File file)throws IOException{try(RandomAccessFile input=new RandomAccessFile(file,"r")){if(input.readUnsignedShort()!=0xffd8)throw new IOException("相机原文件不是 JPEG。");input.seek(input.length()-2);if(input.readUnsignedShort()!=0xffd9)throw new IOException("相机 JPEG 原文件不完整。");}}
}
