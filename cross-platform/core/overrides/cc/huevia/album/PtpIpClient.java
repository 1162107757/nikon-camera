package cc.huevia.album;

import cc.huevia.picturecontrol.PictureControlWriteValidation;
import cc.huevia.ptp.PtpContainer;
import cc.huevia.ptp.PtpResponseException;
import cc.huevia.ptp.PtpProtocolException;
import cc.huevia.ptp.PtpDeviceInfo;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.PushbackInputStream;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.Objects;
import java.util.Arrays;
import java.util.function.LongSupplier;

/** Bounded PTP/IP initiator with separate album and explicitly requested Picture Control modes. */
public final class PtpIpClient implements PhotoCameraClient {
    public interface SocketConnector { Socket connect(String host, int port, int timeoutMs) throws IOException; }
    /** Uses the phone's hotspot interface for both sockets of a single PTP/IP session. */
    @FunctionalInterface
    public interface PhoneHotspotConnector extends SocketConnector {}
    /** A setup timeout whose message identifies the failed channel/handshake phase. */
    public static final class SetupTimeoutException extends SocketTimeoutException {
        private SetupTimeoutException(String message, SocketTimeoutException cause) {
            super(message); initCause(cause);
        }
    }
    private static final int CONTROL_TIMEOUT = 30000;
    private static final int CONTROL_READ_TIMEOUT = 15000;
    private static final int NIKON_GET_PAIRING_CODE = 0x952b;
    private static final int NIKON_CONFIRM_PAIRING = 0x935a;
    private static final int NIKON_ADVANCED_TRANSFER = 0x9010;
    public static final int NIKON_CATALOG_PREVIEW = 0x9530;
    public static final int NIKON_GET_OBJECT_SIZE = 0x9421;
    public static final int NIKON_GET_PARTIAL_OBJECT_EX = 0x9431;
    private static final int GET_PARTIAL_OBJECT = 0x101b;
    private static final int NIKON_PART_BYTES = 1024 * 1024;
    private static final int NIKON_LARGE_PART_BYTES = 4 * NIKON_PART_BYTES;
    private static final int INVALID_PARAMETER = 0x201d;
    private static final int DOWNLOAD_TIMEOUT = 600000;
    private static final int DOWNLOAD_IDLE_TIMEOUT = 90000;
    private static final long MAX_DOWNLOAD = 512L * 1024 * 1024;
    private enum Mode { ALBUM_READ_ONLY, PICTURE_CONTROL }
    private final SocketConnector connector;
    private final Mode mode;
    private final ConnectionOwnership ownership;
    private final Object lifecycle;
    private final LongSupplier downloadClock;
    private volatile Socket commandSocket, eventSocket;
    private PushbackInputStream input;
    private OutputStream output;
    private volatile boolean closed = true;
    private volatile boolean sessionOpen;
    private volatile boolean protocolUnconfirmed;
    private volatile Runnable onClosed;
    private volatile java.util.function.LongConsumer onObjectAdded;
    private volatile java.util.function.Consumer<ConnectionStage> connectionStageListener;
    private String cameraIdentity = "";
    private boolean started;
    private boolean cancelled;
    private boolean pictureControlWriteAttempted;
    private int pictureControlDeletionTarget=-1;
    private boolean pictureControlWriteAcknowledged;
    private boolean pictureControlReadbackVerified;
    private byte[] pictureControlWrittenData;
    private int pictureControlWrittenTarget = -1;
    private long pictureControlWriteTransaction;
    private long lastPictureControlTransaction;
    private long nextTransaction = 1;
    private boolean transferredSession;
    private boolean handoffClaimed;
    private volatile String closeReason = "";
    private String connectedHost = "";
    private int connectedPort;
    private volatile RemoteOperations remoteOperations;
    private long nikonQueueTransaction, nikonQueueTrace, nikonAssignedHandle;
    private boolean nikonAssignedRead;
    private int nikonPartialLimit = NIKON_LARGE_PART_BYTES;
    private int nikonExtendedPartialLimit = NIKON_LARGE_PART_BYTES;

    /** The event reader follows the physical connection, not an obsolete API handle. */
    private static final class ConnectionOwnership {
        final long traceId = ConnectionTrace.nextConnectionId();
        PtpIpClient owner;
    }

    public PtpIpClient(SocketConnector connector) { this(connector, System::nanoTime); }

    /** Per-client monotonic clock injection for bounded original-download tests. */
    PtpIpClient(SocketConnector connector, LongSupplier downloadClock) {
        this(connector, Mode.ALBUM_READ_ONLY, new ConnectionOwnership(), downloadClock);
        ownership.owner = this;
    }

    private PtpIpClient(SocketConnector connector, Mode mode) {
        this(connector, mode, new ConnectionOwnership(), System::nanoTime);
        ownership.owner = this;
    }

    private PtpIpClient(SocketConnector connector, Mode mode, ConnectionOwnership ownership,
                        LongSupplier downloadClock) {
        this.connector = Objects.requireNonNull(connector);
        this.mode = mode;
        this.ownership = ownership;
        lifecycle = ownership;
        this.downloadClock = Objects.requireNonNull(downloadClock);
    }

    /** Creates a distinct instance; album instances can never gain upload permission. */
    public static PtpIpClient forPictureControl(SocketConnector connector) {
        return new PtpIpClient(connector, Mode.PICTURE_CONTROL);
    }

    /**
     * Moves this app-owned open album session without another socket or OpenSession.
     * Call only after the album worker has drained and retired its queued work.
     * The old read-only handle is permanently revoked; closing it is then inert.
     */
    public synchronized PtpIpClient transferToPictureControl() throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        if (remoteOperations != null) throw new IOException("遥控拍摄尚未结束，请先返回同步再导入预设。");
        checkClosed();
        synchronized (lifecycle) {
            requireAlbumSession();
            if (ownership.owner != this || protocolUnconfirmed || commandSocket == null || eventSocket == null
                    || input == null || output == null || nextTransaction < 1 || nextTransaction > 0xffffffffL) {
                throw new IOException("相册会话已失效，无法移交给预设导入。");
            }
            return transferOwnedConnection(nextTransaction, Mode.PICTURE_CONTROL);
        }
    }

    /**
     * Continues a completed registration as a new, explicitly owned PC facade.
     * Only this transport's acknowledged write and exact target readback can
     * authorize continuation; a rejected or uncertain attempt never rearms it.
     */
    public synchronized PtpIpClient transferAfterVerifiedPictureControlImport(long nextTransactionId)
            throws IOException {
        requireMode(Mode.PICTURE_CONTROL);
        checkClosed();
        synchronized (lifecycle) {
            requireOpen();
            if (ownership.owner != this || protocolUnconfirmed || !pictureControlWriteAttempted
                    || !pictureControlWriteAcknowledged || !pictureControlReadbackVerified
                    || pictureControlWrittenData == null || nextTransactionId < 1
                    || nextTransactionId > 0xffffffffL
                    || nextTransactionId != lastPictureControlTransaction + 1) {
                throw new IOException("本次登记尚未由同一连接完整确认并精确读回，不能延续或再次登记。");
            }
            return transferOwnedConnection(nextTransactionId, Mode.PICTURE_CONTROL);
        }
    }
    public synchronized PtpIpClient transferAfterVerifiedPictureControlDeletion(long nextTransactionId)throws IOException{
        requireMode(Mode.PICTURE_CONTROL);checkClosed();
        synchronized(lifecycle){
            requireOpen();
            if(ownership.owner!=this||protocolUnconfirmed||pictureControlDeletionTarget<201||!pictureControlWriteAttempted
                    ||!pictureControlWriteAcknowledged||!pictureControlReadbackVerified||nextTransactionId<1||nextTransactionId>0xffffffffL||nextTransactionId!=lastPictureControlTransaction+1)
                throw new IOException("删除尚未由同一连接响应并读回空槽，不能延续会话。");
            return transferOwnedConnection(nextTransactionId,Mode.PICTURE_CONTROL);
        }
    }

    /** Moves a healthy read-only PC owner to album mode without rearming a consumed write attempt. */
    public synchronized PtpIpClient transferToAlbum(long nextTransactionId) throws IOException {
        requireMode(Mode.PICTURE_CONTROL);
        checkClosed();
        requirePictureControlConnection();
        requirePictureControlSession(nextTransactionId);
        synchronized (lifecycle) {
            requireOpen();
            if (ownership.owner != this || protocolUnconfirmed || pictureControlWriteAttempted
                    || commandSocket == null || eventSocket == null || input == null || output == null
                    || nextTransactionId != lastPictureControlTransaction + 1) {
                throw new IOException("只有健康且未尝试登记的只读会话可以交给相册。");
            }
            return transferOwnedConnection(nextTransactionId, Mode.ALBUM_READ_ONLY);
        }
    }

    /** Caller holds both this API monitor and the physical ownership lock. */
    private PtpIpClient transferOwnedConnection(long nextTransactionId, Mode nextMode) {
        PtpIpClient next = new PtpIpClient(connector, nextMode, ownership, downloadClock);
        next.commandSocket = commandSocket; next.eventSocket = eventSocket;
        next.input = input; next.output = output;
        next.closed = false; next.sessionOpen = true; next.started = true;
        next.nextTransaction = nextTransactionId; next.transferredSession = true;
        if (nextMode == Mode.PICTURE_CONTROL) next.lastPictureControlTransaction = nextTransactionId - 1;
        next.connectedHost = connectedHost; next.connectedPort = connectedPort;
        next.cameraIdentity = cameraIdentity;
        // The physical event reader stays unique. New registration permission
        // belongs only to the new explicit owner; the old facade is revoked.
        ownership.owner = next;
        commandSocket = null; eventSocket = null; input = null; output = null;
        cancelled = true; closed = true; sessionOpen = false; onClosed = null; onObjectAdded = null;
        return next;
    }

    /** One-time backend claim; the returned transaction continues the album sequence. */
    public synchronized long claimTransferredSession() throws IOException {
        requireMode(Mode.PICTURE_CONTROL);
        return claimTransferredOwner();
    }

    /** One-time album claim; no command is sent and reads remain blocked until it succeeds. */
    public synchronized long claimTransferredAlbumSession() throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        return claimTransferredOwner();
    }

    public boolean isPendingAlbumHandoff() {
        synchronized (lifecycle) {
            return mode == Mode.ALBUM_READ_ONLY && ownership.owner == this && transferredSession
                    && !handoffClaimed && !closed && sessionOpen && !protocolUnconfirmed;
        }
    }

    private long claimTransferredOwner() throws IOException {
        checkClosed();
        synchronized (lifecycle) {
            requireOpen();
            if (ownership.owner != this || !transferredSession || handoffClaimed || protocolUnconfirmed) {
                throw new IOException("无线会话移交已消费或无效，不能重复接管。");
            }
            handoffClaimed = true;
            return nextTransaction;
        }
    }

    public synchronized byte[] connect(String host, int port, byte[] guid, String friendlyName) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        return connectInternal(host, port, guid, friendlyName, true);
    }

    /** Establishes both PTP/IP channels; the bounded Picture Control session owns Open/CloseSession. */
    public synchronized void connectForPictureControl(String host, int port, byte[] guid, String friendlyName)
            throws IOException {
        requireMode(Mode.PICTURE_CONTROL);
        connectInternal(host, port, guid, friendlyName, false);
    }

    private byte[] connectInternal(String host, int port, byte[] guid, String friendlyName, boolean album)
            throws IOException {
        synchronized (lifecycle) {
            if (started || cancelled) throw new IOException("无线连接实例已使用或已取消。");
            started = true;
        }
        if (host == null || host.trim().isEmpty() || port < 1 || port > 65535 || guid == null || guid.length != 16) {
            throw new IOException("无线连接地址或客户端标识无效。");
        }
        if (friendlyName == null || friendlyName.isEmpty() || friendlyName.length() > 80 || friendlyName.indexOf(0) >= 0) {
            throw new IOException("无线客户端名称无效。");
        }
        synchronized (lifecycle) {
            if (cancelled) throw new IOException("无线连接已取消。");
            connectedHost = host.trim(); connectedPort = port;
            closed = false;
        }
        String phase = "连接相机 Wi-Fi 通道";
        String diagnosticStage = "SETUP_COMMAND_SOCKET";
        long diagnosticStart = ConnectionTrace.diagnosticStarted(diagnosticStage);
        try {
            checkClosed();
            connectionStage(ConnectionStage.CONNECTING_CAMERA);
            Socket command = connector.connect(host, port, 5000);
            install(command, false);
            command.setTcpNoDelay(true);
            command.setSoTimeout(15000);
            input = new PushbackInputStream(command.getInputStream(), 8); output = command.getOutputStream();
            ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, 1, port, null);
            diagnosticStage = "SETUP_COMMAND_ACK"; diagnosticStart = ConnectionTrace.diagnosticStarted(diagnosticStage);
            byte[] name = (friendlyName + "\0").getBytes(StandardCharsets.UTF_16LE);
            ByteArrayOutputStream init = new ByteArrayOutputStream();
            init.write(guid.clone()); init.write(name); put32(init, 0x00010000);
            send(output, 1, init.toByteArray());
            phase = "等待相机确认连接";
            connectionStage(ConnectionStage.WAITING_CONFIRMATION);
            long commandDeadline = deadline(CONTROL_TIMEOUT);
            Header ack = header(input, commandDeadline, command, null, CONTROL_TIMEOUT);
            byte[] ackData = body(input, ack, 1024, commandDeadline, command, null, CONTROL_TIMEOUT);
            if (ack.type == 5) throw new IOException("相机拒绝无线连接。请在相机中确认连接，或检查其是否要求配对认证。");
            if (ack.type != 2 || ackData.length < 26) throw new IOException("相机没有返回受支持的无线握手。");
            long connectionNumber = u32(ackData, 0);
            validatePeerName(ackData);
            StringBuilder camera = new StringBuilder(32);
            for (int i = 4; i < 20; i++) camera.append(String.format(java.util.Locale.ROOT, "%02x", ackData[i] & 255));
            cameraIdentity = camera.toString();
            ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, 1, 0, null);
            phase = "连接相机事件通道";
            diagnosticStage = "SETUP_EVENT_SOCKET"; diagnosticStart = ConnectionTrace.diagnosticStarted(diagnosticStage);
            connectionStage(ConnectionStage.CONNECTING_CAMERA);
            Socket events = connectEventSocket(host, port);
            install(events, true);
            events.setTcpNoDelay(true); events.setSoTimeout(15000);
            ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, 1, port, null);
            diagnosticStage = "SETUP_EVENT_ACK"; diagnosticStart = ConnectionTrace.diagnosticStarted(diagnosticStage);
            ByteArrayOutputStream eventInit = new ByteArrayOutputStream(); put32(eventInit, connectionNumber);
            send(events.getOutputStream(), 3, eventInit.toByteArray());
            phase = "等待相机事件通道确认";
            long eventDeadline = deadline(CONTROL_TIMEOUT);
            Header eventAck = header(events.getInputStream(), eventDeadline, events, null, CONTROL_TIMEOUT);
            byte[] eventBody = body(events.getInputStream(), eventAck, 1024, eventDeadline, events, null, CONTROL_TIMEOUT);
            if (eventAck.type != 4 || eventBody.length != 0) throw new IOException("相机无线事件通道未建立。");
            ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, 1, 0, null);
            byte[] info = null;
            if (album) {
                phase = "读取相机信息";
                diagnosticStage = "SETUP_DEVICE_INFO"; diagnosticStart = ConnectionTrace.diagnosticStarted(diagnosticStage);
                info = receive(0x1001, 0, new long[0], 1024 * 1024, null, -1, null);
                ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, info.length, 0, null);
                phase = "打开相机会话";
                diagnosticStage = "SETUP_OPEN_SESSION"; diagnosticStart = ConnectionTrace.diagnosticStarted(diagnosticStage);
                long traceStart = ConnectionTrace.operationStarted(ownership.traceId, 0x1002, 0);
                try {
                    request(0x1002, 0, new long[] {1});
                    response(nextControl(deadline(CONTROL_TIMEOUT)), 0);
                    ConnectionTrace.operationFinished(ownership.traceId, 0x1002, 0, traceStart, null);
                } catch (IOException | RuntimeException error) {
                    ConnectionTrace.operationFinished(ownership.traceId, 0x1002, 0, traceStart, error);
                    throw error;
                }
                sessionOpen = true;
                ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, 1, 0, null);
            }
            checkClosed();
            events.setSoTimeout(0);
            Thread eventReader = new Thread(() -> drainEvents(events), album ? "camera-album-events" : "camera-preset-events");
            eventReader.setDaemon(true); eventReader.start();
            return info;
        } catch (IOException | RuntimeException error) {
            ConnectionTrace.diagnosticFinished(diagnosticStage, diagnosticStart, -1, -1, error);
            closeWithReason("无线握手：" + failureText(error), false, ConnectionTrace.category(error));
            if (error instanceof SocketTimeoutException) {
                throw new SetupTimeoutException(phase + "超时（" + host + ":" + port + "）。" + timeoutHint(phase),
                        (SocketTimeoutException) error);
            }
            throw error;
        }
    }

    private Socket connectEventSocket(String host, int port) throws IOException {
        try {
            return connector.connect(host, port, 5000);
        } catch (SocketTimeoutException timeout) {
            if (!(connector instanceof PhoneHotspotConnector)) throw timeout;
            checkClosed();
            ConnectionTrace.diagnosticReason("SETUP_EVENT_SOCKET_RETRY", 1, port);
            // No InitEvent request has been sent. Keep the acknowledged command socket.
            return connector.connect(host, port, 2500);
        }
    }

    private String timeoutHint(String phase) {
        if (phase.equals("等待相机确认连接")) return "请在相机上确认连接请求，并保持无线通信开启。";
        if (connector instanceof PhoneHotspotConnector) {
            return "请让相机保持连接手机热点，并查看机身是否有连接确认提示。若仍失败，可切换到「相机热点」。";
        }
        return "请保持连接相机 Wi-Fi，并关闭占用相机的其他应用后重试。";
    }

    public boolean isOpen() { return !closed && sessionOpen; }
    public boolean isClosed() { return closed; }
    public boolean isProtocolUnconfirmed() { return protocolUnconfirmed; }
    public String closeReason() { return closeReason; }
    public String connectedHost() { return connectedHost; }
    public int connectedPort() { return connectedPort; }
    public void abortProtocol(IOException failure) { closeWithReason("协议中止：" + failureText(failure), true); }
    public void setOnClosed(Runnable listener) { onClosed = listener; }

    @Override public void setConnectionStageListener(java.util.function.Consumer<ConnectionStage> listener) {
        connectionStageListener = listener;
    }

    private void connectionStage(ConnectionStage stage) {
        java.util.function.Consumer<ConnectionStage> listener = connectionStageListener;
        if (listener != null) try { listener.accept(stage); } catch (RuntimeException ignored) { }
    }

    /** Called only for the current read-only owner; callbacks must enqueue work, never perform protocol I/O. */
    public void setOnObjectAdded(java.util.function.LongConsumer listener) { onObjectAdded = listener; }

    public String cameraIdentity() { return cameraIdentity; }

    /** Fresh album capability discovery in the already opened and claimed session. */
    public synchronized byte[] readAlbumDeviceInfo() throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        return receive(0x1001, transaction(), new long[0], 1024 * 1024, null, -1, null);
    }

    /** A slow heartbeat continues reading its own response without resending a PTP command. */
    public synchronized byte[] readAlbumHeartbeat(boolean storage) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        return receive(storage?0x1004:0x1001,transaction(),new long[0],storage?4096:1024*1024,
                null,-1,null,null,new DownloadBudget(downloadClock,null,true));
    }

    public static boolean supportsNikonWifiPairing(PtpDeviceInfo info) {
        return info != null && info.isNikonCamera()
                && info.supportsOperation(NIKON_GET_PAIRING_CODE)
                && info.supportsOperation(NIKON_CONFIRM_PAIRING);
    }

    public synchronized String readNikonWifiPairingCode(PtpDeviceInfo info) throws IOException {
        requireNikonWifiPairing(info);
        byte[] challenge = receive(NIKON_GET_PAIRING_CODE, transaction(), new long[0], 64, null, -1, null);
        if (challenge.length < 4) throw new IOException("相机配对验证码数据不完整。");
        long length = u32(challenge, 0);
        if (length < 4 || length > 16 || length > challenge.length - 4)
            throw new IOException("相机配对验证码长度无效。");
        StringBuilder code = new StringBuilder((int) length);
        for (int i = 0; i < length; i++) {
            int digit = challenge[4 + i] & 255;
            if (digit > 9) throw new IOException("相机返回了无效的配对验证码。");
            code.append((char) ('0' + digit));
        }
        return code.toString();
    }

    /** Called by the session owner after the operator has matched the camera's code. */
    public synchronized void confirmNikonWifiPairing(PtpDeviceInfo info) throws IOException {
        requireNikonWifiPairing(info);
        wifiPairingCommand(NIKON_CONFIRM_PAIRING, CONTROL_TIMEOUT, 0x2001);
        // Some bodies close the session after the confirmation response.
        if (isOpen()) try { wifiPairingCommand(0x1003, 3000); }
        catch (IOException ignored) { /* Confirmation was already acknowledged. */ }
    }

    private void requireNikonWifiPairing(PtpDeviceInfo info) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (remoteOperations != null || !supportsNikonWifiPairing(info))
            throw new IOException("相机当前未开放 Wi-Fi 配对。");
    }

    private void wifiPairingCommand(int operation, int timeout, long... parameters) throws IOException {
        long tx = transaction(), started = ConnectionTrace.operationStarted(ownership.traceId, operation, tx);
        try {
            request(operation, tx, parameters);
            response(nextControl(deadline(timeout)), tx);
            if (operation == 0x1003) sessionOpen = false;
            ConnectionTrace.operationFinished(ownership.traceId, operation, tx, started, null);
        } catch (IOException failure) {
            ConnectionTrace.operationFinished(ownership.traceId, operation, tx, started, failure);
            throw failure;
        }
    }

    /** A queue request can remain idle until the user marks or shoots a photo. */
    public synchronized long pollNikonTransfer() throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (nikonAssignedHandle != 0) return nikonAssignedHandle;
        if (nikonQueueTransaction == 0) requestNikonTransfer();
        long tx = nikonQueueTransaction;
        long until = deadline(CONTROL_TIMEOUT);
        try {
            if (pendingNikonQueuePacket(until) < 0) return 0;
            Header first = header(input, until, commandSocket);
            if (first.type == 7) {
                response(body(input, first, 26, until, commandSocket), tx);
                ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, null);
                nikonQueueTransaction = 0;
                return 0;
            }
            byte[] descriptor = receiveData(tx, 8192, null, -1, null, null, until, first, null, null);
            if (descriptor.length < 5) throw new IOException("尼康发送队列返回的照片记录不完整。");
            long handle = u32(descriptor, 1);
            if (handle == 0 || handle == 0xffffffffL) throw new IOException("尼康发送队列未给出有效照片索引。");
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, null);
            nikonQueueTransaction = 0;
            nikonAssignedHandle = handle;
            nikonAssignedRead = false;
            return handle;
        } catch (PtpResponseException response) {
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, response);
            nikonQueueTransaction = 0;
            if (response.responseCode() == 0x2019) return 0;
            throw response;
        } catch (IOException | RuntimeException failure) {
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, failure);
            abortProtocolFailure(failure);
            throw failure;
        }
    }

    /** The native maintenance clock may reply to Ping while Flutter is suspended. */
    public synchronized void serviceNikonQueuePings() throws IOException {
        if (nikonQueueTransaction == 0 || !isOpen()) return;
        try {
            pendingNikonQueuePacket(deadline(CONTROL_TIMEOUT));
        } catch (IOException | RuntimeException failure) {
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, nikonQueueTransaction, nikonQueueTrace, failure);
            abortProtocolFailure(failure);
            throw failure;
        }
    }

    private long pendingNikonQueuePacket(long until) throws IOException {
        byte[] bytes = new byte[8];
        // A complete Ping is exactly one header. Leave every other packet,
        // including a partial transfer descriptor, to the queue owner.
        for (int i = 0; i < 8 && input.available() >= bytes.length; i++) {
            fully(input, bytes, 0, bytes.length, until, commandSocket, null);
            if (u32(bytes, 0) != bytes.length || u32(bytes, 4) != 13) {
                input.unread(bytes);
                return u32(bytes, 4);
            }
            send(output, 14, new byte[0]);
            ConnectionTrace.pingReplied(ownership.traceId, false);
        }
        return -1;
    }

    public synchronized void startNikonTransferQueue() throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (nikonQueueTransaction != 0 || nikonAssignedHandle != 0)
            throw new IOException("相机发送队列已经启动。");
        requestNikonTransfer();
    }

    public synchronized void acknowledgeNikonTransfer(long handle) throws IOException {
        requireNikonAssignedHandle(handle);
        if (!nikonAssignedRead) throw new IOException("相机本次分配的原片尚未完整读取。");
        nikonAssignedHandle = 0;
        requestNikonTransfer();
    }

    private void requestNikonTransfer() throws IOException {
        long tx = transaction();
        long started = ConnectionTrace.operationStarted(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx);
        try {
            request(NIKON_ADVANCED_TRANSFER, tx, new long[]{0x2001});
            nikonQueueTransaction = tx;
            nikonQueueTrace = started;
        } catch (IOException failure) {
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, started, failure);
            abortProtocolFailure(failure);
            throw failure;
        }
    }

    public synchronized void stopNikonTransferQueue(boolean preserveConnection) {
        if (!isOpen()) return;
        if (nikonAssignedHandle != 0 || !preserveConnection && nikonQueueTransaction != 0) {
            // Closing this grant must not acknowledge or advance the camera's queue.
            close();
            return;
        }
        if (nikonQueueTransaction == 0) return;
        long tx = nikonQueueTransaction;
        try {
            // A StartData header already offers a grant, even before Flutter
            // has consumed its descriptor. Retire it without a cancel or ACK.
            if (pendingNikonQueuePacket(deadline(2500)) == 9) {
                close();
                return;
            }
            ByteArrayOutputStream cancel = new ByteArrayOutputStream(4);
            put32(cancel, tx);
            send(output, 11, cancel.toByteArray());
            response(nextControl(deadline(2500)), tx);
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, null);
        } catch (PtpResponseException terminal) {
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, terminal);
            if (terminal.responseCode() != 0x201f && terminal.responseCode() != 0x2019) close();
        } catch (IOException failure) {
            ConnectionTrace.operationFinished(ownership.traceId, NIKON_ADVANCED_TRANSFER, tx, nikonQueueTrace, failure);
            close();
        } finally {
            nikonQueueTransaction = 0;
        }
    }

    private void requireNikonAssignedHandle(long handle) throws IOException {
        requireAlbumSession();
        if (handle == 0 || handle != nikonAssignedHandle || nikonQueueTransaction != 0)
            throw new IOException("该照片不属于相机当前发送的文件。");
    }

    public synchronized void readNikonAssignedPhotoTo(long handle, long expectedBytes,
            OutputStream destination, Progress progress) throws IOException {
        requireNikonAssignedHandle(handle);
        readNikonPartialPhotoTo(GET_PARTIAL_OBJECT, handle, expectedBytes, destination, progress);
        nikonAssignedRead = true;
    }

    /** A separate, revocable grant from the existing session. Generic album reads stay read-only. */
    public synchronized RemoteOperations openRemoteOperations() throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY); requireAlbumSession();
        if (remoteOperations != null) throw new IOException("遥控拍摄会话已被占用。");
        PtpDeviceInfo observed=PtpDeviceInfo.parseRedacted(readAlbumDeviceInfo());
        if(!observed.isNikonCamera())throw new IOException("当前相机未开放尼康遥控会话。");
        remoteOperations=new RemoteOperations(observed); return remoteOperations;
    }

    public final class RemoteOperations implements AutoCloseable {
        public final PtpDeviceInfo info;
        private volatile boolean revoked;
        private RemoteOperations(PtpDeviceInfo info){this.info=info;}
        public boolean isOpen(){return !revoked && remoteOperations==this && PtpIpClient.this.isOpen();}
        private void require() throws IOException {requireMode(Mode.ALBUM_READ_ONLY);requireAlbumSession();if(!isOpen())throw new IOException("遥控拍摄权限已结束。");}
        public byte[] data(int operation,int maximum,long...p) throws IOException {
            synchronized(PtpIpClient.this){require();
                if(!info.supportsOperation(operation))throw new IOException("相机未提供此项遥控读取能力。");
                int limit=0;
                if(p!=null){
                    if(operation==0x9203&&p.length==0)limit=8*1024*1024;
                    else if(operation==0x90ca&&p.length==0)limit=65536;
                    else if(operation==0x1004&&p.length==0)limit=4096;
                    else if(operation==0x1007&&p.length==3)limit=1024*1024;
                    else if((operation==0x1008||operation==0x100a)&&p.length==1&&p[0]>0&&p[0]<0xffffffffL)limit=operation==0x100a?4*1024*1024:65536;
                    else if((operation==0x1014||operation==0x1015)&&p.length==1&&remoteProperty((int)p[0])&&p[0]<=0xffff)limit=operation==0x1014?65536:16;
                }
                if(limit==0||maximum<1||maximum>limit)throw new IOException("遥控读取操作或数据上限无效。");
                validateRemoteParameters(p);
                return receive(operation,transaction(),p,maximum,null,-1,null);
            }
        }
        public void command(int operation,long...p) throws IOException {
            synchronized(PtpIpClient.this){require();
                if(!info.supportsOperation(operation))throw new IOException("相机未提供此项遥控操作能力。");
                boolean valid=p!=null&&((operation==0x9201||operation==0x9202||operation==0x90c1)&&p.length==0
                        ||operation==0x9205&&p.length==2&&p[0]<=16384&&p[1]<=16384
                        ||operation==0x9207&&p.length==2&&p[0]==0xffffffffL&&p[1]==0);
                if(!valid)throw new IOException("遥控会话仅允许取景、对焦和一次保存到存储卡的快门。");
                validateRemoteParameters(p);long id=transaction(),start=ConnectionTrace.operationStarted(ownership.traceId,operation,id);
                try{request(operation,id,p);response(nextControl(deadline(CONTROL_TIMEOUT)),id);ConnectionTrace.operationFinished(ownership.traceId,operation,id,start,null);}
                catch(PtpResponseException error){ConnectionTrace.operationFinished(ownership.traceId,operation,id,start,error);throw error;}
                catch(IOException|RuntimeException error){ConnectionTrace.operationFinished(ownership.traceId,operation,id,start,error);abortProtocolFailure(error);throw error;}
            }
        }
        /** A single exposure setting write with the active Nikon remote grant. */
        public void setExposure(int code, long value, java.util.function.BooleanSupplier cancelled) throws IOException {
            synchronized (PtpIpClient.this) {
                require();
                if (!cc.huevia.remote.RemoteExposure.allows(code) || !info.supportsOperation(0x1016)) {
                    throw new IOException("相机未开放此项曝光调节。");
                }
                var descriptor = cc.huevia.remote.RemoteExposure.parse(code, data(0x1014, 65536, code));
                byte[] bytes = descriptor.encode(value);
                if (descriptor.current == value) return;
                if (cancelled.getAsBoolean()) throw new java.io.InterruptedIOException("曝光调节已取消。");
                final int operation = 0x1016;
                long id = transaction();
                long trace = ConnectionTrace.operationStarted(ownership.traceId, operation, id);
                try {
                    sendDataOut(operation, id, bytes, code);
                    response(nextControl(deadline(CONTROL_TIMEOUT)), id);
                    ConnectionTrace.operationFinished(ownership.traceId, operation, id, trace, null);
                } catch (PtpResponseException reply) {
                    ConnectionTrace.operationFinished(ownership.traceId, operation, id, trace, reply);
                    throw reply;
                } catch (IOException | RuntimeException failure) {
                    ConnectionTrace.operationFinished(ownership.traceId, operation, id, trace, failure);
                    abortProtocolFailure(failure);
                    throw failure;
                }
            }
        }
        @Override public void close(){synchronized(PtpIpClient.this){revoked=true;if(remoteOperations==this)remoteOperations=null;}}
    }
    private static void validateRemoteParameters(long[] p) throws IOException {for(long value:p)if(value<0||value>0xffffffffL)throw new IOException("遥控参数越界。");}
    private static boolean remoteProperty(int code){switch(code){case 0x5001:case 0x5005:case 0x5007:case 0x500d:case 0x500f:case 0x5010:case 0x500e:case 0x500a:case 0x5004:case 0x5013:case 0xd061:case 0xd161:case 0xd1a2:case 0xd1a4:case 0xd054:case 0xd01e:return true;default:return false;}}

    public synchronized byte[] getData(int operation, int maxBytes, long... parameters) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (operation == 0x1009 || maxBytes < 1 || maxBytes > 8 * 1024 * 1024) {
            throw new IOException("照片须使用流式下载；查询或缩略图大小超出限制。");
        }
        validateRead(operation, parameters);
        return receive(operation, transaction(), parameters, maxBytes, null, -1, null);
    }

    /** Read the optional Nikon catalog on sessions that advertise it. */
    public synchronized byte[] getNikonObjectMetadata(PtpDeviceInfo info,long storage) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (!info.isNikonCamera() || !info.supportsOperation(0x9434)
                || storage <= 0 || storage >= 0xffffffffL) {
            throw new IOException("相机未提供照片目录查询。");
        }
        return receive(0x9434,transaction(),new long[]{storage,0,0},8+20000*16,null,-1,null);
    }

    public synchronized long getNikonCatalogObjectSize(PtpDeviceInfo info, long handle) throws IOException {
        requireNikonCatalogRead(info, NIKON_GET_OBJECT_SIZE, handle);
        byte[] size = receive(NIKON_GET_OBJECT_SIZE, transaction(), new long[]{handle}, 8, null, 8, null);
        return u32(size, 0) | (u32(size, 4) << 32);
    }

    public synchronized byte[] readNikonCatalogSegment(PtpDeviceInfo info, int operation,
            long handle, long offset, int length) throws IOException {
        if (offset < 0 || offset >= MAX_DOWNLOAD || length < 1 || length > NIKON_PART_BYTES)
            throw new IOException("相机原片分段参数无效。");
        requireNikonCatalogPartialRead(info, operation, handle);
        long[] reported = {-1};
        byte[] data = receive(operation, transaction(), nikonPartialParameters(operation, handle, offset, length),
                length, null, -1, null, result -> reported[0] = nikonPartialLength(operation, result));
        validateNikonPartialLength(data.length, reported[0]);
        return data;
    }

    public synchronized void readNikonCatalogPhotoTo(PtpDeviceInfo info, int operation, long handle,
            long expectedBytes, OutputStream destination, Progress progress) throws IOException {
        requireNikonCatalogPartialRead(info, operation, handle);
        readNikonPartialPhotoTo(operation, handle, expectedBytes, destination, progress);
    }

    private void readNikonPartialPhotoTo(int operation, long handle, long expectedBytes,
            OutputStream destination, Progress progress) throws IOException {
        if (expectedBytes < 1 || expectedBytes > MAX_DOWNLOAD || destination == null)
            throw new IOException("相机原片大小无效。");
        boolean extended = operation == NIKON_GET_PARTIAL_OBJECT_EX;
        int partLimit = extended ? nikonExtendedPartialLimit : nikonPartialLimit;
        DownloadBudget budget = new DownloadBudget(downloadClock, null);
        String traceStage = "NIKON_SEGMENTED_ORIGINAL";
        long started = ConnectionTrace.diagnosticStarted(traceStage);
        long offset = 0;
        int requests = 0;
        Throwable failure = null;
        try {
            if (progress != null) progress.onProgress(0, expectedBytes);
            while (offset < expectedBytes) {
                long start = offset;
                // Start at the established size before requesting larger ranges.
                int length = (int) Math.min(offset == 0 ? NIKON_PART_BYTES : partLimit, expectedBytes - offset);
                long[] written = {0}, reported = {-1};
                // The send queue verifies against the assigned object's size.
                // The catalog path additionally checks the response's count.
                java.util.function.Consumer<PtpContainer> report = nikonAssignedHandle != 0 ? null
                        : result -> reported[0] = nikonPartialLength(operation, result);
                try {
                    requests++;
                    receive(operation, transaction(), nikonPartialParameters(operation, handle, offset, length),
                            length, destination, -1, (received, total) -> {
                                written[0] = received;
                                if (progress != null && received > 0) progress.onProgress(start + received, expectedBytes);
                            }, report, budget);
                } catch (PtpResponseException rejected) {
                    // Retry the same offset only when the larger request was rejected
                    // before any bytes were written to the temporary file.
                    if (length <= NIKON_PART_BYTES || written[0] != 0
                            || rejected.responseCode() != INVALID_PARAMETER) throw rejected;
                    partLimit = NIKON_PART_BYTES;
                    if (extended) nikonExtendedPartialLimit = partLimit;
                    else nikonPartialLimit = partLimit;
                    continue;
                }
                validateNikonPartialLength(written[0], reported[0]);
                if (length > NIKON_PART_BYTES && written[0] < length) {
                    partLimit = (int) Math.max(NIKON_PART_BYTES, written[0]);
                    if (extended) nikonExtendedPartialLimit = partLimit;
                    else nikonPartialLimit = partLimit;
                }
                offset += written[0];
            }
        } catch (IOException | RuntimeException error) {
            failure = error;
            throw error;
        } finally {
            ConnectionTrace.diagnosticFinished(traceStage, started, offset, requests, failure);
        }
    }

    private void requireNikonCatalogPartialRead(PtpDeviceInfo info, int operation, long handle)
            throws IOException {
        if (operation != GET_PARTIAL_OBJECT && operation != NIKON_GET_PARTIAL_OBJECT_EX)
            throw new IOException("相机原片分段操作无效。");
        requireNikonCatalogRead(info, operation, handle);
    }

    private static long[] nikonPartialParameters(int operation, long handle, long offset, int length) {
        return operation == NIKON_GET_PARTIAL_OBJECT_EX
                ? new long[]{handle, offset, 0, length, 0} : new long[]{handle, offset, length};
    }

    private static long nikonPartialLength(int operation, PtpContainer result) {
        long[] fields = result.parameters();
        if (operation == NIKON_GET_PARTIAL_OBJECT_EX && fields.length > 1 && fields[1] != 0) return -2;
        return fields.length == 0 ? -1 : fields[0];
    }

    private static void validateNikonPartialLength(long written, long reported) throws IOException {
        if (written == 0 || (reported != -1 && reported != written))
            throw new IOException("相机返回的原片分段长度无效。");
    }

    private void requireNikonCatalogRead(PtpDeviceInfo info, int operation, long handle) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (!info.isNikonCamera() || !info.supportsOperation(operation) || handle <= 0 || handle >= 0xffffffffL
                || nikonQueueTransaction != 0 || nikonAssignedHandle != 0)
            throw new IOException("相机未开放此目录的原片读取通道。");
    }

    /** Read a camera-generated JPEG from the Nikon catalog, with no original-file transfer. */
    public synchronized byte[] getNikonCatalogThumbnail(PtpDeviceInfo info,int operation,long handle,
            long until,java.util.function.BooleanSupplier cancel) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if((operation!=0x100a&&operation!=0x90c4&&operation!=NIKON_CATALOG_PREVIEW)
                ||!info.isNikonCamera()||!info.supportsOperation(operation)
                ||handle<=0||handle>=0xffffffffL||nikonQueueTransaction!=0||nikonAssignedHandle!=0)
            throw new IOException("相机未开放此目录的预览通道。");

        final int chunkSize=10240,maxPreview=8*1024*1024;
        if(until==0)until=deadline(CONTROL_TIMEOUT);
        if(cancel.getAsBoolean())throw new java.io.InterruptedIOException("相机预览已取消。");
        if(System.nanoTime()>=until)throw new SocketTimeoutException("相机预览超时，请重试。");
        if(operation!=NIKON_CATALOG_PREVIEW){
            // A successful response without a JPEG means this object has no thumbnail here.
            return receive(operation,transaction(),new long[]{handle},maxPreview,null,-1,null,
                    result->{},null,until);
        }
        ByteArrayOutputStream preview=new ByteArrayOutputStream();
        long total=0;
        do {
            if(cancel.getAsBoolean())throw new java.io.InterruptedIOException("相机预览已取消。");
            if(System.nanoTime()>=until)throw new SocketTimeoutException("相机预览超时，请重试。");
            long[] reply={0};
            long tx=transaction();
            // The camera may return the complete generated JPEG in one reply.
            // Keep the whole preview bounded independently of the requested segment.
            byte[] packet=receive(NIKON_CATALOG_PREVIEW,tx,
                    new long[]{handle,0,preview.size(),chunkSize},maxPreview-preview.size(),null,-1,null,
                    result->{long[] fields=result.parameters();if(fields.length>=2)reply[0]=fields[1];},null,until);
            if(packet.length==0&&preview.size()==0)throw new PtpResponseException(0x2010,tx);
            if(reply[0]<4||reply[0]>maxPreview||total!=0&&total!=reply[0]
                    ||packet.length==0||packet.length>reply[0]-preview.size())
                throw new PtpProtocolException("相机返回的预览长度无效。");
            total=reply[0];
            preview.write(packet,0,packet.length);
        }while(preview.size()<total);
        return preview.toByteArray();
    }

    /** Nikon GetLargeThumb is a bounded read of a camera-generated preview, never GetObject. */
    public synchronized byte[] getLargeThumbnail(long handle) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (handle <= 0 || handle >= 0xffffffffL) throw new IOException("照片索引无效。");
        // Keep the vendor operation out of the generic query and PC write allowlists.
        return receive(0x90c4, transaction(), new long[] {handle}, 8 * 1024 * 1024, null, -1, null);
    }

    public synchronized long readTo(int operation, OutputStream destination, long maxBytes, long expectedBytes,
                       Progress progress, long... parameters) throws IOException {
        requireMode(Mode.ALBUM_READ_ONLY);
        requireAlbumSession();
        if (operation != 0x1009 || destination == null || maxBytes < 1 || maxBytes > MAX_DOWNLOAD
                || expectedBytes < 0 || expectedBytes > maxBytes) throw new IOException("照片下载参数无效。");
        validateRead(operation, parameters);
        long[] received = new long[1];
        receive(operation, transaction(), parameters, maxBytes, destination, expectedBytes,
                (done, total) -> { received[0] = done; if (progress != null) progress.onProgress(done, total); });
        return received[0];
    }

    public synchronized byte[] getPictureControlData(int operation, long transaction, long... parameters)
            throws IOException {
        return getPictureControlData(operation,transaction,null,parameters);
    }

    public synchronized byte[] readPictureControlHeartbeat(long transaction) throws IOException {
        return getPictureControlData(0x90cc,transaction,new DownloadBudget(downloadClock,null,true),1,0);
    }

    private byte[] getPictureControlData(int operation,long transaction,DownloadBudget budget,long...parameters)
            throws IOException {
        requireMode(Mode.PICTURE_CONTROL);
        requirePictureControlConnection();
        boolean deletionActiveRead=pictureControlDeletionTarget>=201&&operation==0x1015&&parameters!=null&&parameters.length==1&&(parameters[0]==0xd200||parameters[0]==0xd237);
        if (!deletionActiveRead && !(pictureControlReadbackVerified && cc.huevia.picturecontrol.CameraParameterWriteGuard.propertyRead(operation, parameters)))
            validatePictureControlRead(operation, parameters);
        validateTransaction(transaction);
        if (operation == 0x1001) {
            if (sessionOpen) requirePictureControlSession(transaction);
            else if (transaction != 0) throw new IOException("打开会话前的设备信息必须以事务 0 读取。");
        } else requirePictureControlSession(transaction);
        lastPictureControlTransaction = Math.max(lastPictureControlTransaction, transaction);
        byte[] bytes = receive(operation, transaction, parameters, 1024 * 1024, null, -1, null,null,budget);
        if (operation == 0x90cc && pictureControlWriteAcknowledged
                && parameters[0] == pictureControlWrittenTarget) {
            pictureControlReadbackVerified = transaction > pictureControlWriteTransaction && (pictureControlDeletionTarget>=201
                    ? cc.huevia.picturecontrol.PictureControlData.parse(bytes).basePictureControl()==0 : Arrays.equals(bytes, pictureControlWrittenData));
        }
        return bytes;
    }

    public synchronized PtpContainer pictureControlCommand(int operation, long transaction, long... parameters)
            throws IOException {
        requireMode(Mode.PICTURE_CONTROL);
        requirePictureControlConnection();
        validateTransaction(transaction);
        if(operation==0x90ce){
            requirePictureControlSession(transaction);
            if(parameters==null||parameters.length!=1||parameters[0]!=pictureControlDeletionTarget||pictureControlDeletionTarget<201||pictureControlWriteAttempted)
                throw new IOException("仅允许删除已明确确认的一个 C1–C9 槽位。");
            pictureControlWriteAttempted=true;pictureControlWrittenTarget=pictureControlDeletionTarget;pictureControlWriteTransaction=transaction;
            lastPictureControlTransaction=Math.max(lastPictureControlTransaction,transaction);
            try{request(operation,transaction,parameters);PtpContainer response=response(nextControl(deadline(CONTROL_TIMEOUT)),transaction);pictureControlWriteAcknowledged=true;return response;}
            catch(PtpResponseException error){throw error;}catch(IOException|RuntimeException error){abortProtocolFailure(error);throw error;}
        }
        boolean opening = operation == 0x1002;
        if (parameters == null || (!opening && operation != 0x1003)
                || (opening && (parameters.length != 1 || parameters[0] != 1 || transaction != 0 || sessionOpen))
                || (!opening && (parameters.length != 0 || !sessionOpen || transaction == 0))) {
            throw new IOException("优化校准仅允许 OpenSession(1, 事务 0) / CloseSession()。");
        }
        long traceStart = ConnectionTrace.operationStarted(ownership.traceId, operation, transaction);
        try {
            // A verified registration proof belongs to one uninterrupted PTP
            // session. Even an explicit session-close/reopen attempt must not
            // carry it forward or reset this facade's consumed write budget.
            pictureControlWriteAcknowledged = false;
            pictureControlReadbackVerified = false;
            pictureControlWrittenData = null;
            lastPictureControlTransaction = Math.max(lastPictureControlTransaction, transaction);
            request(operation, transaction, parameters);
            PtpContainer result = response(nextControl(deadline(CONTROL_TIMEOUT)), transaction);
            sessionOpen = opening;
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, null);
            return result;
        } catch (PtpResponseException error) {
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, error); throw error;
        } catch (IOException | RuntimeException error) {
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, error);
            abortProtocolFailure(error); throw error;
        }
    }

    /** Sends at most one validated registration per instance, including rejected/uncertain attempts. */
    public synchronized void authorizePictureControlDeletion(int target)throws IOException{
        requireMode(Mode.PICTURE_CONTROL);requirePictureControlConnection();
        if(!sessionOpen||target<201||target>209||pictureControlDeletionTarget!=-1||pictureControlWriteAttempted)
            throw new IOException("此连接不能再次授权槽位删除。");
        pictureControlDeletionTarget=target;
    }
    private final cc.huevia.picturecontrol.CameraParameterWriteGuard cameraParameterWrites = new cc.huevia.picturecontrol.CameraParameterWriteGuard();

    public synchronized void authorizeCameraParameters(java.util.Map<Integer, byte[]> values) throws IOException {
        if(pictureControlDeletionTarget!=-1)throw new IOException("删除会话禁止修改拍摄参数。");
        requireMode(Mode.PICTURE_CONTROL); requirePictureControlConnection();
        if (!pictureControlReadbackVerified || !pictureControlWriteAcknowledged)
            throw new IOException("仅在预设精确读回后允许拍摄参数授权。");
        cameraParameterWrites.authorize(values);
    }

    public synchronized PtpContainer sendPictureControlData(int operation, long transaction, byte[] data,
                                                           long... parameters) throws IOException {
        if(pictureControlDeletionTarget!=-1)throw new IOException("删除会话禁止上传任何数据。");
        requireMode(Mode.PICTURE_CONTROL);
        requirePictureControlConnection();
        requirePictureControlSession(transaction);
        boolean property = operation == 0x1016;
        if (!property && (operation != 0x90cd || parameters == null || parameters.length != 2
                || parameters[0] < 201 || parameters[0] > 209 || parameters[1] != 0)) {
            throw new IOException("无线登记仅允许 SetPicCtrlData(C1–C9, new=0)。");
        }
        byte[] bytes = data == null ? null : data.clone();
        if (property) {
            if (!pictureControlReadbackVerified || !pictureControlWriteAcknowledged)
                throw new IOException("预设尚未核对，不能修改拍摄参数。");
            cameraParameterWrites.consume(bytes, parameters);
        } else {
            PictureControlWriteValidation.validateConvertedData(bytes);
            if (pictureControlWriteAttempted) throw new IOException("本次无线连接已尝试一次登记，请先重新只读扫描。");
            pictureControlWriteAttempted = true;
            pictureControlWrittenData = bytes.clone();
            pictureControlWrittenTarget = (int) parameters[0];
            pictureControlWriteTransaction = transaction;
        }
        lastPictureControlTransaction = Math.max(lastPictureControlTransaction, transaction);
        long traceStart = ConnectionTrace.operationStarted(ownership.traceId, operation, transaction);
        try {
            sendDataOut(operation, transaction, bytes, parameters);
            PtpContainer result = response(nextControl(deadline(CONTROL_TIMEOUT)), transaction);
            if (!property) pictureControlWriteAcknowledged = true;
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, null);
            return result;
        } catch (PtpResponseException error) {
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, error); throw error;
        } catch (IOException | RuntimeException error) {
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, error);
            abortProtocolFailure(error); throw error;
        }
    }

    private void sendDataOut(int operation, long transaction, byte[] bytes, long... parameters) throws IOException {
        checkClosed();
        request(operation, transaction, parameters, 2);
        ByteArrayOutputStream start = new ByteArrayOutputStream(12);
        put32(start, transaction); put32(start, bytes.length); put32(start, 0);
        checkClosed();
        send(output, 9, start.toByteArray());
        ByteArrayOutputStream end = new ByteArrayOutputStream(bytes.length + 4);
        put32(end, transaction); end.write(bytes);
        checkClosed();
        send(output, 12, end.toByteArray());
    }

    private byte[] receive(int operation, long transaction, long[] parameters, long maxBytes,
                           OutputStream destination, long expectedBytes, Progress progress) throws IOException {
        return receive(operation,transaction,parameters,maxBytes,destination,expectedBytes,progress,null);
    }

    private byte[] receive(int operation, long transaction, long[] parameters, long maxBytes,
                           OutputStream destination, long expectedBytes, Progress progress,
                           java.util.function.Consumer<PtpContainer> completed) throws IOException {
        return receive(operation, transaction, parameters, maxBytes, destination, expectedBytes,
                progress, completed, null);
    }

    private byte[] receive(int operation, long transaction, long[] parameters, long maxBytes,
                           OutputStream destination, long expectedBytes, Progress progress,
                           java.util.function.Consumer<PtpContainer> completed,
                           DownloadBudget sharedBudget) throws IOException {
        return receive(operation,transaction,parameters,maxBytes,destination,expectedBytes,
                progress,completed,sharedBudget,0);
    }

    private byte[] receive(int operation, long transaction, long[] parameters, long maxBytes,
                           OutputStream destination, long expectedBytes, Progress progress,
                           java.util.function.Consumer<PtpContainer> completed,
                           DownloadBudget sharedBudget,long readDeadline) throws IOException {
        long traceStart = ConnectionTrace.operationStarted(ownership.traceId, operation, transaction);
        OriginalMetrics metrics = destination != null && operation == 0x1009 && ConnectionTrace.isEnabled()
                ? new OriginalMetrics(ownership.traceId, transaction, traceStart) : null;
        try {
            if (sharedBudget != null) sharedBudget.remainingMillis();
            request(operation, transaction, parameters);
            DownloadBudget budget = sharedBudget != null ? sharedBudget
                    : destination == null ? null : new DownloadBudget(downloadClock, metrics);
            long until = budget != null ? Long.MAX_VALUE
                    : readDeadline != 0 ? readDeadline : deadline(CONTROL_TIMEOUT);
            Header first = nextHeader(until, budget);
            byte[] data = receiveData(transaction, maxBytes, destination, expectedBytes, progress, budget, until, first, metrics,completed);
            if (metrics != null) metrics.sample(true, true, null);
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, null);
            return data;
        } catch (PtpResponseException error) {
            if (metrics != null) metrics.sample(true, false, error);
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, error); throw error;
        } catch (IOException | RuntimeException error) {
            if (metrics != null) metrics.sample(true, false, error);
            ConnectionTrace.operationFinished(ownership.traceId, operation, transaction, traceStart, error);
            abortProtocolFailure(error); throw error;
        }
    }

    private byte[] receiveData(long transaction,long maxBytes,OutputStream destination,long expectedBytes,
            Progress progress,DownloadBudget budget,long until,Header first,OriginalMetrics metrics,
            java.util.function.Consumer<PtpContainer> completed) throws IOException {
        if (first.type == 7) {
            PtpContainer result=response(body(input, first, 26, until, commandSocket, budget), transaction);
            if(completed!=null){completed.accept(result);return new byte[0];}
            throw new IOException("相机未返回所需数据。");
        }
        if (first.type != 9) throw new IOException("无线数据起始包类型不符。");
        byte[] start = body(input, first, 12, until, commandSocket, budget);
        if (start.length != 12 || u32(start, 0) != transaction) throw new IOException("无线数据事务不匹配。");
        long total = u64(start, 4);
        boolean generatedSizeUnknown=completed!=null&&total==-1;
        if(generatedSizeUnknown)total=maxBytes;
        if (total < 0 || total > maxBytes) throw new IOException("相机返回的数据超过本次接收上限。");
        if (metrics != null) metrics.total = total;
        ByteArrayOutputStream memory = destination == null ? new ByteArrayOutputStream((int) Math.min(total, 65536)) : null;
        OutputStream sink = destination == null ? memory : destination;
        long received = 0;
        int emptyPackets = 0;
        byte[] buffer = new byte[(int) Math.min(total, destination == null ? 32768 : 256 * 1024)];
        transferProgress(progress, 0, total, metrics);
        while (true) {
            Header packet = nextHeader(until, budget);
            if (packet.type == 7) {
                response(body(input, packet, 26, until, commandSocket, budget), transaction);
                throw new IOException("无线数据未结束就收到完成响应。");
            }
            if ((packet.type != 10 && packet.type != 12) || packet.payload < 4) throw new IOException("无线数据包类型或长度无效。");
            byte[] id = new byte[4]; fully(input, id, 0, 4, until, commandSocket, budget);
            if (u32(id, 0) != transaction) throw new IOException("无线数据包事务不匹配。");
            long count = packet.payload - 4;
            if (count > total - received) throw new IOException("无线数据长度超过起始声明。");
            if (count == 0 && ++emptyPackets > 32) throw new IOException("无线数据连续无进展。");
            while (count > 0) {
                int step = (int) Math.min(count, buffer.length);
                if (metrics != null) metrics.readStarted = System.nanoTime();
                try { fully(input, buffer, 0, step, until, commandSocket, budget); }
                finally { if (metrics != null) { metrics.readNanos += System.nanoTime() - metrics.readStarted; metrics.readStarted = 0; } }
                long writeStarted = metrics == null ? 0 : System.nanoTime();
                try { sink.write(buffer, 0, step); }
                finally { if (metrics != null) metrics.writeNanos += System.nanoTime() - writeStarted; }
                received += step; count -= step;
                transferProgress(progress, received, total, metrics);
                if (metrics != null) metrics.sample(false, false, null);
            }
            if (packet.type == 12) break;
        }
        if (!generatedSizeUnknown&&received != total) throw new IOException("无线照片数据被截断。");
        PtpContainer result=response(nextControl(until, budget), transaction);
        if(completed!=null)completed.accept(result);
        if (expectedBytes > 0 && received != expectedBytes) throw new IOException("照片大小已变化，请刷新相机照片列表。");
        return memory == null ? null : memory.toByteArray();
    }

    private static void transferProgress(Progress progress, long bytes, long total, OriginalMetrics metrics) {
        if (progress == null) return;
        long started = metrics == null ? 0 : System.nanoTime();
        try { progress.onProgress(bytes, total); }
        finally { if (metrics != null) metrics.callbackNanos += System.nanoTime() - started; }
    }

    private static final class OriginalMetrics {
        final long connection, transaction, started;
        long bytes, total, readNanos, writeNanos, callbackNanos, readStarted, nextSample;
        int timeouts;
        OriginalMetrics(long connection, long transaction, long started) {
            this.connection = connection; this.transaction = transaction; this.started = started;
            nextSample = started;
        }
        void sample(boolean force, boolean complete, Throwable failure) {
            long now = System.nanoTime();
            if (!force && now < nextSample) return;
            nextSample = now + 2_000_000_000L;
            ConnectionTrace.originalTransfer(connection, transaction, started, bytes, total,
                    readNanos + (readStarted == 0 ? 0 : now - readStarted), writeNanos, callbackNanos,
                    timeouts, complete, failure);
        }
    }

    private void request(int operation, long transaction, long[] parameters) throws IOException {
        request(operation, transaction, parameters, 1);
    }

    private void request(int operation, long transaction, long[] parameters, int dataPhase) throws IOException {
        checkClosed();
        ByteArrayOutputStream payload = new ByteArrayOutputStream();
        put32(payload, dataPhase); payload.write(operation); payload.write(operation >>> 8); put32(payload, transaction);
        for (long value : parameters) { if (value < 0 || value > 0xffffffffL) throw new IOException("无线命令参数越界。"); put32(payload, value); }
        send(output, 6, payload.toByteArray());
    }

    private static void validateRead(int operation, long[] p) throws IOException {
        boolean valid = p != null && ((operation == 0x1001 || operation == 0x1004) && p.length == 0
                || operation == 0x1007 && p.length == 3
                || (operation == 0x1008 || operation == 0x1009 || operation == 0x100a) && p.length == 1);
        if (!valid) throw new IOException("无线相册只允许读取设备、照片列表、缩略图和照片。");
        for (long value : p) if (value < 0 || value > 0xffffffffL) throw new IOException("无线命令参数越界。");
    }

    private static void validatePictureControlRead(int operation, long[] p) throws IOException {
        boolean valid = p != null && ((operation == 0x1001 || operation == 0x90ca) && p.length == 0
                || operation == 0x90cf && p.length == 1 && p[0] == 1
                || operation == 0x90cc && p.length == 2 && p[1] == 0
                        && (p[0] == 1 || p[0] >= 201 && p[0] <= 209));
        if (!valid) throw new IOException("无线优化校准仅允许设备信息、厂商属性编号、Standard 能力和 C1–C9 数据查询。");
    }

    private void requireMode(Mode expected) throws IOException {
        if (mode != expected) throw new IOException("无线相册与优化校准传输必须使用各自独立的连接实例。");
    }

    private void requirePictureControlConnection() throws IOException {
        checkClosed();
        if (transferredSession && !handoffClaimed) throw new IOException("请先消费本工具的无线会话移交。");
        if (commandSocket == null || eventSocket == null) throw new IOException("请先建立相机无线连接。");
    }

    private void requirePictureControlSession(long transaction) throws IOException {
        validateTransaction(transaction);
        if (!sessionOpen || transaction == 0) throw new IOException("无线优化校准操作需要已打开的会话和非零事务。");
    }

    private static void validateTransaction(long transaction) throws IOException {
        if (transaction < 0 || transaction > 0xffffffffL) throw new IOException("无线事务编号越界。");
    }

    private void abortProtocolFailure(Exception failure) {
        ConnectionTrace.channelFailed(ownership.traceId, false, failure);
        closeWithReason("命令通道：" + failureText(failure), true, ConnectionTrace.category(failure));
    }

    private Header nextHeader(long until, DownloadBudget budget) throws IOException {
        for (int i = 0; i < 32; i++) {
            Header h = header(input, until, commandSocket, budget);
            if (h.type != 13) return h;
            if (h.payload != 0) throw new IOException("无线探测包长度无效。");
            send(output, 14, new byte[0]);
            ConnectionTrace.pingReplied(ownership.traceId, false);
        }
        throw new IOException("无线探测包过多。");
    }
    private byte[] nextControl(long until) throws IOException {
        return nextControl(until, null);
    }
    private byte[] nextControl(long until, DownloadBudget budget) throws IOException {
        Header h = nextHeader(until, budget);
        if (h.type != 7) throw new IOException("无线完成响应类型不符。");
        return body(input, h, 26, until, commandSocket, budget);
    }
    private static PtpContainer response(byte[] p, long transaction) throws IOException {
        if (p.length < 6 || p.length > 26 || (p.length - 6) % 4 != 0 || u32(p, 2) != transaction) throw new IOException("无线响应长度或事务不匹配。");
        int code = (p[0] & 255) | ((p[1] & 255) << 8);
        if (code != 0x2001) throw new PtpResponseException(code, transaction);
        long[] parameters = new long[(p.length - 6) / 4];
        for (int i = 0; i < parameters.length; i++) parameters[i] = u32(p, 6 + i * 4);
        return PtpContainer.response(code, transaction, parameters);
    }

    private void drainEvents(Socket socket) {
        try {
            InputStream events = socket.getInputStream();
            while (physicalConnectionOpen()) {
                Header h = header(events, Long.MAX_VALUE, socket);
                if (h.type == 13 && h.payload == 0) {
                    send(socket.getOutputStream(), 14, new byte[0]);
                    ConnectionTrace.pingReplied(ownership.traceId, true);
                }
                else if (h.type == 8 && h.payload >= 6 && h.payload <= 18 && (h.payload - 6) % 4 == 0) {
                    byte[] event = body(events, h, 18, Long.MAX_VALUE, socket);
                    int code = (event[0] & 255) | ((event[1] & 255) << 8);
                    if (code == 0x4002) {
                        if (event.length != 10) throw new IOException("新增照片事件参数无效。");
                        long handle = u32(event, 6);
                        if (handle == 0 || handle == 0xffffffffL) throw new IOException("新增照片事件索引无效。");
                        java.util.function.LongConsumer listener = null;
                        synchronized (lifecycle) {
                            PtpIpClient owner = ownership.owner;
                            if (owner != null && !owner.closed && owner.mode == Mode.ALBUM_READ_ONLY
                                    && (!owner.transferredSession || owner.handoffClaimed)) listener = owner.onObjectAdded;
                        }
                        if (listener != null) try { listener.accept(handle); } catch (RuntimeException ignored) { }
                    }
                }
                else throw new IOException("相机无线事件通道返回未知数据。");
            }
        } catch (IOException | RuntimeException error) {
            Runnable listener = null;
            synchronized (lifecycle) {
                PtpIpClient owner = ownership.owner;
                if (owner != null && !owner.closed) {
                    ConnectionTrace.channelFailed(ownership.traceId, true, error);
                    listener = owner.closeOwnedLocked("事件通道：" + failureText(error), true, ConnectionTrace.category(error));
                }
            }
            notifyClosed(listener);
        }
    }

    private boolean physicalConnectionOpen() {
        synchronized (lifecycle) {
            return ownership.owner != null && !ownership.owner.closed;
        }
    }

    private static void validatePeerName(byte[] p) throws IOException {
        int end = 20;
        while (end + 1 < p.length - 4 && (p[end] != 0 || p[end + 1] != 0)) end += 2;
        if (end + 6 != p.length || u32(p, end + 2) != 0x00010000) throw new IOException("相机无线握手版本或名称无效。");
        StandardCharsets.UTF_16LE.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(p, 20, end - 20));
    }
    private void install(Socket socket, boolean event) throws IOException {
        if (socket == null) throw new IOException("无法建立相机网络连接。");
        synchronized (lifecycle) {
            if (closed) { socket.close(); throw new IOException("无线连接已取消。"); }
            if (event) eventSocket = socket; else commandSocket = socket;
        }
    }
    private long transaction() throws IOException { if (nextTransaction > 0xffffffffL) throw new IOException("无线会话编号已用尽，请重新连接。"); return nextTransaction++; }
    private void requireOpen() throws IOException { if (!isOpen()) throw new IOException("请先连接相机无线网络。"); }
    private void requireAlbumSession() throws IOException {
        requireOpen();
        if (transferredSession && !handoffClaimed) throw new IOException("相册移交会话尚未接管。");
    }
    private void checkClosed() throws IOException {
        if (Thread.currentThread().isInterrupted()) {
            closeWithReason("调用线程已取消无线操作。", true, "CANCEL");
            throw new IOException("无线操作已取消。");
        }
        if (closed) throw new IOException("无线连接已关闭或操作已取消。");
    }
    @Override public void close() {
        closeWithReason("应用释放无线连接。", false);
    }

    private void closeWithReason(String reason, boolean abort) {
        closeWithReason(reason, abort, abort ? "PROTOCOL" : "EXPLICIT");
    }

    private void closeWithReason(String reason, boolean abort, String category) {
        Runnable listener;
        synchronized (lifecycle) {
            if (ownership.owner != this) {
                cancelled = true; closed = true; sessionOpen = false;
                return;
            }
            listener = closeOwnedLocked(reason, abort, category);
        }
        notifyClosed(listener);
    }

    /** Caller holds the shared ownership lock; notifications run outside it. */
    private Runnable closeOwnedLocked(String reason, boolean abort, String category) {
        if (ownership.owner != this) return null;
        boolean changed = !closed;
        if (changed) ConnectionTrace.closed(ownership.traceId, category);
        if (closeReason.isEmpty()) closeReason = reason;
        protocolUnconfirmed |= abort;
        cancelled = true; closed = true; sessionOpen = false;
        for (Socket socket : new Socket[] {commandSocket, eventSocket}) {
            if (socket != null) try { socket.close(); } catch (IOException ignored) { }
        }
        return changed ? onClosed : null;
    }

    private static void notifyClosed(Runnable listener) {
        if (listener != null) try { listener.run(); } catch (RuntimeException ignored) { }
    }

    private static String failureText(Exception failure) {
        if (failure == null) return "原因未提供";
        String message = failure.getMessage();
        return failure.getClass().getSimpleName() + (message == null || message.isEmpty() ? "" : ": " + message);
    }
    private static long deadline(int millis) { return System.nanoTime() + millis * 1000000L; }
    private static Header header(InputStream in, long until, Socket socket) throws IOException {
        return header(in, until, socket, null);
    }
    private static Header header(InputStream in, long until, Socket socket, DownloadBudget budget) throws IOException {
        return header(in, until, socket, budget, CONTROL_READ_TIMEOUT);
    }
    private static Header header(InputStream in, long until, Socket socket, DownloadBudget budget,
                                 int readTimeout) throws IOException {
        byte[] b = new byte[8]; fully(in, b, 0, 8, until, socket, budget, readTimeout);
        long length = u32(b, 0); if (length < 8) throw new IOException("无线包头长度无效。");
        return new Header(u32(b, 4), length - 8);
    }
    private static byte[] body(InputStream in, Header h, int max, long until, Socket socket) throws IOException {
        return body(in, h, max, until, socket, null);
    }
    private static byte[] body(InputStream in, Header h, int max, long until, Socket socket,
                               DownloadBudget budget) throws IOException {
        return body(in, h, max, until, socket, budget, CONTROL_READ_TIMEOUT);
    }
    private static byte[] body(InputStream in, Header h, int max, long until, Socket socket,
                               DownloadBudget budget, int readTimeout) throws IOException {
        if (h.payload > max) throw new IOException("无线控制数据超出上限。");
        byte[] data = new byte[(int) h.payload]; fully(in, data, 0, data.length, until, socket, budget, readTimeout); return data;
    }
    private static void fully(InputStream in, byte[] b, int offset, int length, long until, Socket socket,
                              DownloadBudget budget) throws IOException {
        fully(in, b, offset, length, until, socket, budget, CONTROL_READ_TIMEOUT);
    }
    private static void fully(InputStream in, byte[] b, int offset, int length, long until, Socket socket,
                              DownloadBudget budget, int readTimeout) throws IOException {
        int end = offset + length;
        while (offset < end) {
            if (Thread.currentThread().isInterrupted()) throw new IOException("无线操作已取消。");
            if (budget != null || until != Long.MAX_VALUE) {
                long remaining = budget == null ? (until - System.nanoTime()) / 1000000L : budget.remainingMillis();
                if (remaining <= 0) throw new IOException("相机无线响应超时。");
                socket.setSoTimeout((int) Math.min(readTimeout, Math.max(1, remaining)));
            }
            final int n;
            try { n = in.read(b, offset, end - offset); }
            catch (SocketTimeoutException timeout) {
                if (budget == null) throw timeout;
                if (budget.metrics != null) budget.metrics.timeouts++;
                // Continue this exact partial frame, never restart its header or request.
                if (timeout.bytesTransferred < 0 || timeout.bytesTransferred > end - offset) throw timeout;
                if (timeout.bytesTransferred > 0) {
                    if (budget.metrics != null && budget.metrics.readStarted != 0) budget.metrics.bytes += timeout.bytesTransferred;
                    budget.progress(); offset += timeout.bytesTransferred;
                } else budget.remainingMillis();
                if (budget.metrics != null) budget.metrics.sample(true, false, null);
                continue;
            }
            if (n < 0) throw new EOFException("相机无线连接提前断开。");
            if (n == 0) throw new IOException("无线读取没有进展。");
            if (budget != null) {
                if (budget.metrics != null && budget.metrics.readStarted != 0) budget.metrics.bytes += n;
                budget.progress();
            }
            offset += n;
        }
    }

    /** Keep deadlines and partial-frame offsets across socket timeouts in the same transaction. */
    private static final class DownloadBudget {
        private final LongSupplier clock;
        private final long absoluteDeadline;
        private long idleDeadline;
        private final OriginalMetrics metrics;
        private final boolean heartbeat;
        DownloadBudget(LongSupplier clock, OriginalMetrics metrics) {
            this(clock,metrics,false);
        }
        DownloadBudget(LongSupplier clock,OriginalMetrics metrics,boolean heartbeat) {
            this.clock = clock;
            this.metrics = metrics;
            this.heartbeat=heartbeat;
            long now = clock.getAsLong();
            absoluteDeadline = now + (heartbeat?CONTROL_TIMEOUT:DOWNLOAD_TIMEOUT) * 1000000L;
            idleDeadline = now + DOWNLOAD_IDLE_TIMEOUT * 1000000L;
        }
        long remainingMillis() throws SocketTimeoutException {
            long now = clock.getAsLong();
            check(now);
            return Math.max(1, Math.min(absoluteDeadline - now, idleDeadline - now) / 1000000L);
        }
        void progress() throws SocketTimeoutException {
            long now = clock.getAsLong();
            check(now);
            idleDeadline = now + DOWNLOAD_IDLE_TIMEOUT * 1000000L;
        }
        private void check(long now) throws SocketTimeoutException {
            if (heartbeat && now - absoluteDeadline >= 0) throw new SocketTimeoutException("等待相机保活响应超时。");
            if (now - absoluteDeadline >= 0) throw new SocketTimeoutException("相机原图下载超过最长等待时间，请重新连接后重试。");
            if (now - idleDeadline >= 0) throw new SocketTimeoutException("相机原图传输长时间没有进展，请检查相机和 Wi-Fi 后重试。");
        }
    }
    private static void send(OutputStream out, int type, byte[] p) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream(p.length + 8); put32(bytes, p.length + 8L); put32(bytes, type); bytes.write(p); out.write(bytes.toByteArray()); out.flush();
    }
    private static void put32(OutputStream out, long value) throws IOException { for (int i = 0; i < 4; i++) out.write((int) (value >>> (8 * i)) & 255); }
    private static long u32(byte[] p, int off) { return (p[off] & 255L) | ((p[off + 1] & 255L) << 8) | ((p[off + 2] & 255L) << 16) | ((p[off + 3] & 255L) << 24); }
    private static long u64(byte[] p, int off) { return u32(p, off) | (u32(p, off + 4) << 32); }
    private static final class Header { final long type, payload; Header(long type, long payload) { this.type = type; this.payload = payload; } }
}
