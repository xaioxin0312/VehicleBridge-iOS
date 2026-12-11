import com.vehiclebridge.collector.SimpleMqttClient;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

/** Exercises production MQTT over actual loopback sockets, never a replacement client implementation. */
public final class MqttCollectorLoopbackTest {
    private static final int TIMEOUT = 1800;
    private static final AtomicInteger checks = new AtomicInteger();
    private interface Scenario { void run(Socket socket) throws Exception; }
    private interface ClientScenario { void run(SimpleMqttClient client, String url) throws Exception; }
    private static final class Packet {
        final int header; final byte[] body;
        Packet(int header, byte[] body) { this.header = header; this.body = body; }
    }
    private static void check(boolean condition, String message) {
        checks.incrementAndGet(); if (!condition) throw new AssertionError(message);
    }
    private static Packet packet(InputStream input) throws IOException {
        int header = input.read(); if (header < 0) throw new IOException("unexpected EOF");
        int length = 0, factor = 1;
        for (int count = 0; count < 4; count++) {
            int digit = input.read(); if (digit < 0) throw new IOException("EOF in length");
            length += (digit & 127) * factor;
            if ((digit & 128) == 0) {
                if (length > 1024 * 1024) throw new IOException("test packet too large");
                byte[] body = new byte[length]; int read = 0;
                while (read < length) { int n = input.read(body, read, length - read); if (n < 0) throw new IOException("EOF in body"); read += n; }
                return new Packet(header, body);
            }
            factor *= 128;
        }
        throw new IOException("bad length");
    }
    private static byte[] wire(int header, byte[] body) throws IOException {
        ByteArrayOutputStream output = new ByteArrayOutputStream(); output.write(header);
        int length = body.length;
        do { int digit = length % 128; length /= 128; output.write(digit | (length > 0 ? 128 : 0)); } while (length > 0);
        output.write(body); return output.toByteArray();
    }
    private static void send(Socket socket, int... bytes) throws IOException {
        byte[] response = new byte[bytes.length]; for (int i = 0; i < bytes.length; i++) response[i] = (byte) bytes[i];
        socket.getOutputStream().write(response); socket.getOutputStream().flush();
    }
    private static void fragment(Socket socket, byte[] bytes) throws IOException {
        // Each body byte is a separate write, including multibyte remaining length and UTF-8 characters.
        for (byte value : bytes) { socket.getOutputStream().write(value); socket.getOutputStream().flush(); }
    }
    private static Packet connectPacket(Socket socket) throws Exception {
        Packet connect = packet(socket.getInputStream()); check(connect.header == 0x10, "CONNECT expected");
        check(Arrays.equals(Arrays.copyOf(connect.body, 7), new byte[]{0,4,'M','Q','T','T',4}), "MQTT 3.1.1 protocol"); return connect;
    }
    private static void connack(Socket socket) throws Exception { connectPacket(socket); fragment(socket, new byte[]{0x20, 2, 0, 0}); }
    private static int id(Packet packet) {
        if ((packet.header & 0xf0) != 0x30) return (packet.body[0] & 255) * 256 + (packet.body[1] & 255);
        int length = (packet.body[0] & 255) * 256 + (packet.body[1] & 255);
        return (packet.body[length + 2] & 255) * 256 + (packet.body[length + 3] & 255);
    }
    private static String topic(Packet packet) {
        int length = (packet.body[0] & 255) * 256 + (packet.body[1] & 255);
        return new String(packet.body, 2, length, StandardCharsets.UTF_8);
    }
    private static void ack(Socket socket, int header, int id) throws IOException { send(socket, header, 2, id >>> 8, id & 255); }
    private static byte[] incoming(String topic, String payload, int qos, boolean retained, boolean duplicate, int id) throws IOException {
        byte[] name = topic.getBytes(StandardCharsets.UTF_8); ByteArrayOutputStream body = new ByteArrayOutputStream();
        body.write(name.length >>> 8); body.write(name.length & 255); body.write(name);
        if (qos == 1) { body.write(id >>> 8); body.write(id & 255); }
        body.write(payload.getBytes(StandardCharsets.UTF_8));
        return wire(0x30 | (qos << 1) | (retained ? 1 : 0) | (duplicate ? 8 : 0), body.toByteArray());
    }
    private static void withBroker(Scenario server, ClientScenario action) throws Exception { withBroker(30, server, action); }
    private static void withBroker(int keepalive, Scenario server, ClientScenario action) throws Exception {
        AtomicReference<Throwable> serverError = new AtomicReference<>();
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
            listener.setSoTimeout(6000);
            Thread thread = new Thread(() -> {
                try (Socket socket = listener.accept()) { socket.setSoTimeout(6000); server.run(socket); }
                catch (Throwable e) { serverError.set(e); }
            }, "mqtt-loopback-broker"); thread.start();
            try (SimpleMqttClient client = new SimpleMqttClient(TIMEOUT, keepalive)) {
                String host = listener.getInetAddress().getHostAddress();
                action.run(client, "mqtt://" + (host.contains(":") ? "[" + host + "]" : host) + ":" + listener.getLocalPort());
            } finally { thread.join(6500); check(!thread.isAlive(), "broker thread completed"); }
            if (serverError.get() != null) throw new AssertionError("loopback broker failed", serverError.get());
        }
    }
    private static void failure(ClientScenario action, String expected, SimpleMqttClient client, String url) throws Exception {
        try { action.run(client, url); throw new AssertionError("expected " + expected); }
        catch (IOException e) { check(e.getMessage().contains(expected), "error context: " + e.getMessage()); }
    }
    private static Thread publishing(SimpleMqttClient client, String topic, AtomicReference<Throwable> error, CountDownLatch completed) {
        Thread thread = new Thread(() -> { try { client.publish(topic, "{}"); } catch (Throwable e) { error.set(e); } finally { completed.countDown(); } });
        thread.start(); return thread;
    }
    private static byte[] field(byte[] body, int[] position) {
        int start = position[0], length = (body[start] & 255) * 256 + (body[start + 1] & 255);
        position[0] += length + 2; return Arrays.copyOfRange(body, start + 2, start + 2 + length);
    }
    private static void credentialWire() throws Exception {
        String username = "  broker-user  ", password = "  pass\0word\uffff  ";
        withBroker(socket -> {
            Packet connect = connectPacket(socket); check((connect.body[7] & 255) == 0xc2, "credential flags QoS clean session");
            int[] position = {10}; check(new String(field(connect.body, position), StandardCharsets.UTF_8).equals("credential-test"), "CONNECT client ID");
            check(Arrays.equals(field(connect.body, position), username.getBytes(StandardCharsets.UTF_8)), "CONNECT username spaces preserved exactly");
            check(Arrays.equals(field(connect.body, position), password.getBytes(StandardCharsets.UTF_8)), "CONNECT binary password preserves NUL and noncharacter");
            check(position[0] == connect.body.length, "CONNECT credentials exact body boundary"); send(socket, 0x20, 2, 0, 0);
            check(socket.getInputStream().read() == -1, "credential connection closes");
        }, (client, url) -> { client.connect(url, "credential-test", username, password); check(client.isConnected(), "binary password CONNECT succeeds"); });
        for (String usernameValue : new String[]{"name\0", "name\ufdd0", "name\uffff", "name\ud83f\udffe", "name\ud800"})
            try (SimpleMqttClient client = new SimpleMqttClient()) {
                failure((c, u) -> c.connect(u, "test", usernameValue, ""), usernameValue.endsWith("\ud800") ? "UTF-8" : "noncharacter", client, "mqtt://localhost:1");
            }
        try (SimpleMqttClient client = new SimpleMqttClient()) {
            failure((c, u) -> c.connect(u, "test", "", "\ud800"), "UTF-8", client, "mqtt://localhost:1");
        }
        withBroker(socket -> { connack(socket); check(socket.getInputStream().read() == -1, "invalid Unicode topic sends no data"); }, (client, url) -> {
            client.connect(url, "test", "", ""); failure((c, u) -> c.publish("topic/\ufdd0", "{}"), "noncharacter", client, url);
            failure((c, u) -> c.subscribe("topic/\uffff"), "noncharacter", client, url);
            check(client.isConnected(), "invalid topic does not consume pending exchange");
        });
    }
    public static void main(String[] args) throws Exception {
        credentialWire();
        withBroker(socket -> {
            Packet connect = connectPacket(socket); check((connect.body[7] & 255) == 0xc2, "password-only requires username flag");
            check(connect.body[8] == 0 && connect.body[9] == 30, "bounded MQTT keepalive is advertised"); send(socket, 0x20, 2, 0, 0);
            for (int expected = 1; expected <= 2; expected++) {
                Packet publication = packet(socket.getInputStream()); check(publication.header == 0x32, "QoS1 retain=false");
                check(id(publication) == expected, "packet IDs increase"); ack(socket, 0x40, id(publication));
            }
            check(socket.getInputStream().read() == -1, "client closes cleanly");
        }, (client, url) -> {
            client.connect(url, "test-collector", "", "password"); client.publish("vehiclebridge/V-1/state", "{}"); client.publish("vehiclebridge/V-1/state", "{}");
            check(client.isConnected(), "matched PUBACK preserves connection");
        });
        for (int code = 1; code <= 5; code++) {
            final int responseCode = code;
            withBroker(socket -> { packet(socket.getInputStream()); send(socket, 0x20, 2, 0, responseCode); }, (client, url) -> {
                failure((c, u) -> c.connect(u, "test", "", ""), "CONNACK " + responseCode, client, url); check(!client.isConnected(), "rejected connection closed");
            });
        }
        withBroker(socket -> { connack(socket); Packet p = packet(socket.getInputStream()); ack(socket, 0x40, id(p) + 1); }, (client, url) -> {
            client.connect(url, "test", "", ""); failure((c, u) -> c.publish("a/b", "{}"), "PUBACK id=", client, url); check(!client.isConnected(), "wrong id closes");
        });
        withBroker(socket -> { connack(socket); packet(socket.getInputStream()); send(socket, 0x40, 0x82, 0, 0, 1); }, (client, url) -> {
            client.connect(url, "test", "", ""); failure((c, u) -> c.publish("a/b", "{}"), "non-minimal", client, url);
        });
        withBroker(socket -> { connack(socket); packet(socket.getInputStream()); send(socket, 0x41, 2, 0, 1); }, (client, url) -> {
            client.connect(url, "test", "", ""); failure((c, u) -> c.publish("a/b", "{}"), "response header", client, url);
        });
        withBroker(socket -> { packet(socket.getInputStream()); send(socket, 0x20, 2, 1, 0); }, (client, url) -> failure((c, u) -> c.connect(u, "t", "", ""), "flags=1", client, url));
        withBroker(socket -> { connack(socket); check(socket.getInputStream().read() == -1, "invalid topic sends no data"); }, (client, url) -> {
            client.connect(url, "test", "", ""); failure((c, u) -> c.publish("a/+", "{}"), "wildcards", client, url);
        });
        // SUBACK rejection and cross-kind ACK must fail the specific outstanding exchange.
        for (int bad = 0; bad < 3; bad++) {
            final int variant = bad;
            withBroker(socket -> {
                connack(socket); Packet sub = packet(socket.getInputStream()); check(sub.header == 0x82, "SUBSCRIBE QoS1");
                if (variant == 0) send(socket, 0x90, 3, id(sub) >>> 8, id(sub) & 255, 128);
                else if (variant == 1) ack(socket, 0x40, id(sub));
                else send(socket, 0x90, 3, 0, (id(sub) + 1) & 255, 1);
            }, (client, url) -> {
                client.connect(url, "test", "", ""); failure((c, u) -> c.subscribe("v/cmd"), variant == 0 ? "SUBACK rejected" : variant == 1 ? "PUBACK id=" : "SUBACK id=", client, url);
            });
        }
        // Several concurrent exchanges: ACKs are out of order, messages arrive between ACKs, and all reads stay in production reader.
        CountDownLatch received = new CountDownLatch(3), published = new CountDownLatch(2);
        AtomicReference<Throwable> asynchronous = new AtomicReference<>();
        withBroker(socket -> {
            connack(socket); Packet sub = packet(socket.getInputStream()); check(sub.header == 0x82, "actual command SUBSCRIBE");
            byte[] subTopic = Arrays.copyOfRange(sub.body, 4, sub.body.length - 1);
            check(new String(subTopic, StandardCharsets.UTF_8).equals("v/cmd"), "subscribed exact command direction");
            send(socket, 0x90, 3, id(sub) >>> 8, id(sub) & 255, 1);
            Packet first = packet(socket.getInputStream()), second = packet(socket.getInputStream());
            check(first.header == 0x32 && second.header == 0x32, "both outgoing publications before either ACK");
            String longPayload = "查询" + String.join("", java.util.Collections.nCopies(180, "x"));
            fragment(socket, incoming("v/cmd", longPayload, 1, true, true, 321));
            Packet inboundAck = packet(socket.getInputStream()); check(inboundAck.header == 0x40 && id(inboundAck) == 321, "inbound QoS1 PUBACK exact");
            ack(socket, 0x40, id(second));
            fragment(socket, incoming("v/cmd", "QoS0", 0, false, false, 0));
            ack(socket, 0x40, id(first));
            fragment(socket, incoming("v/cmd", "second QoS1", 1, false, false, 322));
            Packet lastAck = packet(socket.getInputStream()); check(lastAck.header == 0x40 && id(lastAck) == 322, "inbound ACK between publications");
            check(received.await(2, TimeUnit.SECONDS), "three reader callbacks received"); check(socket.getInputStream().read() == -1, "close after interleaved flow");
        }, (client, url) -> {
            client.setListener(new SimpleMqttClient.Listener() {
                int count;
                @Override public void onMessage(SimpleMqttClient.Message message) {
                    try {
                        check(message.topic.equals("v/cmd"), "message topic preserved");
                        if (count++ == 0) { check(message.retained && message.duplicate && message.qos == 1, "retained/dup/qos preserved"); check(new String(message.payload, StandardCharsets.UTF_8).startsWith("查询"), "fragmented multibyte payload"); }
                    } catch (Throwable e) { asynchronous.set(e); } finally { received.countDown(); }
                }
                @Override public void onDisconnected(IOException cause) { asynchronous.set(cause); }
            });
            client.connect(url, "test", "", ""); client.subscribe("v/cmd");
            Thread a = publishing(client, "v/state", asynchronous, published), b = publishing(client, "v/reply", asynchronous, published);
            check(published.await(3, TimeUnit.SECONDS), "out-of-order PUBACKs settle matching publishers");
            check(received.await(2, TimeUnit.SECONDS), "callbacks finish"); a.join(500); b.join(500);
            if (asynchronous.get() != null) throw new AssertionError(asynchronous.get()); check(client.isConnected(), "interleaved input remains connected");
        });
        // Reader explicitly rejects a blocking publish from its own callback, without losing the socket.
        CountDownLatch guardChecked = new CountDownLatch(1);
        withBroker(socket -> {
            connack(socket); fragment(socket, incoming("v/cmd", "guard", 0, false, false, 0));
            check(guardChecked.await(2, TimeUnit.SECONDS), "reader self-wait guard runs"); check(socket.getInputStream().read() == -1, "guard generated no PUBLISH");
        }, (client, url) -> {
            client.setListener(new SimpleMqttClient.Listener() {
                @Override public void onMessage(SimpleMqttClient.Message message) {
                    try { client.publish("v/reply", "{}"); asynchronous.set(new AssertionError("reader publish should fail")); }
                    catch (IOException e) { check(e.getMessage().contains("dispatch"), "reader self deadlock guarded"); } finally { guardChecked.countDown(); }
                }
                @Override public void onDisconnected(IOException cause) { }
            });
            client.connect(url, "test", "", ""); check(guardChecked.await(2, TimeUnit.SECONDS), "reader callback does not deadlock"); check(client.isConnected(), "guard does not close connection");
        });
        // Cancellation during CONNECT/SUBSCRIBE/PUBLISH wakes each pending waiter, no caller waits on I/O monitor.
        for (int stage = 0; stage < 3; stage++) {
            final int phase = stage; CountDownLatch awaiting = new CountDownLatch(1);
            withBroker(socket -> {
                if (phase == 0) packet(socket.getInputStream()); else { connack(socket); packet(socket.getInputStream()); }
                awaiting.countDown(); check(socket.getInputStream().read() == -1, "close cancels pending phase " + phase);
            }, (client, url) -> {
                if (phase != 0) client.connect(url, "test", "", "");
                AtomicReference<Throwable> outcome = new AtomicReference<>(); Thread waiting = new Thread(() -> {
                    try { if (phase == 0) client.connect(url, "test", "", ""); else if (phase == 1) client.subscribe("v/cmd"); else client.publish("v/state", "{}"); }
                    catch (Throwable e) { outcome.set(e); }
                }); waiting.start(); check(awaiting.await(2, TimeUnit.SECONDS), "exchange started");
                long start = System.nanoTime(); client.close(); waiting.join(800);
                check(!waiting.isAlive() && outcome.get() instanceof IOException, "cancel settles pending exchange");
                check(System.nanoTime() - start < 800000000L, "cancel bounded independently of request timeout");
            });
        }
        withBroker(socket -> { connack(socket); packet(socket.getInputStream()); check(socket.getInputStream().read() == -1, "PUBACK timeout closes"); }, (client, url) -> {
            client.connect(url, "test", "", ""); long start = System.nanoTime();
            try { client.publish("a/b", "{}"); throw new AssertionError("timeout expected"); }
            catch (java.net.SocketTimeoutException expected) {
                long ms = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - start); check(ms >= TIMEOUT - 100 && ms < TIMEOUT + 1000, "bounded PUBACK timeout=" + ms);
            }
        });
        // Idle PINGREQ/PINGRESP and missing heartbeat response are both tested with short real timers.
        CountDownLatch pingCycle = new CountDownLatch(1);
        withBroker(1, socket -> {
            connack(socket); Packet ping = packet(socket.getInputStream()); check(ping.header == 0xc0 && ping.body.length == 0, "idle PINGREQ");
            fragment(socket, new byte[]{(byte)0xd0, 0}); pingCycle.countDown(); Packet pub = packet(socket.getInputStream()); check(pub.header == 0x32, "publish after PINGRESP");
            ack(socket, 0x40, id(pub)); check(socket.getInputStream().read() == -1, "heartbeat connection closes");
        }, (client, url) -> { client.connect(url, "test", "", ""); check(pingCycle.await(2, TimeUnit.SECONDS), "idle ping response processed"); client.publish("v/state", "{}"); });
        CountDownLatch timedOut = new CountDownLatch(1);
        withBroker(1, socket -> { connack(socket); check(packet(socket.getInputStream()).header == 0xc0, "heartbeat sent before timeout"); check(socket.getInputStream().read() == -1, "missing PINGRESP closes idle socket"); }, (client, url) -> {
            client.setListener(new SimpleMqttClient.Listener() {
                @Override public void onMessage(SimpleMqttClient.Message message) { }
                @Override public void onDisconnected(IOException cause) { check(cause.getMessage().contains("PINGRESP"), "heartbeat error context"); timedOut.countDown(); }
            }); client.connect(url, "test", "", ""); check(timedOut.await(4, TimeUnit.SECONDS), "idle heartbeat failure bounded"); check(!client.isConnected(), "idle disconnect visible");
        });
        String[] invalid = {"wss://localhost/mqtt", "mqtt://user:pass@localhost", "mqtt://localhost/path", "mqtt://localhost?token=test", "mqtt://localhost#fragment", "mqtt://localhost:0"};
        for (String url : invalid) try (SimpleMqttClient client = new SimpleMqttClient()) { failure((c, u) -> c.connect(u, "test", "", ""), url.startsWith("wss") ? "scheme" : url.endsWith(":0") ? "port" : "URL", client, url); }
        System.out.println("collector loopback: PASS (" + checks.get() + " assertions; production MQTT real sockets; bidirectional QoS0/1, fragments, SUBACK, reordered/wrong ACKs, retained, reader guard, cancellation, timeouts, idle heartbeat)");
    }
}
