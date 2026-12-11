package com.vehiclebridge.collector;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;

/** Strict legacy AA55 transport. No Android dependencies; ACK is not a business receipt. */
public final class LocalTcpFrames {
    public static final int HEADER_BYTES = 18;
    public static final int MAX_CHUNK_BYTES = 65000;
    public static final int MAX_MESSAGE_BYTES = 1048576;
    /** Additional allocation bound: normal maximum-size messages need only 17 chunks. */
    public static final int MAX_CHUNKS = 4096;
    public static final int DATA = 0, NACK = 1, ACK = 2, END = 3;
    public static final int ACK_TIMEOUT_MS = 500, MAX_WRITES = 3, REPLY_DELAY_MS = 10;
    private LocalTcpFrames() { }

    public static final class Timing {
        public final int idleMs, frameMs, messageMs;
        public Timing() { this(30000, 3000, 30000); }
        public Timing(int idleMs, int frameMs, int messageMs) {
            if (idleMs < 100 || idleMs > 120000 || frameMs < 100 || frameMs > 120000
                    || messageMs < 100 || messageMs > 120000) throw new IllegalArgumentException("invalid local TCP timing");
            this.idleMs = idleMs; this.frameMs = frameMs; this.messageMs = messageMs;
        }
    }

    public static final class ProtocolException extends IOException {
        private static final long serialVersionUID = 1L;
        public ProtocolException(String code) { super(code); }
    }

    public static final class Frame {
        public final long sequence;
        public final int type;
        public final long checksum;
        private final byte[] bytes;
        private Frame(long sequence, int type, long checksum, byte[] bytes) {
            this.sequence = sequence; this.type = type; this.checksum = checksum; this.bytes = bytes;
        }
        public byte[] payload() { return bytes.clone(); }
        public boolean validCRC() { return checksum == crc16(bytes); }
    }

    public static int crc16(byte[] bytes) {
        int crc = 0xffff;
        for (byte value : bytes) {
            crc ^= value & 255;
            for (int bit = 0; bit < 8; bit++) crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xa001 : crc >>> 1;
        }
        return crc & 0xffff;
    }

    public static byte[] encode(long sequence, int type, byte[] payload) {
        if (sequence < 0 || sequence > 0xffffffffL || type < DATA || type > END || payload == null)
            throw new IllegalArgumentException("invalid local TCP frame");
        if (payload.length < 1 || payload.length > (type == DATA ? MAX_CHUNK_BYTES : 1))
            throw new IllegalArgumentException("invalid local TCP frame length");
        byte[] result = new byte[HEADER_BYTES + payload.length];
        result[0] = (byte) 0xaa; result[1] = 0x55;
        putUInt32(result, 2, sequence); putUInt32(result, 6, type);
        putUInt32(result, 10, payload.length); putUInt32(result, 14, crc16(payload));
        System.arraycopy(payload, 0, result, HEADER_BYTES, payload.length);
        return result;
    }
    public static byte[] control(long sequence, int type) {
        if (type != ACK && type != NACK && type != END) throw new IllegalArgumentException("invalid control type");
        return encode(sequence, type, new byte[] {0});
    }
    private static void putUInt32(byte[] bytes, int offset, long value) {
        for (int i = 3; i >= 0; i--) { bytes[offset + i] = (byte) value; value >>>= 8; }
    }
    private static long uint32(byte[] bytes, int offset) {
        long result = 0;
        for (int i = 0; i < 4; i++) result = (result << 8) | (bytes[offset + i] & 255L);
        return result;
    }

    public interface FrameConsumer { void accept(Frame frame) throws IOException; }

    /** Incremental, bounded decoder: arbitrary splitting/coalescing, no magic resynchronization. */
    public static final class Decoder {
        private final byte[] header = new byte[HEADER_BYTES];
        private int headerCount, bodyCount;
        private byte[] body;
        private long startedNanos;
        public void feed(byte[] input, int offset, int count, FrameConsumer consumer) throws IOException {
            if (input == null || consumer == null || offset < 0 || count < 0 || offset > input.length - count)
                throw new IllegalArgumentException("invalid decoder input");
            // Never hold the decoder lock while the consumer sleeps, writes or calls application code.
            for (Frame frame : decode(input, offset, count)) consumer.accept(frame);
        }
        private synchronized List<Frame> decode(byte[] input, int offset, int count) throws IOException {
            List<Frame> frames = new ArrayList<Frame>();
            int end = offset + count;
            while (offset < end) {
                if (startedNanos == 0) startedNanos = System.nanoTime();
                if (headerCount < HEADER_BYTES) {
                    int take = Math.min(HEADER_BYTES - headerCount, end - offset);
                    System.arraycopy(input, offset, header, headerCount, take); headerCount += take; offset += take;
                    if (headerCount >= 1 && (header[0] & 255) != 0xaa) throw new ProtocolException("TCP_BAD_MAGIC");
                    if (headerCount >= 2 && (header[1] & 255) != 0x55) throw new ProtocolException("TCP_BAD_MAGIC");
                    if (headerCount < HEADER_BYTES) continue;
                    long type = uint32(header, 6), length = uint32(header, 10);
                    if (type > END) throw new ProtocolException("TCP_BAD_TYPE");
                    if (length < 1 || length > (type == DATA ? MAX_CHUNK_BYTES : 1))
                        throw new ProtocolException("TCP_BAD_LENGTH");
                    body = new byte[(int) length];
                }
                int take = Math.min(body.length - bodyCount, end - offset);
                System.arraycopy(input, offset, body, bodyCount, take); bodyCount += take; offset += take;
                if (bodyCount == body.length) {
                    Frame frame = new Frame(uint32(header, 2), (int) uint32(header, 6), uint32(header, 14), body);
                    clear(); frames.add(frame);
                }
            }
            return frames;
        }
        public synchronized void checkDeadline(long nowNanos, int timeoutMs) throws IOException {
            if (startedNanos != 0 && nowNanos - startedNanos >= timeoutMs * 1000000L)
                throw new SocketTimeoutException("TCP_FRAME_TIMEOUT");
        }
        public synchronized void clear() { headerCount = 0; bodyCount = 0; body = null; startedNanos = 0; }
    }

    public static final class ReceiveResult {
        public final int replyType;
        public final long sequence;
        public final String abortCode;
        private final byte[] message;
        private ReceiveResult(int replyType, long sequence, String abortCode, byte[] message) {
            this.replyType = replyType; this.sequence = sequence; this.abortCode = abortCode; this.message = message;
        }
        public byte[] message() { return message == null ? null : message.clone(); }
    }

    /** Confined by synchronization so the independent watchdog can expire an unfinished message. */
    public static final class Receiver {
        private final List<byte[]> chunks = new ArrayList<byte[]>();
        private int total;
        private long startedNanos;
        public synchronized ReceiveResult accept(Frame frame) throws IOException {
            if (frame.type != DATA && frame.type != END) throw new ProtocolException("TCP_UNEXPECTED_CONTROL");
            if (frame.type == END) {
                if (!validControl(frame) || frame.sequence != 1 || chunks.isEmpty()) return abort(frame.sequence, "TCP_BAD_END");
                byte[] joined = new byte[total]; int at = 0;
                for (byte[] chunk : chunks) { System.arraycopy(chunk, 0, joined, at, chunk.length); at += chunk.length; }
                clear(); return new ReceiveResult(-1, frame.sequence, null, joined);
            }
            // Bad CRC is recoverable by a retransmission; do not poison or reset accepted chunks.
            if (!frame.validCRC()) return new ReceiveResult(NACK, frame.sequence, null, null);
            if (frame.sequence < chunks.size()) {
                if (Arrays.equals(chunks.get((int) frame.sequence), frame.bytes))
                    return new ReceiveResult(ACK, frame.sequence, null, null);
                return abort(frame.sequence, "TCP_CONFLICTING_DUPLICATE");
            }
            if (frame.sequence != chunks.size()) return abort(frame.sequence, "TCP_SEQUENCE_GAP");
            if (chunks.size() >= MAX_CHUNKS || total > MAX_MESSAGE_BYTES - frame.bytes.length)
                return abort(frame.sequence, "TCP_MESSAGE_LIMIT");
            if (chunks.isEmpty()) startedNanos = System.nanoTime();
            chunks.add(frame.bytes.clone()); total += frame.bytes.length;
            return new ReceiveResult(ACK, frame.sequence, null, null);
        }
        private ReceiveResult abort(long seq, String code) { clear(); return new ReceiveResult(NACK, seq, code, null); }
        public synchronized void checkDeadline(long nowNanos, int timeoutMs) throws IOException {
            if (startedNanos != 0 && nowNanos - startedNanos >= timeoutMs * 1000000L) {
                clear(); throw new SocketTimeoutException("TCP_MESSAGE_TIMEOUT");
            }
        }
        public synchronized void clear() { chunks.clear(); total = 0; startedNanos = 0; }
    }

    private static boolean validControl(Frame frame) {
        return frame.bytes.length == 1 && frame.bytes[0] == 0 && frame.validCRC();
    }

    public interface Listener {
        /** Runs on the reader. Dispatch sampling/publishing elsewhere; never block this callback. */
        void onPayload(byte[] payload);
        /** Fixed code only; no payload, address, hostname or underlying exception text. */
        void onClosed(String code);
    }
    public static final class SendReceipt {
        public final int acknowledgedChunks;
        public final int bytes;
        /** END was written; the legacy protocol has no END ACK or application receipt. */
        public final boolean endWritten;
        private SendReceipt(int chunks, int bytes) { acknowledgedChunks = chunks; this.bytes = bytes; endWritten = true; }
    }
    private static final class Pending {
        final long sequence;
        final CountDownLatch done = new CountDownLatch(1);
        volatile String error;
        volatile boolean acknowledged;
        Pending(long sequence) { this.sequence = sequence; }
        void fail(String code) { error = code; done.countDown(); }
    }

    /** One reader, one watchdog, at most one outbound message. close() unblocks all waiters. */
    public static final class Session implements Closeable {
        private final Socket socket;
        private final InputStream input;
        private final OutputStream output;
        private final Listener listener;
        private final Timing timing;
        private final Object stateLock = new Object(), writeLock = new Object();
        private final ReentrantLock transferLock = new ReentrantLock();
        private final Decoder decoder = new Decoder();
        private final Receiver receiver = new Receiver();
        private final ScheduledExecutorService watchdog;
        private final Thread reader;
        private volatile boolean closed;
        private volatile long lastReadNanos = System.nanoTime(), writeDeadlineNanos;
        private Pending pending;
        private String closeCode = "TCP_CLOSED";

        public Session(Socket socket, Listener listener) throws IOException { this(socket, listener, new Timing()); }
        public Session(Socket socket, Listener listener, Timing timing) throws IOException {
            if (socket == null || listener == null || timing == null) throw new IllegalArgumentException("missing local TCP dependency");
            this.socket = socket; this.listener = listener; this.timing = timing;
            try {
                socket.setTcpNoDelay(true); socket.setSoTimeout(100);
                input = socket.getInputStream(); output = socket.getOutputStream();
            } catch (IOException error) { closeSocket(socket); throw new IOException("TCP_SETUP_FAILED"); }
            watchdog = Executors.newSingleThreadScheduledExecutor(daemonFactory("VehicleBridge-local-TCP-watchdog"));
            reader = daemonFactory("VehicleBridge-local-TCP-reader").newThread(this::readLoop);
        }
        /** Separate activation lets the owner publish the session before callbacks can execute. */
        public void start() throws IOException {
            synchronized (stateLock) {
                if (closed || reader.getState() != Thread.State.NEW) throw new IOException("TCP_SESSION_ALREADY_USED");
                watchdog.scheduleAtFixedRate(this::checkDeadlines, 25, 25, TimeUnit.MILLISECONDS); reader.start();
            }
        }
        public boolean isOpen() { return !closed; }
        public SendReceipt send(byte[] payload) throws IOException {
            if (Thread.currentThread() == reader) throw new IOException("TCP_DISPATCH_SEND_TO_WORKER");
            if (payload == null || payload.length == 0 || payload.length > MAX_MESSAGE_BYTES) throw new IOException("TCP_MESSAGE_LIMIT");
            if (!transferLock.tryLock()) throw new IOException("TCP_TRANSFER_BUSY");
            try {
                byte[] message = payload.clone(); int seq = 0;
                for (int offset = 0; offset < message.length; offset += MAX_CHUNK_BYTES, seq++) {
                    byte[] chunk = Arrays.copyOfRange(message, offset, Math.min(message.length, offset + MAX_CHUNK_BYTES));
                    Pending wait = new Pending(seq);
                    synchronized (stateLock) { requireOpen(); pending = wait; }
                    byte[] frame = encode(seq, DATA, chunk);
                    boolean accepted = false;
                    for (int attempt = 0; attempt < MAX_WRITES; attempt++) {
                        if (!wait.acknowledged && wait.error == null) writeFrame(frame);
                        try { wait.done.await(ACK_TIMEOUT_MS, TimeUnit.MILLISECONDS); }
                        catch (InterruptedException error) {
                            Thread.currentThread().interrupt(); throw new IOException("TCP_SEND_INTERRUPTED");
                        }
                        if (wait.error != null) throw new IOException(wait.error);
                        if (wait.acknowledged) { accepted = true; break; }
                    }
                    if (!accepted) throw new SocketTimeoutException("TCP_ACK_TIMEOUT");
                    synchronized (stateLock) { requireOpen(); if (pending == wait) pending = null; }
                }
                writeFrame(control(1, END));
                synchronized (stateLock) { requireOpen(); }
                return new SendReceipt(seq, message.length);
            } catch (IOException error) { terminate(code(error)); throw error; }
            finally { transferLock.unlock(); }
        }
        private void requireOpen() throws IOException { if (closed) throw new IOException(closeCode); }
        private void writeFrame(byte[] bytes) throws IOException {
            synchronized (writeLock) {
                synchronized (stateLock) { requireOpen(); writeDeadlineNanos = System.nanoTime() + ACK_TIMEOUT_MS * 1000000L; }
                try { output.write(bytes); output.flush(); }
                catch (IOException error) { throw new IOException("TCP_WRITE_FAILED"); }
                finally { writeDeadlineNanos = 0; }
            }
        }
        private void readLoop() {
            byte[] buffer = new byte[8192];
            try {
                while (!closed) {
                    int count;
                    try { count = input.read(buffer); }
                    catch (SocketTimeoutException idle) { continue; }
                    if (count < 0) throw new IOException("TCP_DISCONNECTED");
                    if (count == 0) continue;
                    lastReadNanos = System.nanoTime(); decoder.feed(buffer, 0, count, this::receive);
                }
            } catch (IOException error) { terminate(code(error)); }
            catch (RuntimeException error) { terminate("TCP_CALLBACK_FAILED"); }
        }
        private void receive(Frame frame) throws IOException {
            if (frame.type == ACK || frame.type == NACK) {
                if (!validControl(frame)) throw new ProtocolException("TCP_BAD_CONTROL");
                synchronized (stateLock) {
                    requireOpen();
                    if (pending != null && pending.sequence == frame.sequence && pending.done.getCount() != 0) {
                        if (frame.type == ACK) { pending.acknowledged = true; pending.done.countDown(); }
                        else pending.fail("TCP_NACK");
                    }
                }
                return;
            }
            ReceiveResult result = receiver.accept(frame);
            if (result.replyType != -1) {
                try { Thread.sleep(REPLY_DELAY_MS); }
                catch (InterruptedException error) { Thread.currentThread().interrupt(); throw new IOException("TCP_STOPPED"); }
                writeFrame(control(result.sequence, result.replyType));
            }
            if (result.abortCode != null) throw new ProtocolException(result.abortCode);
            if (result.message != null) {
                synchronized (stateLock) { requireOpen(); }
                listener.onPayload(result.message.clone());
            }
        }
        private void checkDeadlines() {
            if (closed) return;
            try {
                long now = System.nanoTime();
                if (writeDeadlineNanos != 0 && now >= writeDeadlineNanos) throw new SocketTimeoutException("TCP_WRITE_TIMEOUT");
                decoder.checkDeadline(now, timing.frameMs); receiver.checkDeadline(now, timing.messageMs);
                if (now - lastReadNanos >= timing.idleMs * 1000000L) throw new SocketTimeoutException("TCP_IDLE_TIMEOUT");
            } catch (IOException error) { terminate(code(error)); }
        }
        private void terminate(String reason) {
            synchronized (stateLock) {
                if (closed) return;
                closed = true; closeCode = reason;
                if (pending != null) { pending.fail(reason); pending = null; }
            }
            // Closing does not acquire writeLock: it must break a stalled socket write.
            closeSocket(socket); watchdog.shutdownNow(); reader.interrupt();
            decoder.clear(); receiver.clear();
            try { listener.onClosed(reason); } catch (RuntimeException ignored) { /* Callback cannot keep sockets alive. */ }
        }
        @Override public void close() {
            terminate("TCP_STOPPED");
            if (Thread.currentThread() != reader) {
                try { reader.join(1000); } catch (InterruptedException error) { Thread.currentThread().interrupt(); }
            }
        }
    }
    static ThreadFactory daemonFactory(final String name) {
        return task -> { Thread thread = new Thread(task, name); thread.setDaemon(true); return thread; };
    }
    private static void closeSocket(Socket socket) { try { socket.close(); } catch (IOException ignored) { } }
    private static String code(IOException error) {
        // Only messages emitted by this implementation leave the session; never propagate OS endpoint text.
        String message = error.getMessage();
        return message != null && message.matches("TCP_[A-Z_]+") ? message : "TCP_IO_FAILED";
    }
}
