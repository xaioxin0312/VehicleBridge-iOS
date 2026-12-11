package com.vehiclebridge.collector;

import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

/** Real loopback sockets, no Android SDK, no broker, no vehicle/OEM calls. */
public final class LocalHeadUnitLinkSocketTest {
    private static int passed;
    private LocalHeadUnitLinkSocketTest() { }
    private interface Checked { void run() throws Exception; }
    public static void main(String[] args) throws Exception {
        test("Unicode vehicle ID preserves identity and checks single-level boundaries", LocalHeadUnitLinkSocketTest::vehicleIdBoundaries);
        test("Unicode query uses exact untrimmed and unnormalized UTF8 bytes", LocalHeadUnitLinkSocketTest::unicodeQuery);
        test("CRC vector and canonical control bytes", LocalHeadUnitLinkSocketTest::crcVector);
        test("socket fragment/coalesced frames and matching duplicates", LocalHeadUnitLinkSocketTest::fragments);
        test("CRC corruption NACK then correct retry", LocalHeadUnitLinkSocketTest::crcRetry);
        test("conflicting duplicate NACK/abort", () -> inboundFailure("TCP_CONFLICTING_DUPLICATE", new byte[][] {
                data(0, "a"), data(0, "b") }, 2));
        test("non-contiguous chunk NACK/abort", () -> inboundFailure("TCP_SEQUENCE_GAP", new byte[][] { data(1, "a") }, 1));
        test("strict magic closes stream", () -> inboundFailure("TCP_BAD_MAGIC", new byte[][] { new byte[] {0, 0} }, 0));
        test("huge UInt32 length rejected before allocation", LocalHeadUnitLinkSocketTest::hugeLength);
        test("bad control CRC rejected", LocalHeadUnitLinkSocketTest::badControl);
        test("wrong END sequence NACK/abort", LocalHeadUnitLinkSocketTest::wrongEnd);
        test("empty END NACK/abort", () -> inboundFailure("TCP_BAD_END", new byte[][] {LocalTcpFrames.control(1, LocalTcpFrames.END)}, 1));
        test("message size upper bound and overflow", LocalHeadUnitLinkSocketTest::messageLimit);
        test("chunk count bound", LocalHeadUnitLinkSocketTest::chunkLimit);
        test("ACK waits all chunks and writes END", LocalHeadUnitLinkSocketTest::outboundACK);
        test("NACK fails immediately without END", () -> outboundFailure("TCP_NACK", LocalTcpFrames.NACK));
        test("disconnect never reports success", () -> outboundFailure("TCP_DISCONNECTED", -1));
        test("missing ACK exactly three writes then timeout", LocalHeadUnitLinkSocketTest::ackTimeout);
        test("lost ACK retry preserves bytes and sequence", LocalHeadUnitLinkSocketTest::lostACK);
        test("single outbound transfer and stop wakes waiter", LocalHeadUnitLinkSocketTest::serialAndStop);
        test("partial frame and incomplete message deadlines", LocalHeadUnitLinkSocketTest::deadlines);
        test("idle deadline closes TCP and no payload", LocalHeadUnitLinkSocketTest::idle);
        test("UDP exact vehicle/explicit destination/UTF8/limit/stale request", LocalHeadUnitLinkSocketTest::udp);
        test("TCP client phone host and full snapshot round trip", LocalHeadUnitLinkSocketTest::headUnitTCP);
        test("stop/restart immediately releases UDP port", LocalHeadUnitLinkSocketTest::restart);
        System.out.println("PASS " + passed + "/" + passed + " local-headunit-link contract tests (real loopback sockets)");
    }
    private static void test(String name, Checked body) throws Exception {
        body.run(); passed++; System.out.println("PASS " + name);
    }
    private static void check(boolean condition, String message) { if (!condition) throw new AssertionError(message); }
    private static byte[] data(long seq, String value) { return LocalTcpFrames.encode(seq, LocalTcpFrames.DATA, value.getBytes(StandardCharsets.UTF_8)); }
    private static LocalTcpFrames.Frame decode(byte[] wire) throws IOException {
        List<LocalTcpFrames.Frame> frames = new ArrayList<LocalTcpFrames.Frame>();
        new LocalTcpFrames.Decoder().feed(wire, 0, wire.length, frames::add);
        check(frames.size() == 1, "one decoded frame"); return frames.get(0);
    }
    private static LocalTcpFrames.Frame readFrame(InputStream input) throws IOException {
        DataInputStream data = new DataInputStream(input); byte[] header = new byte[18]; data.readFully(header);
        int length = ByteBuffer.wrap(header, 10, 4).getInt(); check(length >= 1 && length <= 65000, "bounded test frame");
        byte[] wire = Arrays.copyOf(header, 18 + length); data.readFully(wire, 18, length); return decode(wire);
    }
    private static byte[] join(byte[]... chunks) throws IOException {
        ByteArrayOutputStream result = new ByteArrayOutputStream(); for (byte[] chunk : chunks) result.write(chunk); return result.toByteArray();
    }
    private static void vehicleIdBoundaries() {
        String emoji = new String(Character.toChars(0x1f699));
        String[] accepted = { "CAR-A", "车辆甲", " 车辆甲 " + emoji + " ", "e\u0301", "é", "id\t", "\ufeff车", repeat("a", 65535), repeat("车", 21845), repeat(emoji, 16383) + "abc" };
        for (String value : accepted) {
            LocalHeadUnitLink.Config config = new LocalHeadUnitLink.Config(value, "127.0.0.1");
            check(config.vehicleId.equals(value), "ID retained without trim or normalization");
            check(Arrays.equals(config.vehicleId.getBytes(StandardCharsets.UTF_8), value.getBytes(StandardCharsets.UTF_8)), "ID exact UTF8");
        }
        String[] rejected = { null, "", " ", "\t\r\n", "\u0085", "\u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000",
                "car/a", "car+a", "car#a", "car\0", "\ufdd0", "\ufdef", "\ufffe", "\uffff",
                new String(Character.toChars(0x1fffe)), new String(Character.toChars(0x10ffff)),
                "\ud800", "\udc00", "a\ud800b", repeat("a", 65536), repeat("车", 21845) + "x", repeat(emoji, 16384) };
        for (String value : rejected) {
            try { new LocalHeadUnitLink.Config(value, "127.0.0.1"); throw new AssertionError("Invalid ID admitted"); }
            catch (IllegalArgumentException expected) { check("LOCAL_INVALID_VEHICLE_ID".equals(expected.getMessage()), "fixed ID error"); }
        }
    }
    private static String repeat(String value, int count) {
        StringBuilder result = new StringBuilder(value.length() * count);
        for (int i = 0; i < count; i++) result.append(value);
        return result.toString();
    }
    private static void unicodeQuery() throws Exception {
        String id = " 车辆e\u0301🚙 "; Events events = new Events(); int carPort = freeUDPPort();
        try (DatagramSocket phone = new DatagramSocket(0); LocalHeadUnitLink link = new LocalHeadUnitLink(new LocalHeadUnitLink.Config(id, "127.0.0.1",
                freeTCPPort(), phone.getLocalPort(), carPort, new LocalTcpFrames.Timing()), events)) {
            link.start();
            datagram(phone, carPort, (id.trim() + "联动=车辆状态").getBytes(StandardCharsets.UTF_8));
            datagram(phone, carPort, (" 车辆é🚙 联动=车辆状态").getBytes(StandardCharsets.UTF_8));
            datagram(phone, carPort, (id + "联动=车辆状态 ").getBytes(StandardCharsets.UTF_8));
            check(events.requests.poll(200, TimeUnit.MILLISECONDS) == null, "trimmed/normalized/suffixed IDs ignored");
            datagram(phone, carPort, (id + "联动=车辆状态").getBytes(StandardCharsets.UTF_8));
            LocalHeadUnitLink.SnapshotRequest request = events.requests.poll(2, TimeUnit.SECONDS);
            check(request != null && request.vehicleId.equals(id) && link.isCurrent(request), "exact Unicode ID request");
            check(request.sourcePeer.equals("127.0.0.1:" + phone.getLocalPort()), "Unicode request actual peer");
        }
    }
    private static void crcVector() throws Exception {
        check(LocalTcpFrames.crc16("123456789".getBytes(StandardCharsets.UTF_8)) == 0x4b37, "MODBUS vector");
        byte[] expected = new byte[] {(byte) 0xaa,0x55,0,0,0,1,0,0,0,3,0,0,0,1,0,0,0x40,(byte) 0xbf,0};
        check(Arrays.equals(expected, LocalTcpFrames.control(1, LocalTcpFrames.END)), "canonical END bytes");
    }
    private static final class Pair implements AutoCloseable {
        final Socket remote;
        final LocalTcpFrames.Session session;
        final BlockingQueue<byte[]> payloads = new LinkedBlockingQueue<byte[]>();
        final BlockingQueue<String> closed = new LinkedBlockingQueue<String>();
        Pair() throws Exception { this(new LocalTcpFrames.Timing()); }
        Pair(LocalTcpFrames.Timing timing) throws Exception {
            try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))) {
                remote = new Socket("127.0.0.1", server.getLocalPort()); remote.setSoTimeout(4000);
                Socket accepted = server.accept(); session = new LocalTcpFrames.Session(accepted, new LocalTcpFrames.Listener() {
                    @Override public void onPayload(byte[] payload) { payloads.add(payload); }
                    @Override public void onClosed(String code) { closed.add(code); }
                }, timing); session.start();
            }
        }
        @Override public void close() throws IOException { session.close(); remote.close(); }
        void send(byte[] bytes) throws IOException { remote.getOutputStream().write(bytes); remote.getOutputStream().flush(); }
        LocalTcpFrames.Frame receive() throws IOException { return readFrame(remote.getInputStream()); }
        String awaitClosed() throws InterruptedException {
            String reason = closed.poll(4, TimeUnit.SECONDS); check(reason != null, "closed notification"); return reason;
        }
    }
    private static void fragments() throws Exception {
        try (Pair pair = new Pair()) {
            byte[] first = data(0, "hello "); byte[] second = data(1, "世界");
            for (byte b : first) pair.send(new byte[] {b});
            check(pair.receive().type == LocalTcpFrames.ACK, "split ACK");
            pair.send(join(first, second, second, LocalTcpFrames.control(1, LocalTcpFrames.END)));
            for (int n = 0; n < 3; n++) check(pair.receive().type == LocalTcpFrames.ACK, "coalesced ACK");
            check(Arrays.equals("hello 世界".getBytes(StandardCharsets.UTF_8), pair.payloads.poll(2, TimeUnit.SECONDS)), "assemble once");
            check(pair.payloads.poll(120, TimeUnit.MILLISECONDS) == null, "no duplicate payload");
            pair.send(LocalTcpFrames.control(1, LocalTcpFrames.END));
            check(pair.receive().type == LocalTcpFrames.NACK, "duplicate end NACK");
            check("TCP_BAD_END".equals(pair.awaitClosed()), "duplicate end aborted");
        }
    }
    private static void crcRetry() throws Exception {
        try (Pair pair = new Pair()) {
            byte[] bad = data(0, "a"); bad[18] ^= 1; pair.send(bad);
            check(pair.receive().type == LocalTcpFrames.NACK, "CRC NACK");
            pair.send(join(data(0, "a"), LocalTcpFrames.control(1, LocalTcpFrames.END)));
            check(pair.receive().type == LocalTcpFrames.ACK, "valid retry ACK");
            check(Arrays.equals(new byte[] {'a'}, pair.payloads.poll(2, TimeUnit.SECONDS)), "retry delivered");
        }
    }
    private static void inboundFailure(String expected, byte[][] frames, int replies) throws Exception {
        try (Pair pair = new Pair()) {
            pair.send(join(frames));
            for (int index = 0; index < replies; index++) {
                LocalTcpFrames.Frame reply = pair.receive(); check(reply.validCRC(), "reply valid CRC");
                check(reply.type == (index == replies - 1 ? LocalTcpFrames.NACK : LocalTcpFrames.ACK), "reply kind");
            }
            check(expected.equals(pair.awaitClosed()), expected); check(pair.payloads.isEmpty(), "failure not delivered");
        }
    }
    private static void hugeLength() throws Exception {
        byte[] header = Arrays.copyOf(data(0, "a"), 18); Arrays.fill(header, 10, 14, (byte) 0xff);
        inboundFailure("TCP_BAD_LENGTH", new byte[][] {header}, 0);
    }
    private static void badControl() throws Exception {
        byte[] bytes = LocalTcpFrames.control(0, LocalTcpFrames.ACK); bytes[14] = 1;
        inboundFailure("TCP_BAD_CONTROL", new byte[][] {bytes}, 0);
        byte[] nonzero = LocalTcpFrames.encode(0, LocalTcpFrames.ACK, new byte[] {1});
        inboundFailure("TCP_BAD_CONTROL", new byte[][] {nonzero}, 0);
    }
    private static void wrongEnd() throws Exception {
        inboundFailure("TCP_BAD_END", new byte[][] {data(0, "a"), LocalTcpFrames.control(2, LocalTcpFrames.END)}, 2);
    }
    private static void messageLimit() throws Exception {
        LocalTcpFrames.Receiver receiver = new LocalTcpFrames.Receiver();
        int left = LocalTcpFrames.MAX_MESSAGE_BYTES, seq = 0;
        while (left > 0) {
            int size = Math.min(left, 65000);
            LocalTcpFrames.ReceiveResult result = receiver.accept(decode(LocalTcpFrames.encode(seq++, LocalTcpFrames.DATA, new byte[size])));
            check(result.replyType == LocalTcpFrames.ACK && result.abortCode == null, "exact limit accepted"); left -= size;
        }
        byte[] joined = receiver.accept(decode(LocalTcpFrames.control(1, LocalTcpFrames.END))).message();
        check(joined != null && joined.length == LocalTcpFrames.MAX_MESSAGE_BYTES, "one MiB exact accepted");
        try (Pair pair = new Pair()) {
            byte[] chunk = new byte[65000];
            for (int index = 0; index < 16; index++) { pair.send(LocalTcpFrames.encode(index, LocalTcpFrames.DATA, chunk)); check(pair.receive().type == LocalTcpFrames.ACK, "limit chunk ACK"); }
            pair.send(LocalTcpFrames.encode(16, LocalTcpFrames.DATA, new byte[8577]));
            check(pair.receive().type == LocalTcpFrames.NACK, "overflow NACK");
            check("TCP_MESSAGE_LIMIT".equals(pair.awaitClosed()), "overflow abort");
        }
    }
    private static void chunkLimit() throws Exception {
        LocalTcpFrames.Receiver receiver = new LocalTcpFrames.Receiver();
        for (int seq = 0; seq < LocalTcpFrames.MAX_CHUNKS; seq++) check(receiver.accept(decode(data(seq, "a"))).replyType == LocalTcpFrames.ACK, "small chunk accepted");
        check("TCP_MESSAGE_LIMIT".equals(receiver.accept(decode(data(LocalTcpFrames.MAX_CHUNKS, "a"))).abortCode), "chunk bound");
    }
    private static final class Sender implements AutoCloseable {
        final Thread thread;
        final AtomicReference<LocalTcpFrames.SendReceipt> receipt = new AtomicReference<LocalTcpFrames.SendReceipt>();
        final AtomicReference<String> error = new AtomicReference<String>();
        Sender(LocalTcpFrames.Session session, byte[] payload) {
            thread = new Thread(() -> {
                try { receipt.set(session.send(payload)); } catch (IOException failure) { error.set(failure.getMessage()); }
            }, "test-outbound"); thread.start();
        }
        void await() throws InterruptedException { thread.join(4000); check(!thread.isAlive(), "sender terminated"); }
        @Override public void close() { if (thread.isAlive()) { thread.interrupt(); try { thread.join(1000); } catch (InterruptedException error) { Thread.currentThread().interrupt(); } } }
    }
    private static void outboundACK() throws Exception {
        try (Pair pair = new Pair(); Sender sender = new Sender(pair.session, new byte[65001])) {
            LocalTcpFrames.Frame first = pair.receive(); check(first.sequence == 0 && first.payload().length == 65000, "first chunk");
            pair.send(LocalTcpFrames.control(0, LocalTcpFrames.ACK));
            LocalTcpFrames.Frame second = pair.receive(); check(second.sequence == 1 && second.payload().length == 1, "second chunk");
            pair.send(LocalTcpFrames.control(1, LocalTcpFrames.ACK));
            LocalTcpFrames.Frame end = pair.receive(); check(end.type == LocalTcpFrames.END && end.sequence == 1 && end.validCRC(), "canonical end");
            sender.await(); check(sender.error.get() == null && sender.receipt.get().acknowledgedChunks == 2, "transport-only receipt");
        }
    }
    private static void outboundFailure(String expected, int reply) throws Exception {
        try (Pair pair = new Pair(); Sender sender = new Sender(pair.session, new byte[] {'a'})) {
            LocalTcpFrames.Frame frame = pair.receive();
            if (reply < 0) pair.remote.close(); else pair.send(LocalTcpFrames.control(frame.sequence, reply));
            sender.await(); check(sender.receipt.get() == null && expected.equals(sender.error.get()), "explicit failure " + sender.error.get());
        }
    }
    private static void ackTimeout() throws Exception {
        try (Pair pair = new Pair(); Sender sender = new Sender(pair.session, new byte[] {'a'})) {
            for (int count = 0; count < 3; count++) check(pair.receive().type == LocalTcpFrames.DATA, "exactly three writes");
            sender.await(); check("TCP_ACK_TIMEOUT".equals(sender.error.get()) && sender.receipt.get() == null, "timeout failure");
            check(pair.remote.getInputStream().read() == -1, "no fourth write or end");
        }
    }
    private static void lostACK() throws Exception {
        try (Pair pair = new Pair(); Sender sender = new Sender(pair.session, "retry".getBytes(StandardCharsets.UTF_8))) {
            LocalTcpFrames.Frame original = pair.receive(), duplicate = pair.receive();
            check(Arrays.equals(original.payload(), duplicate.payload()) && original.sequence == duplicate.sequence, "same retry bytes/seq");
            pair.send(LocalTcpFrames.control(duplicate.sequence, LocalTcpFrames.ACK));
            check(pair.receive().type == LocalTcpFrames.END, "end after retry ACK"); sender.await(); check(sender.receipt.get() != null, "retry success");
        }
    }
    private static void serialAndStop() throws Exception {
        try (Pair pair = new Pair(); Sender sender = new Sender(pair.session, new byte[] {1})) {
            pair.receive();
            try { pair.session.send(new byte[] {2}); throw new AssertionError("parallel send admitted"); }
            catch (IOException expected) { check("TCP_TRANSFER_BUSY".equals(expected.getMessage()), "busy code"); }
            pair.session.close(); sender.await(); check(sender.receipt.get() == null && "TCP_STOPPED".equals(sender.error.get()), "close fails pending");
        }
    }
    private static void deadlines() throws Exception {
        try (Pair pair = new Pair(new LocalTcpFrames.Timing(2000, 150, 300))) {
            pair.send(new byte[] {(byte) 0xaa}); check("TCP_FRAME_TIMEOUT".equals(pair.awaitClosed()), "partial header deadline");
        }
        try (Pair pair = new Pair(new LocalTcpFrames.Timing(2000, 300, 150))) {
            pair.send(data(0, "a")); check(pair.receive().type == LocalTcpFrames.ACK, "unfinished message ACK");
            check("TCP_MESSAGE_TIMEOUT".equals(pair.awaitClosed()), "unfinished message deadline");
        }
    }
    private static void idle() throws Exception {
        try (Pair pair = new Pair(new LocalTcpFrames.Timing(150, 500, 500))) {
            check("TCP_IDLE_TIMEOUT".equals(pair.awaitClosed()) && pair.payloads.isEmpty(), "idle clean close");
        }
    }
    private static int freeUDPPort() throws IOException { try (DatagramSocket socket = new DatagramSocket(0)) { return socket.getLocalPort(); } }
    private static int freeTCPPort() throws IOException { try (ServerSocket socket = new ServerSocket(0)) { return socket.getLocalPort(); } }
    private static final class Events implements LocalHeadUnitLink.Listener {
        final BlockingQueue<LocalHeadUnitLink.SnapshotRequest> requests = new LinkedBlockingQueue<LocalHeadUnitLink.SnapshotRequest>();
        final BlockingQueue<LocalHeadUnitLink.Status> states = new LinkedBlockingQueue<LocalHeadUnitLink.Status>();
        @Override public void onSnapshotRequested(LocalHeadUnitLink.SnapshotRequest request) { requests.add(request); }
        @Override public void onStatus(LocalHeadUnitLink.Status state) {
            check(!state.code.contains("127.") && !state.code.contains("VEHICLE"), "redacted statuses"); states.add(state);
        }
    }
    private static void datagram(DatagramSocket socket, int port, byte[] bytes) throws IOException {
        socket.send(new DatagramPacket(bytes, bytes.length, InetAddress.getByName("127.0.0.1"), port));
    }
    private static void udp() throws Exception {
        int tcpPort = freeTCPPort(), carPort = freeUDPPort(); Events events = new Events();
        try (DatagramSocket phone = new DatagramSocket(0); DatagramSocket impostor = new DatagramSocket(new InetSocketAddress("127.0.0.2", 0));
             LocalHeadUnitLink link = new LocalHeadUnitLink(new LocalHeadUnitLink.Config("CAR-A", "localhost:" + tcpPort,
                     tcpPort, phone.getLocalPort(), carPort, new LocalTcpFrames.Timing()), events)) {
            phone.setSoTimeout(2000); link.start();
            byte[] exact = "CAR-A联动=车辆状态".getBytes(StandardCharsets.UTF_8);
            datagram(phone, carPort, "CAR-B联动=车辆状态".getBytes(StandardCharsets.UTF_8));
            datagram(phone, carPort, "CAR-A联动=车辆状态 ".getBytes(StandardCharsets.UTF_8));
            datagram(impostor, carPort, exact);
            check(events.requests.poll(200, TimeUnit.MILLISECONDS) == null, "wrong car/suffix/source ignored");
            datagram(phone, carPort, exact);
            LocalHeadUnitLink.SnapshotRequest request = events.requests.poll(2, TimeUnit.SECONDS);
            check(request != null && request.channel == LocalHeadUnitLink.Channel.UDP && request.sourcePeer.equals("127.0.0.1:" + phone.getLocalPort()), "actual UDP peer context");
            byte[] snapshot = "{\"schema\":\"vehiclebridge/1\",\"vehicleId\":\"CAR-A\"}".getBytes(StandardCharsets.UTF_8);
            LocalHeadUnitLink.SendResult receipt = link.reply(request, snapshot, LocalHeadUnitLink.Channel.UDP);
            check(receipt.delivery == LocalHeadUnitLink.Delivery.UDP_SUBMITTED, "UDP transport submission only");
            DatagramPacket response = new DatagramPacket(new byte[60001], 60001); phone.receive(response);
            check(response.getPort() == carPort && Arrays.equals(snapshot, Arrays.copyOf(response.getData(), response.getLength())), "exact destination and bytes");
            expectSendFailure(link, new byte[60001], "LOCAL_UDP_MESSAGE_LIMIT");
            expectSendFailure(link, new byte[] {(byte) 0xc3, 0x28}, "LOCAL_INVALID_UTF8");
            byte[] sixty = new byte[60000]; Arrays.fill(sixty, (byte) 'x'); link.sendSnapshot(sixty, LocalHeadUnitLink.Channel.UDP);
            response.setLength(60001); phone.receive(response); check(response.getLength() == 60000, "UDP exact upper bound");
            datagram(phone, carPort, new byte[60001]); check(events.requests.poll(150, TimeUnit.MILLISECONDS) == null, "oversized query not dispatched");
            link.onBackground(); check(!link.isRunning() && !link.isCurrent(request), "background stopped old context");
            try { link.reply(request, snapshot, LocalHeadUnitLink.Channel.UDP); throw new AssertionError("stale reply admitted"); }
            catch (IOException expected) { check("LOCAL_STALE_RUN".equals(expected.getMessage()), "stale context code"); }
            try (DatagramSocket rebound = new DatagramSocket(carPort)) { check(rebound.isBound(), "UDP port released"); }
        }
    }
    private static void expectSendFailure(LocalHeadUnitLink link, byte[] data, String code) throws Exception {
        try { link.sendSnapshot(data, LocalHeadUnitLink.Channel.UDP); throw new AssertionError("bad UDP admitted"); }
        catch (IOException expected) { check(code.equals(expected.getMessage()), "explicit UDP code " + expected.getMessage()); }
    }
    private static void headUnitTCP() throws Exception {
        Events events = new Events();
        try (ServerSocket phone = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")); DatagramSocket phoneUDP = new DatagramSocket(0);
             LocalHeadUnitLink link = new LocalHeadUnitLink(new LocalHeadUnitLink.Config("CAR-A", "127.0.0.1",
                     phone.getLocalPort(), phoneUDP.getLocalPort(), freeUDPPort(), new LocalTcpFrames.Timing()), events)) {
            link.start();
            try (Socket accepted = phone.accept()) {
                accepted.setSoTimeout(3000); OutputStream out = accepted.getOutputStream();
                out.write(join(data(0, "CAR-A联动=车辆状态"), LocalTcpFrames.control(1, LocalTcpFrames.END))); out.flush();
                check(readFrame(accepted.getInputStream()).type == LocalTcpFrames.ACK, "TCP query chunk ACK");
                LocalHeadUnitLink.SnapshotRequest request = events.requests.poll(2, TimeUnit.SECONDS);
                check(request != null && request.channel == LocalHeadUnitLink.Channel.TCP, "TCP matching read-only request");
                byte[] payload = "{\"vehicleId\":\"CAR-A\"}".getBytes(StandardCharsets.UTF_8);
                AtomicReference<Exception> failure = new AtomicReference<Exception>();
                AtomicReference<LocalHeadUnitLink.SendResult> receipt = new AtomicReference<LocalHeadUnitLink.SendResult>();
                Thread sender = new Thread(() -> { try { receipt.set(link.reply(request, payload, LocalHeadUnitLink.Channel.TCP)); } catch (Exception error) { failure.set(error); } }, "test-snapshot-reply");
                sender.start();
                LocalTcpFrames.Frame state = readFrame(accepted.getInputStream()); check(Arrays.equals(payload, state.payload()), "snapshot TCP bytes");
                out.write(LocalTcpFrames.control(state.sequence, LocalTcpFrames.ACK)); out.flush();
                check(readFrame(accepted.getInputStream()).type == LocalTcpFrames.END, "snapshot END"); sender.join(3000);
                check(!sender.isAlive() && failure.get() == null && receipt.get().acknowledgedChunks == 1, "snapshot transport receipt");
            }
        }
    }
    private static void restart() throws Exception {
        int carPort = freeUDPPort(); Events events = new Events();
        try (DatagramSocket phone = new DatagramSocket(0); LocalHeadUnitLink link = new LocalHeadUnitLink(new LocalHeadUnitLink.Config("CAR-A", "127.0.0.1",
                freeTCPPort(), phone.getLocalPort(), carPort, new LocalTcpFrames.Timing()), events)) {
            for (int iteration = 0; iteration < 3; iteration++) { link.start(); link.stop(); }
            try (DatagramSocket rebound = new DatagramSocket(carPort)) { check(rebound.isBound(), "repeat lifecycle releases socket"); }
        }
        long limit = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
        while (System.nanoTime() < limit) {
            int alive = localThreadCount(); if (alive == 0) return;
            CountDownLatch yield = new CountDownLatch(1); yield.await(20, TimeUnit.MILLISECONDS);
        }
        check(localThreadCount() == 0, "all module reader/watchdog threads stopped");
    }
    private static int localThreadCount() {
        int result = 0;
        for (Thread thread : Thread.getAllStackTraces().keySet()) if (thread.isAlive() && thread.getName().startsWith("VehicleBridge-local-")) result++;
        return result;
    }
}
