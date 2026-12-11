package com.vehiclebridge.collector;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.net.URI;
import java.net.URISyntaxException;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLPeerUnverifiedException;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.SSLSocketFactory;

/** MQTT 3.1.1, clean session, QoS 0/1 input and QoS 1 output. Exactly one reader owns input. */
public final class SimpleMqttClient implements Closeable {
    private static final int MAX_PACKET_BYTES = 1024 * 1024;
    private static final int MAX_PENDING = 64;
    public interface Listener {
        /** Called by the reader: enqueue work elsewhere; never wait for a publish in this callback. */
        void onMessage(Message message);
        void onDisconnected(IOException cause);
    }
    public static final class Message {
        public final String topic;
        public final byte[] payload;
        public final int qos;
        public final boolean retained;
        public final boolean duplicate;
        private Message(String topic, byte[] payload, int qos, boolean retained, boolean duplicate) {
            this.topic = topic; this.payload = payload; this.qos = qos;
            this.retained = retained; this.duplicate = duplicate;
        }
    }
    private static final class Pending {
        final int type;
        final CountDownLatch done = new CountDownLatch(1);
        volatile IOException error;
        Pending(int type) { this.type = type; }
        void finish(IOException failure) { error = failure; done.countDown(); }
    }
    private final Object stateLock = new Object();
    private final Object writeLock = new Object();
    private final Map<Integer, Pending> pending = new HashMap<>();
    private final int timeoutMs;
    private final int keepAliveSeconds;
    private volatile Socket socket;
    private volatile OutputStream out;
    private volatile boolean connected;
    private volatile boolean closed;
    private volatile Listener listener;
    private volatile Thread reader;
    private volatile long lastSentNanos;
    private volatile long pingSentNanos;
    private IOException terminalError;
    private Pending connecting;
    private int packetId = 1;

    public SimpleMqttClient() { this(12000, 30); }
    /** Bounded timing can also be selected for embedded networks and real socket contract tests. */
    public SimpleMqttClient(int timeoutMs, int keepAliveSeconds) {
        if (timeoutMs < 100 || timeoutMs > 120000 || keepAliveSeconds < 1 || keepAliveSeconds > 65535)
            throw new IllegalArgumentException("MQTT timing out of range");
        this.timeoutMs = timeoutMs; this.keepAliveSeconds = keepAliveSeconds;
    }
    public void setListener(Listener value) { listener = value; }

    public void connect(String brokerUrl, String clientId, String username, String password) throws IOException {
        final URI uri;
        try { uri = new URI(brokerUrl == null ? "" : brokerUrl.trim()); }
        catch (URISyntaxException e) { throw new IOException("invalid MQTT broker URL"); }
        String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
        if (!"mqtt".equals(scheme) && !"mqtts".equals(scheme)) throw new IOException("broker scheme must be mqtt or mqtts");
        String host = uri.getHost();
        if (host == null || host.length() == 0) throw new IOException("broker host missing");
        if (host.startsWith("[") && host.endsWith("]")) host = host.substring(1, host.length() - 1);
        if (uri.getRawUserInfo() != null || uri.getRawQuery() != null || uri.getRawFragment() != null
                || (uri.getRawPath() != null && !uri.getRawPath().isEmpty() && !"/".equals(uri.getRawPath())))
            throw new IOException("broker URL must contain only scheme, host and port; use username/password fields");
        boolean tls = "mqtts".equals(scheme);
        int port = uri.getPort() == -1 ? (tls ? 8883 : 1883) : uri.getPort();
        if (port < 1 || port > 65535) throw new IOException("invalid MQTT broker port");
        boolean hasPassword = password != null && !password.isEmpty();
        boolean hasUsername = (username != null && !username.isEmpty()) || hasPassword;
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        writeUtf8(body, "MQTT"); body.write(4);
        body.write(2 | (hasUsername ? 128 : 0) | (hasPassword ? 64 : 0));
        writeId(body, keepAliveSeconds);
        writeUtf8(body, clientId == null || clientId.isEmpty() ? "vehiclebridge" : clientId);
        if (hasUsername) writeUtf8(body, username == null ? "" : username);
        if (hasPassword) writeBinary(body, utf8Bytes(password, true));
        Socket connection = new Socket();
        Pending connack = new Pending(0x20);
        synchronized (stateLock) {
            if (closed || socket != null) throw new IOException("MQTT client already used or closed; create a new client");
            socket = connection; connecting = connack;
        }
        try {
            connection.connect(new InetSocketAddress(host, port), timeoutMs);
            connection.setSoTimeout(timeoutMs);
            if (tls) {
                connection = ((SSLSocketFactory) SSLSocketFactory.getDefault()).createSocket(connection, host, port, true);
                synchronized (stateLock) {
                    if (closed) throw disconnected();
                    socket = connection;
                }
                SSLSocket ssl = (SSLSocket) connection;
                ssl.setSoTimeout(timeoutMs); ssl.startHandshake();
                if (!HttpsURLConnection.getDefaultHostnameVerifier().verify(host, ssl.getSession()))
                    throw new SSLPeerUnverifiedException("MQTT TLS hostname mismatch");
            }
            final Socket current = connection;
            final InputStream input = new BufferedInputStream(current.getInputStream());
            synchronized (stateLock) {
                if (closed) throw disconnected();
                out = new BufferedOutputStream(current.getOutputStream());
                reader = new Thread(() -> readLoop(current, input), "VehicleBridge-MQTT-reader");
                reader.setDaemon(true); reader.start();
            }
            sendPacket(0x10, body.toByteArray());
            await(connack);
        } catch (IOException e) { terminate(e, true); throw e; }
        finally { if (!connected) closeSocket(connection); }
    }

    /** Retained is always false. Completion means matching Broker PUBACK, not application success. */
    public void publish(String topic, String payload) throws IOException {
        ensureWorker(); validateTopic(topic);
        if (payload == null) throw new IOException("MQTT payload missing");
        byte[] bytes = payload.getBytes(StandardCharsets.UTF_8);
        if (bytes.length > MAX_PACKET_BYTES - 65540) throw new IOException("MQTT payload too large");
        Pending wait = new Pending(0x40);
        int id = register(wait);
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        writeUtf8(body, topic); writeId(body, id); body.write(bytes);
        exchange(0x32, body.toByteArray(), wait);
    }
    public void subscribe(String topic) throws IOException {
        ensureWorker(); validateTopic(topic);
        Pending wait = new Pending(0x90);
        int id = register(wait);
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        writeId(body, id); writeUtf8(body, topic); body.write(1);
        exchange(0x82, body.toByteArray(), wait);
    }
    private void ensureWorker() throws IOException {
        if (Thread.currentThread() == reader) throw new IOException("MQTT reader callback must dispatch publish/subscribe to a worker");
    }
    private int register(Pending wait) throws IOException {
        synchronized (stateLock) {
            if (!connected || closed) throw disconnected();
            if (pending.size() >= MAX_PENDING) throw new IOException("MQTT pending request limit reached");
            for (int n = 0; n < 65535; n++) {
                int id = packetId++; if (packetId > 65535) packetId = 1;
                if (!pending.containsKey(id)) { pending.put(id, wait); return id; }
            }
            throw new IOException("MQTT packet IDs exhausted");
        }
    }
    private void exchange(int header, byte[] body, Pending wait) throws IOException {
        try { sendPacket(header, body); await(wait); }
        catch (IOException e) { terminate(e, true); throw e; }
    }
    private void await(Pending wait) throws IOException {
        try {
            if (!wait.done.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                SocketTimeoutException e = new SocketTimeoutException("MQTT " + ackName(wait.type) + " timeout");
                terminate(e, true); throw e;
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            IOException failure = new IOException("MQTT wait interrupted"); terminate(failure, true); throw failure;
        }
        if (wait.error != null) throw wait.error;
    }

    private void readLoop(Socket connection, InputStream input) {
        try {
            while (!closed) {
                connection.setSoTimeout(Math.min(250, timeoutMs));
                int header;
                try { header = input.read(); }
                catch (SocketTimeoutException idle) { heartbeat(); continue; }
                if (header < 0) throw new IOException("MQTT EOF");
                long deadline = System.nanoTime() + timeoutMs * 1000000L;
                int length = 0, multiplier = 1, count;
                for (count = 0; count < 4; count++) {
                    int digit = readByte(connection, input, deadline);
                    length += (digit & 127) * multiplier;
                    if ((digit & 128) == 0) {
                        if (count > 0 && digit == 0) throw new IOException("non-minimal MQTT remaining length");
                        break;
                    }
                    multiplier *= 128;
                }
                if (count == 4) throw new IOException("bad MQTT remaining length");
                if (length > MAX_PACKET_BYTES) throw new IOException("MQTT packet too large");
                byte[] body = new byte[length];
                int position = 0;
                while (position < length) {
                    setReadTimeout(connection, deadline);
                    int read = input.read(body, position, length - position);
                    if (read < 0) throw new IOException("MQTT EOF in packet");
                    position += read;
                }
                receive(header, body); heartbeat();
            }
        } catch (IOException e) { terminate(e, true); }
        catch (RuntimeException e) { terminate(new IOException("MQTT reader failed: " + e.getClass().getSimpleName()), true); }
    }
    private void receive(int header, byte[] body) throws IOException {
        if (header == 0x20) {
            if (body.length != 2) throw new IOException("invalid MQTT CONNACK length");
            if (body[0] != 0) throw new IOException("MQTT CONNACK flags=" + (body[0] & 255));
            if (body[1] != 0) throw new IOException(connackError(body[1] & 255));
            synchronized (stateLock) {
                if (connecting == null || connected) throw new IOException("unexpected MQTT CONNACK");
                connected = true; connecting.finish(null); connecting = null;
            }
        } else if (header == 0x40 || header == 0x90) {
            if (body.length != (header == 0x40 ? 2 : 3)) throw new IOException("invalid MQTT " + ackName(header) + " length");
            int id = unsignedId(body, 0);
            synchronized (stateLock) {
                Pending wait = pending.get(id);
                if (id == 0 || wait == null || wait.type != header)
                    throw new IOException("MQTT " + ackName(header) + " id=" + id + " has no matching request");
                if (header == 0x90 && (body[2] & 255) != 0 && (body[2] & 255) != 1)
                    throw new IOException("MQTT SUBACK rejected or invalid grant=" + (body[2] & 255));
                pending.remove(id); wait.finish(null);
            }
        } else if ((header & 0xf0) == 0x30) {
            if (!connected) throw new IOException("MQTT PUBLISH before CONNACK");
            int qos = (header >>> 1) & 3;
            if (qos > 1 || body.length < 2 || (qos == 0 && (header & 8) != 0))
                throw new IOException("invalid MQTT PUBLISH flags/length");
            int topicLength = unsignedId(body, 0), position = 2 + topicLength;
            if (topicLength == 0 || position + (qos == 1 ? 2 : 0) > body.length)
                throw new IOException("invalid MQTT PUBLISH topic length");
            String topic = decodeUtf8(body, 2, topicLength); validateTopic(topic);
            if (qos == 1) {
                int id = unsignedId(body, position); position += 2;
                if (id == 0) throw new IOException("MQTT PUBLISH packet ID is zero");
                sendPacket(0x40, new byte[]{(byte) (id >>> 8), (byte) id});
            }
            byte[] payload = new byte[body.length - position]; System.arraycopy(body, position, payload, 0, payload.length);
            Listener target = listener;
            if (!closed && target != null) target.onMessage(new Message(topic, payload, qos, (header & 1) != 0, (header & 8) != 0));
        } else if (header == 0xd0 && body.length == 0) {
            pingSentNanos = 0;
        } else throw new IOException("unexpected MQTT response header=" + header);
    }
    private void heartbeat() throws IOException {
        if (!connected || closed) return;
        long now = System.nanoTime(), ping = pingSentNanos;
        if (ping != 0 && now - ping >= timeoutMs * 1000000L) throw new SocketTimeoutException("MQTT PINGRESP timeout");
        if (ping == 0 && now - lastSentNanos >= keepAliveSeconds * 500000000L) {
            pingSentNanos = now; sendPacket(0xc0, new byte[0]);
        }
    }
    private void sendPacket(int header, byte[] body) throws IOException {
        synchronized (writeLock) {
            OutputStream output = out;
            if (closed || output == null) throw disconnected();
            output.write(header); writeRemainingLength(output, body.length); output.write(body); output.flush();
            lastSentNanos = System.nanoTime();
        }
    }
    private IOException disconnected() {
        synchronized (stateLock) { return terminalError != null ? terminalError : new IOException("MQTT not connected or closed"); }
    }
    private void terminate(IOException reason, boolean notify) {
        final Socket current;
        final Listener target;
        synchronized (stateLock) {
            if (closed) return;
            terminalError = reason; connected = false; closed = true;
            current = socket; socket = null; out = null;
            if (connecting != null) { connecting.finish(reason); connecting = null; }
            for (Pending wait : pending.values()) wait.finish(reason);
            pending.clear(); target = notify ? listener : null; listener = null;
        }
        closeSocket(current);
        if (target != null) { try { target.onDisconnected(reason); } catch (RuntimeException ignored) { } }
    }
    public boolean isConnected() { return connected && !closed; }
    @Override public void close() { terminate(new IOException("MQTT client closed"), false); }
    private static void closeSocket(Socket connection) { try { if (connection != null) connection.close(); } catch (IOException ignored) { } }
    private static int unsignedId(byte[] body, int offset) { return ((body[offset] & 255) << 8) | (body[offset + 1] & 255); }
    private static void setReadTimeout(Socket socket, long deadline) throws IOException {
        long remaining = deadline - System.nanoTime();
        if (remaining <= 0) throw new SocketTimeoutException("MQTT fragmented packet timeout");
        socket.setSoTimeout((int) Math.max(1, (remaining + 999999) / 1000000));
    }
    private static int readByte(Socket socket, InputStream input, long deadline) throws IOException {
        setReadTimeout(socket, deadline); int value = input.read();
        if (value < 0) throw new IOException("MQTT EOF in packet"); return value;
    }
    private static String decodeUtf8(byte[] bytes, int offset, int length) throws IOException {
        try { return StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes, offset, length)).toString(); }
        catch (CharacterCodingException e) { throw new IOException("invalid MQTT UTF-8"); }
    }
    private static void validateTopic(String value) throws IOException {
        if (value == null || value.isEmpty() || value.indexOf('+') >= 0 || value.indexOf('#') >= 0 || value.indexOf('\0') >= 0)
            throw new IOException("MQTT topic must be nonempty and contain no NUL or wildcards");
        utf8Bytes(value, false);
    }
    private static byte[] utf8Bytes(String value, boolean binary) throws IOException {
        byte[] bytes = value.getBytes(StandardCharsets.UTF_8);
        if (bytes.length > 65535 || !decodeUtf8(bytes, 0, bytes.length).equals(value))
            throw new IOException("MQTT string has invalid UTF-8 or is too long");
        if (!binary) for (int offset = 0; offset < value.length();) {
            int code = value.codePointAt(offset); offset += Character.charCount(code);
            if (code == 0 || (code >= 0xfdd0 && code <= 0xfdef) || (code & 0xffff) == 0xfffe || (code & 0xffff) == 0xffff)
                throw new IOException("MQTT string contains NUL or Unicode noncharacter");
        }
        return bytes;
    }
    private static void writeRemainingLength(OutputStream stream, int value) throws IOException {
        do { int digit = value % 128; value /= 128; if (value > 0) digit |= 128; stream.write(digit); } while (value > 0);
    }
    private static void writeUtf8(ByteArrayOutputStream output, String value) throws IOException {
        writeBinary(output, utf8Bytes(value, false));
    }
    private static void writeBinary(ByteArrayOutputStream output, byte[] bytes) throws IOException {
        if (bytes.length > 65535) throw new IOException("MQTT string too long"); writeId(output, bytes.length); output.write(bytes);
    }
    private static void writeId(ByteArrayOutputStream output, int value) { output.write((value >>> 8) & 255); output.write(value & 255); }
    private static String ackName(int type) { return type == 0x20 ? "CONNACK" : type == 0x40 ? "PUBACK" : "SUBACK"; }
    private static String connackError(int code) {
        String[] reasons = {"", "协议版本不支持", "Client ID 被拒绝", "服务不可用", "用户名或密码错误", "账号无连接权限"};
        return "MQTT CONNACK " + code + "：" + (code < reasons.length ? reasons[code] : "未知返回码");
    }
}
