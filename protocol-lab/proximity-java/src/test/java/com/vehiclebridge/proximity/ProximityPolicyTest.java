package com.vehiclebridge.proximity;

import com.vehiclebridge.proximity.ProximityPolicy.Ack;
import com.vehiclebridge.proximity.ProximityPolicy.Action;
import com.vehiclebridge.proximity.ProximityPolicy.Candidate;
import com.vehiclebridge.proximity.ProximityPolicy.Closures;
import com.vehiclebridge.proximity.ProximityPolicy.Config;
import com.vehiclebridge.proximity.ProximityPolicy.LockState;
import com.vehiclebridge.proximity.ProximityPolicy.Motion;
import com.vehiclebridge.proximity.ProximityPolicy.Outcome;
import com.vehiclebridge.proximity.ProximityPolicy.OutcomeStatus;
import com.vehiclebridge.proximity.ProximityPolicy.RssiObservation;
import com.vehiclebridge.proximity.ProximityPolicy.SessionStatus;
import com.vehiclebridge.proximity.ProximityPolicy.VehicleObservation;

/** Deterministic offline tests. No sleeps, wall-clock time, BLE or dependencies. */
public final class ProximityPolicyTest {
    private static final String IDENTITY = "2021-song-plus-dmi-fixture";
    private static int tests;
    private static int assertions;

    private ProximityPolicyTest() { }

    public static void main(String[] args) {
        run("defaults and parameter validation", ProximityPolicyTest::configValidation);
        run("observation and API input validation", ProximityPolicyTest::inputValidation);
        run("explicit enable is required", ProximityPolicyTest::disabledByDefault);
        run("enable requires post-enable observations", ProximityPolicyTest::enableFreshStart);
        run("selection and binding must match", ProximityPolicyTest::identityGates);
        run("connection and authentication are required", ProximityPolicyTest::sessionGates);
        run("near threshold and dwell boundary emit once", ProximityPolicyTest::nearBoundary);
        run("far threshold and dwell boundary emit once", ProximityPolicyTest::farBoundary);
        run("dead band emits neither action", ProximityPolicyTest::deadBand);
        run("EMA rejects an isolated RSSI spike", ProximityPolicyTest::emaSpike);
        run("near jitter clears dwell between polls", ProximityPolicyTest::nearJitter);
        run("far jitter clears dwell between polls", ProximityPolicyTest::farJitter);
        run("RSSI freshness boundary is inclusive", ProximityPolicyTest::rssiFreshness);
        run("expired RSSI restarts EMA and dwell", ProximityPolicyTest::rssiExpiry);
        run("expired actual lock state clears dwell", ProximityPolicyTest::vehicleExpiry);
        run("expired session heartbeat requires renewed evidence", ProximityPolicyTest::sessionExpiry);
        run("future observations reset dwell without adoption", ProximityPolicyTest::futureObservations);
        run("out-of-order and duplicate RSSI are ignored", ProximityPolicyTest::rssiOrdering);
        run("out-of-order and duplicate state are ignored", ProximityPolicyTest::stateOrdering);
        run("unknown actual lock state waits", ProximityPolicyTest::unknownLock);
        run("lock requires known stationary vehicle", ProximityPolicyTest::motionGate);
        run("lock requires aggregate doors and covers closed", ProximityPolicyTest::closuresGate);
        run("moving or open observation interrupts dwell", ProximityPolicyTest::unsafeInterruptsDwell);
        run("unlock has no stationary or closure prerequisite", ProximityPolicyTest::unlockGate);
        run("pause and resume discard accumulated dwell", ProximityPolicyTest::pauseResume);
        run("disable and enable discard accumulated dwell", ProximityPolicyTest::disableEnable);
        run("stopping preserves outstanding timeout barrier", ProximityPolicyTest::stopWithPending);
        run("disconnect is never treated as a lock trigger", ProximityPolicyTest::disconnect);
        run("reconnect restarts dwell and rejects old epoch", ProximityPolicyTest::reconnect);
        run("disconnected session ID stays retired", ProximityPolicyTest::retiredSession);
        run("identity change requires a new session ID", ProximityPolicyTest::identityChange);
        run("authentication loss requires fresh evidence", ProximityPolicyTest::authenticationLoss);
        run("backwards clock clears dwell and preserves high watermark", ProximityPolicyTest::clockRegression);
        run("stop still applies on clock regression", ProximityPolicyTest::stopOnRegression);
        run("ACK alone keeps pending", ProximityPolicyTest::ackAlone);
        run("actual state alone keeps pending", ProximityPolicyTest::stateAlone);
        run("ACK before post-command state completes", ProximityPolicyTest::ackThenState);
        run("post-command state before ACK completes", ProximityPolicyTest::stateThenAck);
        run("state needs command ID and strictly later time", ProximityPolicyTest::stateCorrelation);
        run("wrong IDs and future ACK cannot confirm", ProximityPolicyTest::wrongAck);
        run("failed ACK waits until timeout", ProximityPolicyTest::failedAck);
        run("duplicates cannot release a newer command", ProximityPolicyTest::duplicateCompletion);
        run("timeout requires explicit recovery and a new full dwell", ProximityPolicyTest::timeout);
        run("exact-timeout and late confirmations are ignored", ProximityPolicyTest::lateConfirmation);
        run("expired state before ACK cannot complete", ProximityPolicyTest::expiredConfirmation);
        run("newer conflicting state blocks completion", ProximityPolicyTest::conflictingConfirmation);
        run("reconnect cannot confirm old pending command", ProximityPolicyTest::pendingReconnect);
        run("cooldown ends before a new full dwell starts", ProximityPolicyTest::cooldown);
        run("large monotonic timestamps avoid deadline overflow", ProximityPolicyTest::largeTime);
        run("default thresholds require fresh continuous observations", ProximityPolicyTest::defaultContinuous);
        run("one default far sample cannot survive the full dwell", ProximityPolicyTest::defaultSingleFar);
        run("immutable outcomes distinguish confirmation and timeout", ProximityPolicyTest::outcomesDistinct);
        run("timeout latch requires explicit recovery and new evidence", ProximityPolicyTest::timeoutRecovery);
        run("normal controls and reconnect do not clear timeout latch", ProximityPolicyTest::timeoutControls);
        run("clock regression discards an outstanding ACK", ProximityPolicyTest::pendingClockRegression);
        run("session replay neither retires nor refreshes current session", ProximityPolicyTest::sessionOrdering);
        System.out.println("PASS tests=" + tests + " assertions=" + assertions);
    }

    private static void configValidation() {
        Config defaults = Config.defaults();
        check(defaults.nearDbm == -70.0 && defaults.farDbm == -82.0, "default thresholds");
        check(defaults.nearDwellMillis == 1000L && defaults.farDwellMillis == 5000L,
                "default dwells");
        check(defaults.cooldownMillis == 15000L, "default cooldown");
        bad(() -> config(Double.NaN, -82, 0.25, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, Double.NEGATIVE_INFINITY, 0.25, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-82, -70, 0.25, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -70, 0.25, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(1, -82, 0.25, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -128, 0.25, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -82, 0, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -82, 1.1, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -82, Double.NaN, 1, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -82, 1, 0, 1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -82, 1, 1, -1, 0, 1, 1, 1, 1));
        bad(() -> config(-70, -82, 1, 1, 1, -1, 1, 1, 1, 1));
        bad(() -> config(-70, -82, 1, 1, 1, 0, 0, 1, 1, 1));
        bad(() -> config(-70, -82, 1, 1, 1, 0, 1, 0, 1, 1));
        bad(() -> config(-70, -82, 1, 1, 1, 0, 1, 1, 0, 1));
        bad(() -> config(-70, -82, 1, 1, 1, 0, 1, 1, 1, 0));
        check(config(-70, -82, 1, 1, 1, 0, 1, 1, 1, 1).cooldownMillis == 0L,
                "zero cooldown explicitly supported");
    }

    private static void inputValidation() {
        bad(() -> new ProximityPolicy(null));
        bad(() -> new RssiObservation(0, 0, -70));
        bad(() -> new RssiObservation(1, -1, -70));
        bad(() -> new RssiObservation(1, 0, -128));
        bad(() -> new RssiObservation(1, 0, 1));
        bad(() -> new SessionStatus(-1, 0, null, null, true, true));
        bad(() -> new Ack(1, 0, 0, true));
        bad(() -> new VehicleObservation(1, 0, -1, LockState.LOCKED,
                Motion.UNKNOWN, Closures.UNKNOWN));
        bad(() -> new VehicleObservation(1, 0, 0, null, Motion.UNKNOWN, Closures.UNKNOWN));
        ProximityPolicy policy = ready(standard());
        bad(() -> policy.poll(-1));
        bad(() -> policy.onAck(null, 0));
        bad(() -> policy.onRssi(null, 0));
        bad(() -> policy.onVehicle(null, 0));
        bad(() -> policy.onSession(null, 0));
    }

    private static void disabledByDefault() {
        ProximityPolicy p = new ProximityPolicy(standard());
        session(p, 1, 0, true, true);
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        none(p.poll(1000));
        check(p.pendingCommandId() == 0, "disabled never reserves a command");
    }

    private static void enableFreshStart() {
        ProximityPolicy p = new ProximityPolicy(standard());
        session(p, 1, 0, true, true);
        feed(p, 1, 0, -60, LockState.LOCKED);
        p.setEnabled(true, 500);
        none(p.poll(1500));
        // A still-fresh delayed packet predating enable is not new evidence.
        rssi(p, 1, 400, 1500, -60);
        state(p, 1, 400, 1500, 0, LockState.LOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
        none(p.poll(1500));
        feed(p, 1, 1600, -60, LockState.LOCKED);
        none(p.poll(1600));
        candidate(p.poll(2600), Action.UNLOCK, 1);
    }

    private static void identityGates() {
        String[][] identities = {{null, null}, {"", ""}, {"  ", "  "},
                {IDENTITY, null}, {null, IDENTITY}, {IDENTITY, "another-vehicle"}};
        for (String[] pair : identities) {
            ProximityPolicy p = new ProximityPolicy(standard());
            p.setEnabled(true, 0);
            p.onSession(new SessionStatus(1, 0, pair[0], pair[1], true, true), 0);
            feed(p, 1, 0, -60, LockState.LOCKED);
            none(p.poll(0));
            none(p.poll(1000));
        }
    }

    private static void sessionGates() {
        for (int gate = 0; gate < 2; gate++) {
            ProximityPolicy p = new ProximityPolicy(standard());
            p.setEnabled(true, 0);
            session(p, 1, 0, gate != 0, gate == 0);
            feed(p, 1, 0, -60, LockState.LOCKED);
            none(p.poll(0));
            none(p.poll(1000));
        }
    }

    private static void nearBoundary() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -70, LockState.LOCKED);
        none(p.poll(0));
        none(p.poll(999));
        Candidate c = candidate(p.poll(1000), Action.UNLOCK, 1);
        check(c.issuedAtMillis == 1000 && c.identity.equals(IDENTITY), "candidate context");
        none(p.poll(1000));
        none(p.poll(1001));
        check(p.pendingCommandId() == c.commandId, "emission atomically enters pending");
    }

    private static void farBoundary() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -82, LockState.UNLOCKED);
        none(p.poll(0));
        none(p.poll(4999));
        candidate(p.poll(5000), Action.LOCK, 1);
        none(p.poll(5001));
    }

    private static void deadBand() {
        for (LockState lock : new LockState[] {LockState.LOCKED, LockState.UNLOCKED}) {
            ProximityPolicy p = ready(standard());
            feed(p, 1, 0, -76, lock);
            none(p.poll(0));
            none(p.poll(10000));
        }
    }

    private static void emaSpike() {
        ProximityPolicy p = ready(withAlpha(0.25));
        feed(p, 1, 0, -80, LockState.LOCKED);
        none(p.poll(0));
        rssi(p, 1, 100, 100, -50); // EMA -72.5: a single spike stays outside near.
        none(p.poll(100));
        none(p.poll(1100));
        rssi(p, 1, 1101, 1101, -50); // EMA -66.875: now near, full dwell starts.
        none(p.poll(1101));
        candidate(p.poll(2101), Action.UNLOCK, 1);
    }

    private static void nearJitter() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -69, LockState.LOCKED);
        none(p.poll(0));
        rssi(p, 1, 800, 800, -71); // No poll here: the event must clear dwell itself.
        rssi(p, 1, 900, 900, -69);
        none(p.poll(900));
        none(p.poll(1899));
        candidate(p.poll(1900), Action.UNLOCK, 1);
    }

    private static void farJitter() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -83, LockState.UNLOCKED);
        none(p.poll(0));
        rssi(p, 1, 4900, 4900, -81);
        rssi(p, 1, 5000, 5000, -83);
        none(p.poll(5000));
        none(p.poll(9999));
        candidate(p.poll(10000), Action.LOCK, 1);
    }

    private static void rssiFreshness() {
        ProximityPolicy inclusive = ready(freshness(1000, 100000, 100000));
        feed(inclusive, 1, 0, -60, LockState.LOCKED);
        none(inclusive.poll(0));
        candidate(inclusive.poll(1000), Action.UNLOCK, 1);
        ProximityPolicy expired = ready(freshness(999, 100000, 100000));
        feed(expired, 1, 0, -60, LockState.LOCKED);
        none(expired.poll(0));
        none(expired.poll(1000));
    }

    private static void rssiExpiry() {
        ProximityPolicy p = ready(freshness(1000, 100000, 100000));
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        none(p.poll(1001));
        rssi(p, 1, 1100, 1100, -60);
        none(p.poll(1100));
        none(p.poll(2099));
        candidate(p.poll(2100), Action.UNLOCK, 1);
    }

    private static void vehicleExpiry() {
        ProximityPolicy p = ready(freshness(100000, 999, 100000));
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        none(p.poll(1000));
        state(p, 1, 1100, 1100, 0, LockState.LOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
        none(p.poll(1100));
        state(p, 1, 2000, 2000, 0, LockState.LOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
        candidate(p.poll(2100), Action.UNLOCK, 1);
    }

    private static void sessionExpiry() {
        ProximityPolicy p = ready(freshness(100000, 100000, 999));
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        none(p.poll(1000));
        session(p, 1, 1100, true, true);
        none(p.poll(1100));
        feed(p, 1, 1200, -60, LockState.LOCKED);
        none(p.poll(1200));
        session(p, 1, 2000, true, true);
        candidate(p.poll(2200), Action.UNLOCK, 1);
    }

    private static void futureObservations() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        rssi(p, 1, 501, 500, -100);
        state(p, 1, 501, 500, 0, LockState.UNLOCKED, Motion.MOVING, Closures.SOME_OPEN);
        none(p.poll(500));
        none(p.poll(1000));
        candidate(p.poll(1500), Action.UNLOCK, 1);
    }

    private static void rssiOrdering() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 100, -69, LockState.LOCKED);
        none(p.poll(100));
        rssi(p, 1, 99, 900, -100);
        rssi(p, 1, 100, 900, -100);
        candidate(p.poll(1100), Action.UNLOCK, 1);
    }

    private static void stateOrdering() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 100, -69, LockState.LOCKED);
        none(p.poll(100));
        state(p, 1, 99, 900, 0, LockState.UNKNOWN, Motion.UNKNOWN, Closures.UNKNOWN);
        state(p, 1, 100, 900, 0, LockState.UNLOCKED, Motion.MOVING, Closures.SOME_OPEN);
        candidate(p.poll(1100), Action.UNLOCK, 1);
    }

    private static void unknownLock() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.UNKNOWN);
        none(p.poll(0));
        none(p.poll(2000));
        state(p, 1, 2100, 2100, 0, LockState.LOCKED, Motion.UNKNOWN, Closures.UNKNOWN);
        none(p.poll(2100));
        candidate(p.poll(3100), Action.UNLOCK, 1);
    }

    private static void motionGate() {
        for (Motion motion : new Motion[] {Motion.UNKNOWN, Motion.MOVING}) {
            ProximityPolicy p = ready(standard());
            rssi(p, 1, 0, 0, -90);
            state(p, 1, 0, 0, 0, LockState.UNLOCKED, motion, Closures.ALL_CLOSED);
            none(p.poll(0));
            none(p.poll(5000));
            state(p, 1, 5100, 5100, 0, LockState.UNLOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
            none(p.poll(5100));
            candidate(p.poll(10100), Action.LOCK, 1);
        }
    }

    private static void closuresGate() {
        for (Closures closures : new Closures[] {Closures.UNKNOWN, Closures.SOME_OPEN}) {
            ProximityPolicy p = ready(standard());
            rssi(p, 1, 0, 0, -90);
            state(p, 1, 0, 0, 0, LockState.UNLOCKED, Motion.STATIONARY, closures);
            none(p.poll(0));
            none(p.poll(5000));
            state(p, 1, 5100, 5100, 0, LockState.UNLOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
            none(p.poll(5100));
            candidate(p.poll(10100), Action.LOCK, 1);
        }
    }

    private static void unsafeInterruptsDwell() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -90, LockState.UNLOCKED);
        none(p.poll(0));
        state(p, 1, 4900, 4900, 0, LockState.UNLOCKED, Motion.MOVING, Closures.ALL_CLOSED);
        state(p, 1, 5000, 5000, 0, LockState.UNLOCKED, Motion.STATIONARY, Closures.SOME_OPEN);
        state(p, 1, 5100, 5100, 0, LockState.UNLOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
        none(p.poll(5100));
        none(p.poll(10099));
        candidate(p.poll(10100), Action.LOCK, 1);
    }

    private static void unlockGate() {
        ProximityPolicy p = ready(standard());
        rssi(p, 1, 0, 0, -60);
        state(p, 1, 0, 0, 0, LockState.LOCKED, Motion.UNKNOWN, Closures.UNKNOWN);
        none(p.poll(0));
        candidate(p.poll(1000), Action.UNLOCK, 1);
    }

    private static void pauseResume() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        p.setPaused(true, 900);
        none(p.poll(1000));
        p.setPaused(false, 1100);
        none(p.poll(2100));
        feed(p, 1, 2200, -60, LockState.LOCKED);
        none(p.poll(2200));
        none(p.poll(3199));
        candidate(p.poll(3200), Action.UNLOCK, 1);
    }

    private static void disableEnable() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        p.setEnabled(false, 900);
        none(p.poll(1000));
        p.setEnabled(true, 1100);
        none(p.poll(2100));
        feed(p, 1, 2200, -60, LockState.LOCKED);
        none(p.poll(2200));
        candidate(p.poll(3200), Action.UNLOCK, 1);
    }

    private static void stopWithPending() {
        ProximityPolicy p = ready(noCooldown());
        Candidate first = unlock(p);
        p.setPaused(true, 1001);
        p.setEnabled(false, 1001);
        check(p.pendingCommandId() == first.commandId, "already emitted proposal retains barrier");
        p.setEnabled(true, 2000);
        p.setPaused(false, 2000);
        feed(p, 1, 2000, -60, LockState.LOCKED);
        none(p.poll(2000));
        none(p.poll(3000));
        none(p.poll(11000));
        none(p.poll(12000));
        check(p.isTimeoutLatched(), "stop and resume do not suppress timeout latch");
        p.resumeAfterTimeout(12001);
        feed(p, 1, 12001, -60, LockState.LOCKED);
        none(p.poll(12001));
        Candidate second = candidate(p.poll(13001), Action.UNLOCK, 1);
        check(second.commandId > first.commandId, "stopped candidate is not re-emitted");
    }

    private static void disconnect() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -90, LockState.UNLOCKED);
        none(p.poll(0));
        session(p, 1, 4900, false, false);
        none(p.poll(5000));
        none(p.poll(10000));
        check(p.pendingCommandId() == 0, "disconnect does not fabricate LOCK");
    }

    private static void reconnect() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        session(p, 1, 500, false, false);
        session(p, 2, 600, true, true);
        feed(p, 2, 600, -60, LockState.LOCKED);
        none(p.poll(600));
        // Delayed old-session disconnect, RSSI and state must have no effect.
        session(p, 1, 1200, false, false);
        rssi(p, 1, 1200, 1200, -100);
        state(p, 1, 1200, 1200, 0, LockState.UNKNOWN, Motion.UNKNOWN, Closures.UNKNOWN);
        none(p.poll(1599));
        candidate(p.poll(1600), Action.UNLOCK, 2);
    }

    private static void retiredSession() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        session(p, 1, 10, false, false);
        session(p, 1, 20, true, true);
        feed(p, 1, 20, -60, LockState.LOCKED);
        none(p.poll(20));
        none(p.poll(1020));
        session(p, 2, 1100, true, true);
        feed(p, 2, 1100, -60, LockState.LOCKED);
        none(p.poll(1100));
        candidate(p.poll(2100), Action.UNLOCK, 2);
    }

    private static void identityChange() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        p.onSession(new SessionStatus(1, 500, "other", "other", true, true), 500);
        feed(p, 1, 500, -60, LockState.LOCKED);
        none(p.poll(500));
        none(p.poll(1500));
        p.onSession(new SessionStatus(2, 1600, "other", "other", true, true), 1600);
        feed(p, 2, 1600, -60, LockState.LOCKED);
        none(p.poll(1600));
        Candidate c = candidate(p.poll(2600), Action.UNLOCK, 2);
        check(c.identity.equals("other"), "new identity captured in candidate");
    }

    private static void authenticationLoss() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        session(p, 1, 900, true, false);
        none(p.poll(1000));
        session(p, 1, 1100, true, true);
        none(p.poll(2100));
        feed(p, 1, 2200, -60, LockState.LOCKED);
        none(p.poll(2200));
        candidate(p.poll(3200), Action.UNLOCK, 1);
    }

    private static void clockRegression() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 100, -60, LockState.LOCKED);
        none(p.poll(100));
        none(p.poll(900));
        none(p.poll(800));
        feed(p, 1, 850, -60, LockState.LOCKED); // Still below high watermark: ignored.
        none(p.poll(900));
        feed(p, 1, 901, -60, LockState.LOCKED);
        none(p.poll(901));
        none(p.poll(1900));
        candidate(p.poll(1901), Action.UNLOCK, 1);
    }

    private static void stopOnRegression() {
        ProximityPolicy p = ready(standard());
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(900));
        p.setEnabled(false, 800);
        feed(p, 1, 1000, -60, LockState.LOCKED);
        none(p.poll(1000));
        none(p.poll(2000));
    }

    private static void ackAlone() {
        ProximityPolicy p = ready(noCooldown());
        Candidate c = unlock(p);
        ack(p, c, 1001, true);
        check(p.pendingCommandId() == c.commandId, "ACK is not actual lock state");
        none(p.poll(9000));
    }

    private static void stateAlone() {
        ProximityPolicy p = ready(noCooldown());
        Candidate c = unlock(p);
        confirmState(p, c, 1001);
        check(p.pendingCommandId() == c.commandId, "actual state still needs ACK");
        none(p.poll(9000));
    }

    private static void ackThenState() {
        ProximityPolicy p = ready(standard());
        Candidate c = unlock(p);
        ack(p, c, 1001, true);
        confirmState(p, c, 1002);
        check(p.pendingCommandId() == 0, "ACK then actual state completes");
        none(p.poll(1002));
    }

    private static void stateThenAck() {
        ProximityPolicy p = ready(standard());
        Candidate c = unlock(p);
        confirmState(p, c, 1001);
        ack(p, c, 1002, true);
        check(p.pendingCommandId() == 0, "actual state then ACK completes");
    }

    private static void stateCorrelation() {
        ProximityPolicy p = ready(standard());
        Candidate c = unlock(p);
        ack(p, c, 1000, true);
        confirmState(p, c, 1000); // Timestamp equals issuance, not later.
        check(p.pendingCommandId() == c.commandId, "equal-time state is insufficient");
        state(p, 1, 1001, 1001, 0, LockState.UNLOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
        check(p.pendingCommandId() == c.commandId, "uncorrelated state is insufficient");
        state(p, 1, 1002, 1002, c.commandId + 1, LockState.UNLOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        check(p.pendingCommandId() == c.commandId, "wrong command ID is insufficient");
        confirmState(p, c, 1003);
        check(p.pendingCommandId() == 0, "strictly newer matching state completes");
    }

    private static void wrongAck() {
        ProximityPolicy p = ready(standard());
        Candidate c = unlock(p);
        confirmState(p, c, 1001);
        p.onAck(new Ack(2, 1002, c.commandId, true), 1002);
        p.onAck(new Ack(1, 1002, c.commandId + 1, true), 1002);
        p.onAck(new Ack(1, 999, c.commandId, true), 1002);
        p.onAck(new Ack(1, 1003, c.commandId, true), 1002);
        check(p.pendingCommandId() == c.commandId, "all malformed correlations keep pending");
        ack(p, c, 1003, true);
        check(p.pendingCommandId() == 0, "valid ACK still works");
    }

    private static void failedAck() {
        ProximityPolicy p = ready(noCooldown());
        Candidate c = unlock(p);
        confirmState(p, c, 1001);
        ack(p, c, 1002, false);
        check(p.pendingCommandId() == c.commandId, "failure does not count as successful ACK");
        none(p.poll(10999));
        none(p.poll(11000));
        check(p.pendingCommandId() == 0, "timeout releases failed request");
    }

    private static void duplicateCompletion() {
        ProximityPolicy p = ready(noCooldown());
        Candidate first = unlock(p);
        ack(p, first, 1001, true);
        confirmState(p, first, 1002);
        feed(p, 1, 2000, -90, LockState.UNLOCKED);
        none(p.poll(2000));
        Candidate second = candidate(p.poll(7000), Action.LOCK, 1);
        check(second.commandId > first.commandId, "IDs increase across actions");
        p.onAck(new Ack(1, 1001, first.commandId, true), 7001);
        state(p, 1, 1002, 7001, first.commandId, LockState.UNLOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        // Even a re-timestamped replay with the old command ID is insufficient.
        p.onAck(new Ack(1, 7002, first.commandId, true), 7002);
        state(p, 1, 7002, 7002, first.commandId, LockState.LOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        check(p.pendingCommandId() == second.commandId, "old ACK and state cannot release new command");
        confirmState(p, second, 7003);
        ack(p, second, 7004, true);
        check(p.pendingCommandId() == 0, "second command requires its own two confirmations");
    }

    private static void timeout() {
        ProximityPolicy p = ready(noCooldown());
        Candidate first = unlock(p);
        none(p.poll(10999));
        none(p.poll(11000));
        check(p.pendingCommandId() == 0, "timeout is inclusive at issued plus limit");
        settlement(p, first, OutcomeStatus.TIMED_OUT, 11000);
        none(p.poll(12000));
        check(p.isTimeoutLatched(), "no automatic retry after timeout");
        p.resumeAfterTimeout(12001);
        none(p.poll(13001));
        feed(p, 1, 14000, -60, LockState.LOCKED);
        none(p.poll(14000));
        none(p.poll(14999));
        Candidate second = candidate(p.poll(15000), Action.UNLOCK, 1);
        check(second.commandId != first.commandId, "explicit recovery uses a fresh ID");
    }

    private static void lateConfirmation() {
        ProximityPolicy p = ready(noCooldown());
        Candidate first = unlock(p);
        p.onAck(new Ack(1, 10999, first.commandId, true), 11000);
        check(p.pendingCommandId() == 0, "arrival at timeout is late, regardless of stamped time");
        confirmState(p, first, 11001);
        ack(p, first, 11002, true);
        check(p.isTimeoutLatched(), "late ACK and state do not unlatch timeout");
        settlement(p, first, OutcomeStatus.TIMED_OUT, 11000);
        p.resumeAfterTimeout(12000);
        feed(p, 1, 12000, -60, LockState.LOCKED);
        none(p.poll(12000));
        Candidate second = candidate(p.poll(13000), Action.UNLOCK, 1);
        confirmState(p, first, 13001);
        ack(p, first, 13002, true);
        check(p.pendingCommandId() == second.commandId, "late first completion cannot release retry");
    }

    private static void expiredConfirmation() {
        ProximityPolicy p = ready(freshness(100000, 1000, 100000));
        Candidate c = unlock(p);
        confirmState(p, c, 1001);
        ack(p, c, 2002, true);
        check(p.pendingCommandId() == c.commandId, "state expired before ACK");
        confirmState(p, c, 2003);
        check(p.pendingCommandId() == 0, "fresh repeated observation with a newer timestamp confirms");
    }

    private static void conflictingConfirmation() {
        ProximityPolicy p = ready(standard());
        Candidate c = unlock(p);
        confirmState(p, c, 1001);
        state(p, 1, 1002, 1002, c.commandId, LockState.LOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        ack(p, c, 1003, true);
        check(p.pendingCommandId() == c.commandId, "most recent actual state contradicts target");
        confirmState(p, c, 1004);
        check(p.pendingCommandId() == 0, "newer actual target state completes");
    }

    private static void pendingReconnect() {
        ProximityPolicy p = ready(noCooldown());
        Candidate c = unlock(p);
        ack(p, c, 1001, true);
        session(p, 1, 1100, false, false);
        session(p, 2, 1200, true, true);
        feed(p, 2, 1200, -60, LockState.LOCKED);
        confirmState(p, c, 1201); // Old session.
        p.onAck(new Ack(2, 1202, c.commandId, true), 1202);
        state(p, 2, 1202, 1202, c.commandId, LockState.UNLOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        check(p.pendingCommandId() == c.commandId, "neither epoch can complete a detached pending");
        none(p.poll(3000));
        feed(p, 2, 11000, -60, LockState.LOCKED);
        none(p.poll(11000));
        none(p.poll(12000));
        check(p.isTimeoutLatched(), "new session does not erase old timeout latch");
        p.resumeAfterTimeout(12001);
        feed(p, 2, 12001, -60, LockState.LOCKED);
        none(p.poll(12001));
        candidate(p.poll(13001), Action.UNLOCK, 2);
    }

    private static void cooldown() {
        ProximityPolicy p = ready(standard());
        Candidate first = unlock(p); // Issued 1000, cooldown ends 16000.
        ack(p, first, 1001, true);
        confirmState(p, first, 1002);
        feed(p, 1, 2000, -90, LockState.UNLOCKED);
        none(p.poll(2000));
        none(p.poll(15999));
        none(p.poll(16000));
        none(p.poll(20999));
        candidate(p.poll(21000), Action.LOCK, 1);
    }

    private static void largeTime() {
        ProximityPolicy p = new ProximityPolicy(standard());
        long start = Long.MAX_VALUE - 20000L;
        p.setEnabled(true, start);
        session(p, 1, start, true, true);
        feed(p, 1, start, -60, LockState.LOCKED);
        none(p.poll(start));
        Candidate c = candidate(p.poll(start + 1000L), Action.UNLOCK, 1);
        none(p.poll(c.issuedAtMillis + 9999L));
        none(p.poll(c.issuedAtMillis + 10000L));
        check(p.pendingCommandId() == 0, "subtraction handles large timestamps without overflow");
    }

    private static void defaultContinuous() {
        ProximityPolicy near = ready(Config.defaults());
        feed(near, 1, 0, -70, LockState.LOCKED);
        none(near.poll(0));
        none(near.poll(999));
        candidate(near.poll(1000), Action.UNLOCK, 1);

        ProximityPolicy far = ready(Config.defaults());
        feed(far, 1, 0, -82, LockState.UNLOCKED);
        none(far.poll(0));
        for (long time = 1000; time <= 4000; time += 1000) {
            session(far, 1, time, true, true);
            feed(far, 1, time, -82, LockState.UNLOCKED);
            none(far.poll(time));
        }
        session(far, 1, 4999, true, true);
        feed(far, 1, 4999, -82, LockState.UNLOCKED);
        none(far.poll(4999));
        session(far, 1, 5000, true, true);
        feed(far, 1, 5000, -82, LockState.UNLOCKED);
        candidate(far.poll(5000), Action.LOCK, 1);
        none(far.poll(5000));
    }

    private static void defaultSingleFar() {
        ProximityPolicy p = ready(Config.defaults());
        feed(p, 1, 0, -90, LockState.UNLOCKED);
        none(p.poll(0));
        none(p.poll(1500));
        none(p.poll(1501));
        session(p, 1, 5000, true, true);
        rssi(p, 1, 0, 5000, -90);
        state(p, 1, 0, 5000, 0, LockState.UNLOCKED, Motion.STATIONARY, Closures.ALL_CLOSED);
        none(p.poll(5000));
        none(p.poll(10000));
        check(p.pendingCommandId() == 0 && p.lastOutcome() == null,
                "a lone stale sample never proposes or settles a command");
    }

    private static void outcomesDistinct() {
        ProximityPolicy p = ready(noCooldown());
        check(p.lastOutcome() == null && !p.isTimeoutLatched(), "initial outcome is empty");
        Candidate first = unlock(p);
        check(p.lastOutcome() == null, "issuance is not confirmation");
        confirmState(p, first, 1001);
        ack(p, first, 1002, true);
        Outcome confirmed = settlement(p, first, OutcomeStatus.CONFIRMED, 1002);
        check(!p.isTimeoutLatched(), "confirmation needs no recovery");
        feed(p, 1, 2000, -90, LockState.UNLOCKED);
        none(p.poll(2000));
        Candidate second = candidate(p.poll(7000), Action.LOCK, 1);
        check(p.lastOutcome() == confirmed, "new pending preserves previous outcome");
        none(p.poll(17000));
        Outcome timedOut = settlement(p, second, OutcomeStatus.TIMED_OUT, 17000);
        check(timedOut != confirmed && confirmed.status == OutcomeStatus.CONFIRMED
                && confirmed.commandId == first.commandId && confirmed.atMillis == 1002,
                "captured outcome stays immutable after another settlement");
        p.resumeAfterTimeout(17001);
        check(p.lastOutcome() == timedOut, "explicit recovery preserves timeout evidence");
    }

    private static void timeoutRecovery() {
        ProximityPolicy p = ready(noCooldown());
        Candidate first = unlock(p);
        none(p.poll(11000));
        Outcome timedOut = settlement(p, first, OutcomeStatus.TIMED_OUT, 11000);
        check(p.isTimeoutLatched(), "timeout latches candidate output");
        feed(p, 1, 11001, -90, LockState.UNLOCKED);
        ack(p, first, 11002, true);
        confirmState(p, first, 11003);
        none(p.poll(11003));
        none(p.poll(17000));
        check(p.isTimeoutLatched() && p.lastOutcome() == timedOut,
                "late confirmations and fresh opposite evidence do not erase timeout");
        p.resumeAfterTimeout(18000);
        check(!p.isTimeoutLatched(), "only explicit recovery clears the latch");
        none(p.poll(23000));
        rssi(p, 1, 17999, 23000, -90);
        state(p, 1, 17999, 23000, 0, LockState.UNLOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        none(p.poll(23000));
        feed(p, 1, 24000, -90, LockState.UNLOCKED);
        none(p.poll(24000));
        none(p.poll(28999));
        Candidate second = candidate(p.poll(29000), Action.LOCK, 1);
        p.onAck(new Ack(1, 29001, first.commandId, true), 29001);
        state(p, 1, 29002, 29002, first.commandId, LockState.LOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        check(p.pendingCommandId() == second.commandId && p.lastOutcome() == timedOut,
                "old command cannot settle the post-recovery command");
    }

    private static void timeoutControls() {
        ProximityPolicy p = ready(noCooldown());
        unlock(p);
        none(p.poll(11000));
        p.setEnabled(false, 11001);
        p.setPaused(true, 11001);
        p.setEnabled(true, 12000);
        p.setPaused(false, 12000);
        session(p, 2, 12000, true, true);
        feed(p, 2, 12000, -60, LockState.LOCKED);
        none(p.poll(12000));
        none(p.poll(13000));
        check(p.isTimeoutLatched(), "ordinary controls and reconnect keep recovery required");
        p.setPaused(true, 14000);
        p.resumeAfterTimeout(15000);
        feed(p, 2, 15000, -60, LockState.LOCKED);
        none(p.poll(16000));
        check(!p.isTimeoutLatched(), "timeout recovery leaves ordinary pause in force");
        p.setPaused(false, 16001);
        feed(p, 2, 16001, -60, LockState.LOCKED);
        none(p.poll(16001));
        candidate(p.poll(17001), Action.UNLOCK, 2);
    }

    private static void pendingClockRegression() {
        ProximityPolicy p = ready(noCooldown());
        Candidate c = unlock(p);
        ack(p, c, 1001, true);
        none(p.poll(9000));
        none(p.poll(8000));
        state(p, 1, 8999, 9001, c.commandId, LockState.UNLOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
        check(p.pendingCommandId() == c.commandId, "pre-regression evidence is discarded");
        confirmState(p, c, 9002);
        check(p.pendingCommandId() == c.commandId, "regression cleared the previously accepted ACK");
        ack(p, c, 9003, true);
        settlement(p, c, OutcomeStatus.CONFIRMED, 9003);
    }

    private static void sessionOrdering() {
        ProximityPolicy p = ready(freshness(100000, 100000, 1000));
        session(p, 1, 100, true, true);
        feed(p, 1, 100, -60, LockState.LOCKED);
        none(p.poll(100));
        p.onSession(new SessionStatus(1, 99, IDENTITY, IDENTITY, false, false), 900);
        p.onSession(new SessionStatus(1, 100, "other", "other", true, false), 900);
        candidate(p.poll(1100), Action.UNLOCK, 1);

        ProximityPolicy expired = ready(freshness(100000, 100000, 999));
        session(expired, 1, 100, true, true);
        feed(expired, 1, 100, -60, LockState.LOCKED);
        none(expired.poll(100));
        expired.onSession(new SessionStatus(1, 100, IDENTITY, IDENTITY, true, true), 1099);
        none(expired.poll(1100));
        check(expired.pendingCommandId() == 0, "duplicate heartbeat never refreshes its age");
    }

    private static Outcome settlement(ProximityPolicy p, Candidate c,
            OutcomeStatus status, long atMillis) {
        Outcome outcome = p.lastOutcome();
        check(outcome != null, "expected settled outcome");
        check(outcome.commandId == c.commandId && outcome.sessionId == c.sessionId
                && outcome.action == c.action, "outcome retains command identity and action");
        check(outcome.status == status && outcome.atMillis == atMillis,
                "outcome distinguishes status and settlement time");
        return outcome;
    }

    private static Config config(double near, double far, double alpha, long nearDwell,
            long farDwell, long cooldown, long rssiAge, long vehicleAge, long sessionAge,
            long pendingTimeout) {
        return new Config(near, far, alpha, nearDwell, farDwell, cooldown,
                rssiAge, vehicleAge, sessionAge, pendingTimeout);
    }

    private static Config standard() {
        return config(-70, -82, 1, 1000, 5000, 15000, 100000, 100000, 100000, 10000);
    }

    private static Config noCooldown() {
        return config(-70, -82, 1, 1000, 5000, 0, 100000, 100000, 100000, 10000);
    }

    private static Config withAlpha(double alpha) {
        return config(-70, -82, alpha, 1000, 5000, 15000, 100000, 100000, 100000, 10000);
    }

    private static Config freshness(long rssiAge, long vehicleAge, long sessionAge) {
        return config(-70, -82, 1, 1000, 5000, 15000, rssiAge, vehicleAge, sessionAge, 10000);
    }

    private static ProximityPolicy ready(Config config) {
        ProximityPolicy p = new ProximityPolicy(config);
        p.setEnabled(true, 0);
        session(p, 1, 0, true, true);
        return p;
    }

    private static Candidate unlock(ProximityPolicy p) {
        feed(p, 1, 0, -60, LockState.LOCKED);
        none(p.poll(0));
        return candidate(p.poll(1000), Action.UNLOCK, 1);
    }

    private static void session(ProximityPolicy p, long id, long time,
            boolean connected, boolean authenticated) {
        p.onSession(new SessionStatus(id, time, IDENTITY, IDENTITY, connected, authenticated), time);
    }

    private static void feed(ProximityPolicy p, long id, long time, int dbm, LockState state) {
        rssi(p, id, time, time, dbm);
        state(p, id, time, time, 0, state, Motion.STATIONARY, Closures.ALL_CLOSED);
    }

    private static void rssi(ProximityPolicy p, long id, long observed, long now, int dbm) {
        p.onRssi(new RssiObservation(id, observed, dbm), now);
    }

    private static void state(ProximityPolicy p, long id, long observed, long now,
            long commandId, LockState lock, Motion motion, Closures closures) {
        p.onVehicle(new VehicleObservation(id, observed, commandId, lock, motion, closures), now);
    }

    private static void ack(ProximityPolicy p, Candidate c, long time, boolean success) {
        p.onAck(new Ack(c.sessionId, time, c.commandId, success), time);
    }

    private static void confirmState(ProximityPolicy p, Candidate c, long time) {
        state(p, c.sessionId, time, time, c.commandId,
                c.action == Action.UNLOCK ? LockState.UNLOCKED : LockState.LOCKED,
                Motion.STATIONARY, Closures.ALL_CLOSED);
    }

    private static Candidate candidate(Candidate c, Action action, long sessionId) {
        check(c != null, "expected candidate " + action);
        check(c.action == action && c.sessionId == sessionId && c.commandId > 0,
                "candidate action, epoch and ID");
        return c;
    }

    private static void none(Candidate c) {
        check(c == null, "unexpected candidate");
    }

    private static void bad(Runnable operation) {
        try {
            operation.run();
        } catch (IllegalArgumentException expected) {
            assertions++;
            return;
        }
        throw new AssertionError("expected IllegalArgumentException");
    }

    private static void check(boolean condition, String message) {
        assertions++;
        if (!condition) {
            throw new AssertionError(message);
        }
    }

    private static void run(String name, Runnable test) {
        test.run();
        tests++;
        System.out.println("ok " + tests + " - " + name);
    }
}
