package com.vehiclebridge.diagnostics.ble;

/** JVM-only edge-case tests for the production transaction guard. */
public final class ControlTransactionGuardTest {
    private static int checks;
    public static void main(String[] args) {
        ControlTransactionGuard guard = new ControlTransactionGuard(false);
        check(guard.canBegin(), "fresh session ready");
        guard.begin(5, 42, 1000);
        check(guard.state() == ControlTransactionGuard.State.WAITING, "registered waiting");
        check(!guard.receiveReply(5, 1, 1001), "reply before platform submission ignored");
        guard.markPossiblySent();
        check(!guard.markWriteSucceeded(1000), "successful response write alone is not a car ACK");
        check(!guard.receiveReply(7, 1, 1001), "opposite echo ignored");
        check(!guard.receiveReply(5, 256, 1001), "invalid result ignored");
        check(guard.receiveReply(5, 1, 8999), "positive reply just before timeout");
        check(guard.reportsPositiveAck(), "positive acknowledgement only");
        check(guard.counter() == 42 && guard.command() == 5, "transaction metadata preserved");
        check(!guard.canBegin(), "session consumed after acknowledgement");
        check(!guard.receiveReply(5, 1, 9000), "duplicate reply ignored");
        guard.interrupted();
        check(guard.state() == ControlTransactionGuard.State.ACKNOWLEDGED, "disconnect after ACK does not invent unknown");
        expect(() -> guard.begin(7, 43, 2000), "second command blocked in same session");

        ControlTransactionGuard boundary = pending(7, 65535, 100);
        check(!boundary.receiveReply(7, 1, 8100), "deadline boundary not success");
        check(boundary.state() == ControlTransactionGuard.State.UNKNOWN, "deadline reply creates unknown");
        check(!boundary.canBegin(), "unknown blocks next action");
        check(!boundary.receiveReply(7, 1, 8101), "late ACK does not auto-recover unknown");
        expect(() -> boundary.begin(5, 0, 9000), "unknown cannot silently restart");

        ControlTransactionGuard timeout = pending(5, 0, 10);
        check(!timeout.timeout(8009), "deadline not reached");
        check(timeout.timeout(8010), "exact timeout");
        check(!timeout.timeout(8011), "timeout idempotent");
        check(!timeout.reportsPositiveAck(), "timeout not positive");

        ControlTransactionGuard disconnected = pending(7, 10, 30);
        disconnected.interrupted();
        check(disconnected.state() == ControlTransactionGuard.State.UNKNOWN, "disconnect during send unknown");
        check(!disconnected.receiveReply(7, 1, 31), "stale disconnected reply ignored");
        ControlTransactionGuard restored = new ControlTransactionGuard(true);
        check(restored.state() == ControlTransactionGuard.State.UNKNOWN, "persisted pending recovers fail-closed");
        check(!restored.canBegin(), "process restart pending blocks command");

        ControlTransactionGuard notQueued = submitted(7, 1, 0);
        notQueued.notSubmitted();
        check(notQueued.state() == ControlTransactionGuard.State.ACKNOWLEDGED, "sync not-queued outcome closes session");
        check(!notQueued.canBegin(), "sync not-queued still consumes session");
        check(!notQueued.reportsPositiveAck(), "not-queued not a car ACK");
        check(!notQueued.receiveReply(7, 1, 1), "not-queued stale reply ignored");

        ControlTransactionGuard negative = pending(5, 65534, 300);
        check(negative.receiveReply(5, 96, 301), "matching negative ACK recorded");
        check(negative.state() == ControlTransactionGuard.State.UNKNOWN, "negative ACK retains unknown lockout");
        check(!negative.reportsPositiveAck(), "negative ACK not success");
        check(negative.result() == 96, "negative result retained");
        check(!negative.canBegin(), "negative consumes session, no auto retry");

        ControlTransactionGuard reversedClock = pending(7, 2, 100);
        check(!reversedClock.receiveReply(7, 1, 99), "clock reversal fails closed");
        check(reversedClock.state() == ControlTransactionGuard.State.UNKNOWN, "clock reversal unknown");
        for (int code : new int[] {-1, 0, 6, 8, 255}) {
            expect(() -> new ControlTransactionGuard(false).begin(code, 0, 0), "reject unsupported command");
        }
        expect(() -> new ControlTransactionGuard(false).begin(5, -1, 0), "reject negative counter");
        expect(() -> new ControlTransactionGuard(false).begin(5, 65536, 0), "reject counter wrap");
        expect(() -> new ControlTransactionGuard(false).begin(5, 0, -1), "reject negative time");
        expect(() -> new ControlTransactionGuard(false).begin(5, 0, Long.MAX_VALUE), "reject deadline overflow");
        expect(() -> new ControlTransactionGuard(false).markPossiblySent(), "submission requires registration");
        expect(() -> new ControlTransactionGuard(false).notSubmitted(), "no pending not-queued outcome");
        check(restored.result() == -1 && restored.counter() == -1, "persisted unknown does not invent result or counter");
        ControlTransactionGuard nextSession = new ControlTransactionGuard(false);
        check(!nextSession.receiveReply(7, 1, 1000), "old reply cannot arm a new session");
        nextSession.begin(5, 11, 1000);
        check(!nextSession.receiveReply(7, 1, 1001), "new session ignores prior command echo before submission");
        nextSession.markPossiblySent();
        nextSession.markWriteSucceeded(1001);
        check(!nextSession.receiveReply(7, 1, 1002), "new session ignores different old command echo after submission");
        check(nextSession.receiveReply(5, 0, 1003), "matching zero result recorded in current session");
        check(nextSession.state() == ControlTransactionGuard.State.UNKNOWN && !nextSession.reportsPositiveAck(), "zero result remains unknown");
        ControlTransactionGuard largestTime = pending(5, 65535, Long.MAX_VALUE - 8000);
        check(largestTime.deadline() == Long.MAX_VALUE, "largest legal timestamp deadline exact");
        check(largestTime.receiveReply(5, 1, Long.MAX_VALUE - 1), "largest timestamp just before deadline accepted");
        ControlTransactionGuard clockTimeout = pending(7, 0, 100);
        check(clockTimeout.timeout(99), "timeout on clock reversal fails closed");
        expect(() -> clockTimeout.notSubmitted(), "unknown cannot be cleared by late not-queued report");
        deferredReplyCases();
        System.out.println("PASS " + checks + " transaction assertions");
    }
    private static void deferredReplyCases() {
        ControlTransactionGuard early = submitted(5, 42, 1000);
        check(!early.receiveReply(5, 1, 1010), "ACK before response-write callback is deferred");
        check(early.state() == ControlTransactionGuard.State.WAITING && early.result() == -1,
                "deferred ACK neither concludes nor exposes success");
        check(!early.reportsPositiveAck(), "early ACK is not positive before write callback");
        check(early.markWriteSucceeded(1020), "write success concludes matching deferred ACK");
        check(early.reportsPositiveAck() && early.counter() == 42 && early.command() == 5,
                "deferred result remains bound to original command and counter");
        check(!early.markWriteSucceeded(1021), "duplicate write callback does not conclude twice");

        ControlTransactionGuard wrong = submitted(7, 9, 2000);
        check(!wrong.receiveReply(5, 1, 2001), "wrong command is not deferred");
        check(!wrong.receiveReply(7, -1, 2001) && !wrong.receiveReply(7, 256, 2001), "invalid bytes are not deferred");
        check(!wrong.markWriteSucceeded(2002) && wrong.state() == ControlTransactionGuard.State.WAITING,
                "write success without matching cached ACK continues waiting");
        check(wrong.receiveReply(7, 1, 2003), "later matching ACK concludes after write success");

        ControlTransactionGuard firstNegative = submitted(5, 10, 3000);
        check(!firstNegative.receiveReply(5, 96, 3001), "negative reply is deferred before write result");
        check(!firstNegative.receiveReply(5, 1, 3002), "duplicate reply cannot replace first deferred result");
        check(firstNegative.markWriteSucceeded(3003), "deferred negative concludes after write success");
        check(firstNegative.state() == ControlTransactionGuard.State.UNKNOWN && firstNegative.result() == 96,
                "negative ACK preserves unknown lockout");
        check(!firstNegative.receiveReply(5, 1, 3004) && !firstNegative.reportsPositiveAck(),
                "late positive cannot clear negative lockout");

        ControlTransactionGuard firstPositive = submitted(7, 11, 4000);
        firstPositive.receiveReply(7, 1, 4001);
        firstPositive.receiveReply(7, 0, 4002);
        check(firstPositive.markWriteSucceeded(4003) && firstPositive.reportsPositiveAck(), "first positive deferred reply wins");

        for (String reason : new String[] {"write failure", "disconnect", "background", "explicit pause"}) {
            ControlTransactionGuard interrupted = submitted(5, 12, 5000);
            interrupted.receiveReply(5, 1, 5001);
            interrupted.interrupted();
            check(interrupted.state() == ControlTransactionGuard.State.UNKNOWN, reason + " retains unknown");
            check(!interrupted.markWriteSucceeded(5002), reason + " clears deferred ACK before later callback");
            check(!interrupted.receiveReply(5, 1, 5003) && !interrupted.reportsPositiveAck(), reason + " ignores late notification");
            check(!new ControlTransactionGuard(true).canBegin(), reason + " persisted pending starts unknown");
        }
        ControlTransactionGuard noCallback = submitted(5, 13, 6000);
        noCallback.receiveReply(5, 1, 6001);
        check(!noCallback.timeout(13999), "early cached ACK still waits at deadline minus one");
        check(noCallback.timeout(14000), "cached ACK without write callback times out exactly at 8000 ms");
        check(!noCallback.markWriteSucceeded(13999) && !noCallback.reportsPositiveAck(), "timeout state rejects later processed callback with old timestamp");

        ControlTransactionGuard lastTick = submitted(5, 14, 7000);
        lastTick.receiveReply(5, 1, 14998);
        check(lastTick.markWriteSucceeded(14999) && lastTick.reportsPositiveAck(), "both callbacks before exact deadline accepted");
        ControlTransactionGuard lateWrite = submitted(5, 15, 7000);
        lateWrite.receiveReply(5, 1, 7001);
        check(!lateWrite.markWriteSucceeded(15000) && lateWrite.state() == ControlTransactionGuard.State.UNKNOWN,
                "timely cached ACK plus write callback at deadline is unknown");
        ControlTransactionGuard lateReply = submitted(5, 16, 7000);
        check(!lateReply.receiveReply(5, 1, 15000), "notification at original receive deadline rejected before caching");
        check(!lateReply.markWriteSucceeded(14999), "earlier write timestamp does not revive expired receive");
        ControlTransactionGuard reversedWrite = submitted(5, 17, 7000);
        reversedWrite.receiveReply(5, 1, 7001);
        check(!reversedWrite.markWriteSucceeded(6999) && reversedWrite.state() == ControlTransactionGuard.State.UNKNOWN,
                "write callback clock reversal clears deferred reply");

        ControlTransactionGuard oldSession = submitted(5, 18, 8000);
        oldSession.receiveReply(5, 1, 8001);
        oldSession.interrupted();
        ControlTransactionGuard newSession = submitted(5, 19, 9000);
        check(!newSession.markWriteSucceeded(9001) && newSession.result() == -1,
                "new same-command session does not inherit old deferred reply");
        check(!oldSession.markWriteSucceeded(9002), "old guard cannot finish after new session starts");
        check(newSession.receiveReply(5, 1, 9003) && newSession.counter() == 19,
                "new guard needs its own notification; wire ACK contains no counter");
        ControlTransactionGuard queued = pending(5, 20, 10000);
        expect(queued::notSubmitted, "successful write callback prevents later not-queued claim");
        check(queued.state() == ControlTransactionGuard.State.WAITING, "invalid not-queued claim does not clear pending state");
        ControlTransactionGuard syncFailure = submitted(7, 21, 11000);
        syncFailure.receiveReply(7, 1, 11001);
        syncFailure.notSubmitted();
        check(!syncFailure.markWriteSucceeded(11002) && !syncFailure.reportsPositiveAck(), "synchronous not-queued clears even cached reply");
    }
    private static ControlTransactionGuard submitted(int command, int counter, long now) {
        ControlTransactionGuard result = new ControlTransactionGuard(false);
        result.begin(command, counter, now); result.markPossiblySent(); return result;
    }
    private static ControlTransactionGuard pending(int command, int counter, long now) {
        ControlTransactionGuard result = new ControlTransactionGuard(false);
        result.begin(command, counter, now); result.markPossiblySent(); result.markWriteSucceeded(now); return result;
    }
    private static void check(boolean condition, String name) {
        checks++; if (!condition) throw new AssertionError(name);
    }
    private static void expect(Runnable action, String name) {
        checks++;
        try { action.run(); } catch (IllegalArgumentException | IllegalStateException expected) { return; }
        throw new AssertionError(name);
    }
}
