package com.vehiclebridge.collector;

import java.io.Closeable;
import java.io.IOException;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/** Independent foreground LAN adapter. Does not access OEM APIs, MQTT, preferences or Android UI. */
public final class LocalHeadUnitLink implements Closeable {
    public static final int PHONE_TCP_PORT = 5366, PHONE_UDP_PORT = 19321, HEAD_UNIT_UDP_PORT = 19323;
    public static final int MAX_UDP_BYTES = 60000;
    private static final int CONNECT_TIMEOUT_MS = 3000, REQUEST_INTERVAL_MS = 250;
    public enum Channel { TCP, UDP }
    public enum Delivery { TCP_CHUNKS_ACKNOWLEDGED_END_WRITTEN, UDP_SUBMITTED }

    public static final class Config {
        public final String vehicleId, phoneHost;
        public final int phoneTcpPort, phoneUdpPort, headUnitUdpPort;
        public final LocalTcpFrames.Timing timing;
        public Config(String vehicleId, String phoneAddress) {
            this(vehicleId, phoneAddress, PHONE_TCP_PORT, PHONE_UDP_PORT, HEAD_UNIT_UDP_PORT, new LocalTcpFrames.Timing());
        }
        /** Alternate ports/timing support standalone loopback tests without claiming device acceptance. */
        public Config(String vehicleId, String phoneAddress, int tcpPort, int phoneUdpPort, int headUnitUdpPort,
                      LocalTcpFrames.Timing timing) {
            if (!validVehicleId(vehicleId))
                throw new IllegalArgumentException("LOCAL_INVALID_VEHICLE_ID");
            checkPort(tcpPort); checkPort(phoneUdpPort); checkPort(headUnitUdpPort);
            String address = phoneAddress == null ? "" : phoneAddress.trim();
            int colon = address.indexOf(':');
            if (colon >= 0) {
                if (!address.substring(colon + 1).equals(Integer.toString(tcpPort)))
                    throw new IllegalArgumentException("LOCAL_INVALID_PHONE_PORT");
                address = address.substring(0, colon);
            }
            if (address.length() > 253 || !address.matches("[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?"))
                throw new IllegalArgumentException("LOCAL_EXPLICIT_PHONE_HOST_REQUIRED");
            if ("0.0.0.0".equals(address) || "255.255.255.255".equals(address))
                throw new IllegalArgumentException("LOCAL_UNICAST_PHONE_REQUIRED");
            if (timing == null) throw new IllegalArgumentException("LOCAL_MISSING_TIMING");
            this.vehicleId = vehicleId; phoneHost = address; phoneTcpPort = tcpPort;
            this.phoneUdpPort = phoneUdpPort; this.headUnitUdpPort = headUnitUdpPort; this.timing = timing;
        }
        /** Matches HeadUnitPairing's Unicode single-topic-level contract; preserves the original string. */
        private static boolean validVehicleId(String value) {
            if (value == null || value.isEmpty() || value.getBytes(StandardCharsets.UTF_8).length > 65535) return false;
            boolean hasNonWhitespace = false;
            for (int i = 0; i < value.length(); i++) {
                char c = value.charAt(i);
                int code = c;
                if (Character.isHighSurrogate(c)) {
                    if (++i >= value.length() || !Character.isLowSurrogate(value.charAt(i))) return false;
                    code = Character.toCodePoint(c, value.charAt(i));
                } else if (Character.isLowSurrogate(c)) return false;
                if (code == 0 || code == '/' || code == '+' || code == '#' || (code >= 0xfdd0 && code <= 0xfdef)
                        || (code & 0xffff) == 0xfffe || (code & 0xffff) == 0xffff) return false;
                if (!isWhitespaceAndNewline(code)) hasNonWhitespace = true;
            }
            return hasNonWhitespace;
        }
        private static boolean isWhitespaceAndNewline(int code) {
            // Unicode White_Space, the Foundation whitespacesAndNewlines set; no String.trim normalization.
            return (code >= 9 && code <= 13) || code == 0x20 || code == 0x85 || code == 0xa0 || code == 0x1680
                    || (code >= 0x2000 && code <= 0x200a) || code == 0x2028 || code == 0x2029
                    || code == 0x202f || code == 0x205f || code == 0x3000;
        }
        private static void checkPort(int value) {
            if (value < 1 || value > 65535) throw new IllegalArgumentException("LOCAL_INVALID_PORT");
        }
    }
    public static final class Status {
        public final boolean running, tcpConnected, udpListening;
        /** Fixed redacted code: never includes host, vehicle ID, payload or underlying OS messages. */
        public final String code;
        private Status(boolean running, boolean tcpConnected, boolean udpListening, String code) {
            this.running = running; this.tcpConnected = tcpConnected; this.udpListening = udpListening; this.code = code;
        }
    }
    public static final class SnapshotRequest {
        public final String vehicleId, sourcePeer;
        public final Channel channel;
        public final long generation;
        private final LocalHeadUnitLink owner;
        private SnapshotRequest(LocalHeadUnitLink owner, String sourcePeer, Channel channel, long generation) {
            this.owner = owner; vehicleId = owner.config.vehicleId; this.sourcePeer = sourcePeer;
            this.channel = channel; this.generation = generation;
        }
    }
    public static final class SendResult {
        public final Delivery delivery;
        public final int bytes, acknowledgedChunks;
        private SendResult(Delivery delivery, int bytes, int chunks) {
            this.delivery = delivery; this.bytes = bytes; acknowledgedChunks = chunks;
        }
    }
    public interface Listener {
        /** Calls occur on module I/O/caller threads. Post onto the service's single collector worker. */
        void onSnapshotRequested(SnapshotRequest request);
        void onStatus(Status status);
    }
    private final Object lock = new Object();
    private final Config config;
    private final Listener listener;
    private final byte[] exactRequest;
    private boolean running, connecting;
    private long generation, lastRequestNanos;
    private InetAddress phone;
    private DatagramSocket udp;
    private Socket connectingSocket;
    private LocalTcpFrames.Session tcp;
    private Thread udpThread;

    public LocalHeadUnitLink(Config config, Listener listener) {
        if (config == null || listener == null) throw new IllegalArgumentException("LOCAL_MISSING_DEPENDENCY");
        this.config = config; this.listener = listener;
        exactRequest = (config.vehicleId + "联动=车辆状态").getBytes(StandardCharsets.UTF_8);
    }
    /** Call on a worker. DNS is resolved once, then TCP and UDP are pinned to one IPv4 for this run. */
    public void start() throws IOException {
        final long run;
        synchronized (lock) {
            if (running) throw new IOException("LOCAL_ALREADY_STARTED");
            running = true; run = ++generation; lastRequestNanos = 0;
        }
        status(run, "LOCAL_STARTING");
        DatagramSocket bound = null;
        try {
            InetAddress resolved = resolveIPv4(config.phoneHost);
            bound = new DatagramSocket(null); bound.setBroadcast(false); bound.setSoTimeout(200);
            synchronized (lock) { requireRun(run); phone = resolved; udp = bound; }
            bound.bind(new InetSocketAddress(config.headUnitUdpPort));
            final DatagramSocket current = bound;
            Thread reader = LocalTcpFrames.daemonFactory("VehicleBridge-local-UDP-reader").newThread(() -> udpLoop(run, current, resolved));
            synchronized (lock) { requireRun(run); udpThread = reader; reader.start(); }
            status(run, "LOCAL_UDP_LISTENING_UNAUTHENTICATED");
        } catch (IOException error) {
            if (bound != null) bound.close(); stopRun(run); throw new IOException("LOCAL_START_FAILED");
        }
        // UDP remains usable when the foreground phone server is not yet listening. Retry TCP explicitly.
        try { connectTcp(run); }
        catch (IOException error) { status(run, "LOCAL_TCP_CONNECT_FAILED_UDP_AVAILABLE"); }
    }
    public void reconnectTcp() throws IOException {
        long run; synchronized (lock) { requireRunning(); run = generation; }
        connectTcp(run);
    }
    private void connectTcp(final long run) throws IOException {
        final Socket candidate = new Socket(); final InetAddress peer;
        synchronized (lock) {
            requireRun(run);
            if (connecting || (tcp != null && tcp.isOpen())) { closeSocket(candidate); throw new IOException("LOCAL_TCP_ALREADY_ACTIVE"); }
            connecting = true; connectingSocket = candidate; peer = phone;
        }
        LocalTcpFrames.Session fresh = null;
        try {
            status(run, "LOCAL_TCP_CONNECTING");
            candidate.connect(new InetSocketAddress(peer, config.phoneTcpPort), CONNECT_TIMEOUT_MS);
            fresh = new LocalTcpFrames.Session(candidate, new LocalTcpFrames.Listener() {
                @Override public void onPayload(byte[] payload) {
                    acceptRequest(run, payload, Channel.TCP, peer.getHostAddress() + ":" + config.phoneTcpPort);
                }
                @Override public void onClosed(String code) { status(run, code); }
            }, config.timing);
            synchronized (lock) { requireRun(run); tcp = fresh; fresh.start(); }
            status(run, "LOCAL_TCP_CONNECTED_UNAUTHENTICATED");
        } catch (IOException error) {
            if (fresh != null) fresh.close(); else closeSocket(candidate);
            throw new IOException("LOCAL_TCP_CONNECT_FAILED");
        } finally {
            synchronized (lock) { if (connectingSocket == candidate) { connectingSocket = null; connecting = false; } }
        }
    }
    private void udpLoop(long run, DatagramSocket current, InetAddress allowed) {
        // One extra byte detects datagram truncation, including packets larger than our strict limit.
        byte[] buffer = new byte[MAX_UDP_BYTES + 1];
        try {
            while (active(run)) {
                DatagramPacket packet = new DatagramPacket(buffer, buffer.length);
                try { current.receive(packet); } catch (SocketTimeoutException idle) { continue; }
                if (!allowed.equals(packet.getAddress())) continue;
                if (packet.getLength() > MAX_UDP_BYTES) { status(run, "LOCAL_UDP_MESSAGE_LIMIT"); continue; }
                byte[] payload = Arrays.copyOfRange(packet.getData(), packet.getOffset(), packet.getOffset() + packet.getLength());
                acceptRequest(run, payload, Channel.UDP, packet.getAddress().getHostAddress() + ":" + packet.getPort());
            }
        } catch (IOException error) { if (active(run)) status(run, "LOCAL_UDP_IO_FAILED"); }
        finally { current.close(); }
    }
    private void acceptRequest(long run, byte[] payload, Channel channel, String sourcePeer) {
        // Exact bytes: no trimming, substring matching, broadcast discovery, JSON commands or controls.
        if (!Arrays.equals(exactRequest, payload)) return;
        synchronized (lock) {
            if (!activeLocked(run)) return;
            long now = System.nanoTime();
            if (lastRequestNanos != 0 && now - lastRequestNanos < REQUEST_INTERVAL_MS * 1000000L) return;
            lastRequestNanos = now;
        }
        try { listener.onSnapshotRequested(new SnapshotRequest(this, sourcePeer, channel, run)); }
        catch (RuntimeException error) { status(run, "LOCAL_SNAPSHOT_CALLBACK_FAILED"); }
    }
    /** A delayed collector callback must use reply so a stop/start invalidates the old request. */
    public SendResult reply(SnapshotRequest request, byte[] payload, Channel channel) throws IOException {
        if (request == null || request.owner != this) throw new IOException("LOCAL_INVALID_REQUEST_CONTEXT");
        return sendSnapshotForRun(request.generation, payload, channel);
    }
    /** Explicit caller-initiated status publication; no automatic query/control or silent transport fallback. */
    public SendResult sendSnapshot(byte[] payload, Channel channel) throws IOException {
        long run; synchronized (lock) { requireRunning(); run = generation; }
        return sendSnapshotForRun(run, payload, channel);
    }
    private SendResult sendSnapshotForRun(long run, byte[] payload, Channel channel) throws IOException {
        if (payload == null || payload.length == 0 || payload.length > LocalTcpFrames.MAX_MESSAGE_BYTES)
            throw new IOException("LOCAL_MESSAGE_LIMIT");
        byte[] snapshot = payload.clone(); validateUTF8(snapshot);
        if (channel == Channel.TCP) {
            LocalTcpFrames.Session current;
            synchronized (lock) { requireRun(run); current = tcp; }
            if (current == null || !current.isOpen()) throw new IOException("LOCAL_TCP_NOT_CONNECTED");
            LocalTcpFrames.SendReceipt receipt = current.send(snapshot);
            synchronized (lock) { requireRun(run); }
            return new SendResult(Delivery.TCP_CHUNKS_ACKNOWLEDGED_END_WRITTEN, receipt.bytes, receipt.acknowledgedChunks);
        }
        if (channel != Channel.UDP) throw new IOException("LOCAL_CHANNEL_REQUIRED");
        if (snapshot.length > MAX_UDP_BYTES) throw new IOException("LOCAL_UDP_MESSAGE_LIMIT");
        synchronized (lock) {
            requireRun(run);
            if (udp == null || udp.isClosed()) throw new IOException("LOCAL_UDP_NOT_LISTENING");
            try { udp.send(new DatagramPacket(snapshot, snapshot.length, phone, config.phoneUdpPort)); }
            catch (IOException error) { throw new IOException("LOCAL_UDP_SEND_FAILED"); }
        }
        return new SendResult(Delivery.UDP_SUBMITTED, snapshot.length, 0);
    }
    private static void validateUTF8(byte[] payload) throws IOException {
        try { StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(payload)); }
        catch (CharacterCodingException error) { throw new IOException("LOCAL_INVALID_UTF8"); }
    }
    private static InetAddress resolveIPv4(String host) throws IOException {
        try {
            for (InetAddress address : InetAddress.getAllByName(host)) {
                if (address instanceof Inet4Address && !address.isAnyLocalAddress() && !address.isMulticastAddress()
                        && !"255.255.255.255".equals(address.getHostAddress())) return address;
            }
        } catch (IOException error) { throw new IOException("LOCAL_PHONE_RESOLUTION_FAILED"); }
        throw new IOException("LOCAL_UNICAST_IPV4_REQUIRED");
    }
    public boolean isRunning() { synchronized (lock) { return running; } }
    public boolean isCurrent(SnapshotRequest request) {
        synchronized (lock) { return request != null && request.owner == this && activeLocked(request.generation); }
    }
    private boolean active(long run) { synchronized (lock) { return activeLocked(run); } }
    private boolean activeLocked(long run) { return running && run == generation; }
    private void requireRunning() throws IOException { if (!running) throw new IOException("LOCAL_STOPPED"); }
    private void requireRun(long run) throws IOException { if (!activeLocked(run)) throw new IOException("LOCAL_STALE_RUN"); }
    private void status(long run, String code) {
        Status snapshot;
        synchronized (lock) {
            if (!activeLocked(run)) return;
            snapshot = new Status(true, tcp != null && tcp.isOpen(), udp != null && !udp.isClosed(), code);
        }
        try { listener.onStatus(snapshot); } catch (RuntimeException ignored) { /* Never log untrusted callback text. */ }
    }
    private void stopRun(long run) { synchronized (lock) { if (!activeLocked(run)) return; } stop(); }
    public void onBackground() { stop(); }
    public void stop() {
        final DatagramSocket oldUDP; final LocalTcpFrames.Session oldTCP; final Socket oldConnecting; final Thread oldReader;
        synchronized (lock) {
            running = false; generation++; oldUDP = udp; udp = null; oldTCP = tcp; tcp = null;
            oldConnecting = connectingSocket; connectingSocket = null; connecting = false;
            oldReader = udpThread; udpThread = null; phone = null; lastRequestNanos = 0;
        }
        if (oldUDP != null) oldUDP.close();
        if (oldConnecting != null) closeSocket(oldConnecting);
        if (oldTCP != null) oldTCP.close();
        if (oldReader != null && oldReader != Thread.currentThread()) {
            oldReader.interrupt();
            try { oldReader.join(1000); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
        }
        try { listener.onStatus(new Status(false, false, false, "LOCAL_STOPPED")); } catch (RuntimeException ignored) { }
    }
    @Override public void close() { stop(); }
    private static void closeSocket(Socket socket) { try { socket.close(); } catch (IOException ignored) { } }
}
