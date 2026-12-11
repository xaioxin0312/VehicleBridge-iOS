package com.vehiclebridge.diagnostics.ble;

/** One manual control per authenticated connection. No retry or physical-state inference. */
public final class ControlTransactionGuard {
    public static final long ACK_TIMEOUT_MS = 8000L;
    public enum State { READY, WAITING, ACKNOWLEDGED, UNKNOWN }
    private State state;
    private int command = -1;
    private int counter = -1;
    private int result = -1;
    private long startedAt;
    private long deadline;
    private boolean possiblySent;
    private boolean writeSucceeded;
    private int deferredResult = -1;
    private long deferredReceivedAt;

    public ControlTransactionGuard(boolean persistedUnresolved) {
        state = persistedUnresolved ? State.UNKNOWN : State.READY;
    }
    public State state() { return state; }
    public int command() { return command; }
    public int counter() { return counter; }
    public int result() { return result; }
    public long deadline() { return deadline; }
    public boolean canBegin() { return state == State.READY; }
    public void begin(int commandCode, int sequence, long now) {
        if (!canBegin()) throw new IllegalStateException("Control session is closed or busy");
        if ((commandCode != 5 && commandCode != 7) || sequence < 0 || sequence > 65535
                || now < 0 || now > Long.MAX_VALUE - ACK_TIMEOUT_MS) {
            throw new IllegalArgumentException("Invalid control transaction parameters");
        }
        command = commandCode;
        counter = sequence;
        startedAt = now;
        deadline = now + ACK_TIMEOUT_MS;
        state = State.WAITING;
    }
    /** Called after durable registration, immediately before the platform write call. */
    public void markPossiblySent() {
        if (state != State.WAITING) throw new IllegalStateException("No pending transaction");
        possiblySent = true;
    }
    /** Only a synchronous platform return proving the request was not queued permits this. */
    public void notSubmitted() {
        if (state != State.WAITING || writeSucceeded) throw new IllegalStateException("No unsubmitted transaction");
        state = State.ACKNOWLEDGED; // Session stays consumed even though nothing was transmitted.
        possiblySent = false;
        writeSucceeded = false;
        clearDeferred();
    }
    /** A current-session successful response-write callback is required before any ACK concludes. */
    public boolean markWriteSucceeded(long callbackAt) {
        if (state != State.WAITING || !possiblySent || writeSucceeded) return false;
        if (timeout(callbackAt)) return false;
        writeSucceeded = true;
        if (deferredResult < 0) return false;
        int code = deferredResult;
        long receivedAt = deferredReceivedAt;
        clearDeferred();
        return conclude(code, receivedAt);
    }
    /** receivedAt is captured at the BLE callback, before posting onto the main looper. */
    public boolean receiveReply(int echoedCommand, int replyCode, long receivedAt) {
        if (state != State.WAITING || !possiblySent) return false;
        if (timeout(receivedAt)) return false;
        if (echoedCommand != command || replyCode < 0 || replyCode > 255) return false;
        if (!writeSucceeded) {
            // First matching reply for this guard's fixed command/counter wins; never carry it to another guard.
            if (deferredResult < 0) { deferredResult = replyCode; deferredReceivedAt = receivedAt; }
            return false;
        }
        return conclude(replyCode, receivedAt);
    }
    private boolean conclude(int replyCode, long receivedAt) {
        if (state != State.WAITING || !writeSucceeded || timeout(receivedAt)) return false;
        result = replyCode;
        // A negative protocol reply does not establish the actual vehicle state: retain durable pending.
        state = replyCode == 1 ? State.ACKNOWLEDGED : State.UNKNOWN;
        clearDeferred();
        return true;
    }
    public boolean timeout(long now) {
        if (state == State.WAITING && (now < startedAt || now >= deadline)) {
            state = State.UNKNOWN;
            clearDeferred();
            return true;
        }
        return false;
    }
    public void interrupted() {
        if (state == State.WAITING) state = State.UNKNOWN;
        clearDeferred();
    }
    private void clearDeferred() { deferredResult = -1; deferredReceivedAt = 0; }
    public boolean reportsPositiveAck() { return state == State.ACKNOWLEDGED && result == 1; }
}
