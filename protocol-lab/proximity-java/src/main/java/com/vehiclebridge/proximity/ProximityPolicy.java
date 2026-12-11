package com.vehiclebridge.proximity;

/**
 * Offline, single-threaded proximity policy. All times are non-negative elapsed
 * milliseconds from one monotonic clock; no transport or credential is used.
 */
public final class ProximityPolicy {
    public enum Action { UNLOCK, LOCK }
    public enum LockState { LOCKED, UNLOCKED, UNKNOWN }
    public enum Motion { STATIONARY, MOVING, UNKNOWN }
    public enum Closures { ALL_CLOSED, SOME_OPEN, UNKNOWN }
    public enum OutcomeStatus { CONFIRMED, TIMED_OUT }

    /** Immutable, validated policy parameters. Freshness bounds are inclusive. */
    public static final class Config {
        public final double nearDbm;
        public final double farDbm;
        public final double emaAlpha;
        public final long nearDwellMillis;
        public final long farDwellMillis;
        public final long cooldownMillis;
        public final long rssiMaxAgeMillis;
        public final long vehicleMaxAgeMillis;
        public final long sessionMaxAgeMillis;
        public final long pendingTimeoutMillis;

        public Config(double nearDbm, double farDbm, double emaAlpha,
                long nearDwellMillis, long farDwellMillis, long cooldownMillis,
                long rssiMaxAgeMillis, long vehicleMaxAgeMillis,
                long sessionMaxAgeMillis, long pendingTimeoutMillis) {
            if (!finite(nearDbm) || !finite(farDbm)
                    || farDbm < -127.0 || nearDbm > 0.0 || farDbm >= nearDbm) {
                throw new IllegalArgumentException("Require -127 <= far < near <= 0 dBm");
            }
            if (!finite(emaAlpha) || emaAlpha <= 0.0 || emaAlpha > 1.0) {
                throw new IllegalArgumentException("Require 0 < EMA alpha <= 1");
            }
            if (nearDwellMillis <= 0L || farDwellMillis <= 0L || cooldownMillis < 0L
                    || rssiMaxAgeMillis <= 0L || vehicleMaxAgeMillis <= 0L
                    || sessionMaxAgeMillis <= 0L || pendingTimeoutMillis <= 0L) {
                throw new IllegalArgumentException("Dwell, freshness and timeout must be positive; cooldown nonnegative");
            }
            this.nearDbm = nearDbm;
            this.farDbm = farDbm;
            this.emaAlpha = emaAlpha;
            this.nearDwellMillis = nearDwellMillis;
            this.farDwellMillis = farDwellMillis;
            this.cooldownMillis = cooldownMillis;
            this.rssiMaxAgeMillis = rssiMaxAgeMillis;
            this.vehicleMaxAgeMillis = vehicleMaxAgeMillis;
            this.sessionMaxAgeMillis = sessionMaxAgeMillis;
            this.pendingTimeoutMillis = pendingTimeoutMillis;
        }

        public static Config defaults() {
            return new Config(-70.0, -82.0, 0.25, 1000L, 5000L, 15000L,
                    1500L, 2000L, 5000L, 10000L);
        }
    }

    /** A heartbeat for the selected/bound identity and current connection epoch. */
    public static final class SessionStatus {
        public final long sessionId;
        public final long observationTimeMillis;
        public final String selectedIdentity;
        public final String boundIdentity;
        public final boolean connected;
        public final boolean authenticated;

        public SessionStatus(long sessionId, long observationTimeMillis,
                String selectedIdentity, String boundIdentity,
                boolean connected, boolean authenticated) {
            validateObservation(sessionId, observationTimeMillis);
            this.sessionId = sessionId;
            this.observationTimeMillis = observationTimeMillis;
            this.selectedIdentity = selectedIdentity;
            this.boundIdentity = boundIdentity;
            this.connected = connected;
            this.authenticated = authenticated;
        }
    }

    public static final class RssiObservation {
        public final long sessionId;
        public final long observationTimeMillis;
        public final int dbm;

        public RssiObservation(long sessionId, long observationTimeMillis, int dbm) {
            validateObservation(sessionId, observationTimeMillis);
            if (dbm < -127 || dbm > 0) {
                throw new IllegalArgumentException("RSSI must be in [-127, 0] dBm");
            }
            this.sessionId = sessionId;
            this.observationTimeMillis = observationTimeMillis;
            this.dbm = dbm;
        }
    }

    /**
     * Actual observed vehicle state, not a desired state or an ACK prediction.
     * commandId zero is an uncorrelated baseline; positive IDs explicitly
     * associate an actual post-command observation with that command.
     */
    public static final class VehicleObservation {
        public final long sessionId;
        public final long observationTimeMillis;
        public final long commandId;
        public final LockState lockState;
        public final Motion motion;
        public final Closures closures;

        public VehicleObservation(long sessionId, long observationTimeMillis,
                long commandId, LockState lockState, Motion motion, Closures closures) {
            validateObservation(sessionId, observationTimeMillis);
            if (commandId < 0L || lockState == null || motion == null || closures == null) {
                throw new IllegalArgumentException("Require nonnegative commandId and explicit state enums");
            }
            this.sessionId = sessionId;
            this.observationTimeMillis = observationTimeMillis;
            this.commandId = commandId;
            this.lockState = lockState;
            this.motion = motion;
            this.closures = closures;
        }
    }

    public static final class Ack {
        public final long sessionId;
        public final long observationTimeMillis;
        public final long commandId;
        public final boolean successful;

        public Ack(long sessionId, long observationTimeMillis, long commandId,
                boolean successful) {
            validateObservation(sessionId, observationTimeMillis);
            if (commandId <= 0L) {
                throw new IllegalArgumentException("ACK requires a positive commandId");
            }
            this.sessionId = sessionId;
            this.observationTimeMillis = observationTimeMillis;
            this.commandId = commandId;
            this.successful = successful;
        }
    }

    /** One-shot proposal. It is neither a sent BLE frame nor a state assertion. */
    public static final class Candidate {
        public final long commandId;
        public final long sessionId;
        public final String identity;
        public final Action action;
        public final long issuedAtMillis;

        private Candidate(long commandId, long sessionId, String identity,
                Action action, long issuedAtMillis) {
            this.commandId = commandId;
            this.sessionId = sessionId;
            this.identity = identity;
            this.action = action;
            this.issuedAtMillis = issuedAtMillis;
        }
    }

    /** Immutable settlement of one proposal; atMillis is the local processing time. */
    public static final class Outcome {
        public final long commandId;
        public final long sessionId;
        public final Action action;
        public final OutcomeStatus status;
        public final long atMillis;

        private Outcome(Candidate candidate, OutcomeStatus status, long atMillis) {
            this.commandId = candidate.commandId;
            this.sessionId = candidate.sessionId;
            this.action = candidate.action;
            this.status = status;
            this.atMillis = atMillis;
        }
    }

    private final Config config;
    private boolean enabled;
    private boolean paused;
    private long lastNowMillis = -1L;
    private long sessionId;
    private SessionStatus session;
    private long sessionWatermark = -1L;
    private long rssiWatermark = -1L;
    private long vehicleWatermark = -1L;
    private boolean hadConnection;
    private boolean retiredSession;
    private long observationFloorMillis;
    private RssiObservation rssi;
    private VehicleObservation vehicle;
    private double emaDbm = Double.NaN;
    private Action dwellAction;
    private long dwellStartedMillis;
    private long nextCommandId = 1L;
    private long lastIssuedAtMillis = -1L;
    private Candidate pending;
    private boolean pendingAck;
    private Outcome lastOutcome;
    private boolean timeoutLatched;

    public ProximityPolicy(Config config) {
        if (config == null) {
            throw new IllegalArgumentException("Config is required");
        }
        this.config = config;
    }

    /** Local explicit user control; disabled is the initial state. */
    public void setEnabled(boolean value, long nowMillis) {
        if (!advance(nowMillis)) {
            // Stopping still takes effect even if the caller's clock regresses.
            if (!value) {
                enabled = false;
            }
            return;
        }
        if (enabled != value) {
            enabled = value;
            invalidateObservations(nowMillis);
        }
    }

    public void setPaused(boolean value, long nowMillis) {
        if (!advance(nowMillis)) {
            if (value) {
                paused = true;
            }
            return;
        }
        if (paused != value) {
            paused = value;
            invalidateObservations(nowMillis);
        }
    }

    /** Explicit timeout recovery; does not enable or unpause the policy. */
    public void resumeAfterTimeout(long nowMillis) {
        if (!advance(nowMillis)) {
            return;
        }
        if (timeoutLatched) {
            timeoutLatched = false;
            invalidateObservations(nowMillis);
        }
    }

    /**
     * sessionId must strictly increase for each new connection or identity binding.
     * Disconnecting or changing either identity retires that ID permanently.
     */
    public void onSession(SessionStatus observation, long nowMillis) {
        requireNonNull(observation);
        if (!advance(nowMillis) || observation.sessionId < sessionId) {
            return;
        }
        if (!fresh(observation.observationTimeMillis, nowMillis, config.sessionMaxAgeMillis)) {
            clearDwell();
            return;
        }
        boolean newSession = observation.sessionId > sessionId;
        if (!newSession && observation.observationTimeMillis <= sessionWatermark) {
            return;
        }
        if (!newSession && retiredSession && observation.connected) {
            return;
        }
        boolean wasReady = sessionReady(nowMillis);
        boolean identityChanged = session != null
                && (!same(session.selectedIdentity, observation.selectedIdentity)
                    || !same(session.boundIdentity, observation.boundIdentity));
        if (newSession) {
            sessionId = observation.sessionId;
            rssiWatermark = -1L;
            vehicleWatermark = -1L;
            hadConnection = false;
            retiredSession = false;
            pendingAck = false;
        }
        session = observation;
        sessionWatermark = observation.observationTimeMillis;
        if ((hadConnection && !observation.connected) || (!newSession && identityChanged)) {
            retiredSession = true;
        }
        hadConnection = hadConnection || observation.connected;
        if (newSession || !wasReady || !sessionReady(nowMillis)) {
            pendingAck = false;
            invalidateObservations(nowMillis);
        }
        clearIfDwellInvalid(nowMillis);
    }

    public void onRssi(RssiObservation observation, long nowMillis) {
        requireNonNull(observation);
        if (!advance(nowMillis) || observation.sessionId != sessionId) {
            return;
        }
        if (!fresh(observation.observationTimeMillis, nowMillis, config.rssiMaxAgeMillis)) {
            clearDwell();
            return;
        }
        if (!sessionReady(nowMillis) || observation.observationTimeMillis < observationFloorMillis
                || observation.observationTimeMillis <= rssiWatermark) {
            return;
        }
        rssiWatermark = observation.observationTimeMillis;
        emaDbm = rssi == null ? observation.dbm
                : config.emaAlpha * observation.dbm + (1.0 - config.emaAlpha) * emaDbm;
        rssi = observation;
        clearIfDwellInvalid(nowMillis);
    }

    public void onVehicle(VehicleObservation observation, long nowMillis) {
        requireNonNull(observation);
        if (!advance(nowMillis) || observation.sessionId != sessionId) {
            return;
        }
        if (!fresh(observation.observationTimeMillis, nowMillis, config.vehicleMaxAgeMillis)) {
            clearDwell();
            return;
        }
        if (!sessionReady(nowMillis) || observation.observationTimeMillis < observationFloorMillis
                || observation.observationTimeMillis <= vehicleWatermark) {
            return;
        }
        vehicleWatermark = observation.observationTimeMillis;
        vehicle = observation;
        finishPendingIfConfirmed(nowMillis);
        clearIfDwellInvalid(nowMillis);
    }

    public void onAck(Ack ack, long nowMillis) {
        requireNonNull(ack);
        if (!advance(nowMillis) || !sessionReady(nowMillis) || pending == null
                || ack.sessionId != sessionId || ack.sessionId != pending.sessionId
                || ack.commandId != pending.commandId || !ack.successful
                || ack.observationTimeMillis < observationFloorMillis
                || ack.observationTimeMillis < pending.issuedAtMillis
                || ack.observationTimeMillis > nowMillis) {
            return;
        }
        pendingAck = true;
        finishPendingIfConfirmed(nowMillis);
    }

    /**
     * Returns null or one new candidate. Emission reserves commandId and enters
     * pending immediately, even if a consumer subsequently discards the proposal.
     */
    public Candidate poll(long nowMillis) {
        if (!advance(nowMillis)) {
            return null;
        }
        Action desired = desiredAction(nowMillis);
        if (desired == null) {
            clearDwell();
            return null;
        }
        if (dwellAction != desired) {
            dwellAction = desired;
            dwellStartedMillis = nowMillis;
            return null;
        }
        long dwellMillis = desired == Action.UNLOCK
                ? config.nearDwellMillis : config.farDwellMillis;
        if (nowMillis - dwellStartedMillis < dwellMillis) {
            return null;
        }
        if (nextCommandId == Long.MAX_VALUE) {
            throw new IllegalStateException("Command ID space exhausted; create a new policy instance");
        }
        pending = new Candidate(nextCommandId++, sessionId, session.selectedIdentity,
                desired, nowMillis);
        pendingAck = false;
        lastIssuedAtMillis = nowMillis;
        clearDwell();
        return pending;
    }

    /** Zero means no outstanding command. This getter does not advance time. */
    public long pendingCommandId() {
        return pending == null ? 0L : pending.commandId;
    }

    /** Last settlement, or null before any settlement. Does not advance time. */
    public Outcome lastOutcome() {
        return lastOutcome;
    }

    /** True until explicit resumeAfterTimeout; ordinary enable/resume is separate. */
    public boolean isTimeoutLatched() {
        return timeoutLatched;
    }

    private boolean advance(long nowMillis) {
        if (nowMillis < 0L) {
            throw new IllegalArgumentException("Monotonic elapsed time must be nonnegative");
        }
        if (nowMillis < lastNowMillis) {
            invalidateObservations(lastNowMillis);
            pendingAck = false;
            return false;
        }
        lastNowMillis = nowMillis;
        if (pending != null && nowMillis - pending.issuedAtMillis >= config.pendingTimeoutMillis) {
            lastOutcome = new Outcome(pending, OutcomeStatus.TIMED_OUT, nowMillis);
            pending = null;
            pendingAck = false;
            timeoutLatched = true;
            invalidateObservations(nowMillis);
        }
        if (!sessionReady(nowMillis)) {
            invalidateObservations(nowMillis);
        } else {
            if (rssi != null && !fresh(rssi.observationTimeMillis, nowMillis, config.rssiMaxAgeMillis)) {
                rssi = null;
                emaDbm = Double.NaN;
                clearDwell();
            }
            if (vehicle != null && !fresh(vehicle.observationTimeMillis, nowMillis,
                    config.vehicleMaxAgeMillis)) {
                vehicle = null;
                clearDwell();
            }
        }
        return true;
    }

    private boolean sessionReady(long nowMillis) {
        return session != null && !retiredSession && session.connected && session.authenticated
                && usableIdentity(session.selectedIdentity)
                && same(session.selectedIdentity, session.boundIdentity)
                && fresh(session.observationTimeMillis, nowMillis, config.sessionMaxAgeMillis);
    }

    private Action desiredAction(long nowMillis) {
        if (!enabled || paused || timeoutLatched || pending != null || !sessionReady(nowMillis)
                || rssi == null || vehicle == null
                || !fresh(rssi.observationTimeMillis, nowMillis, config.rssiMaxAgeMillis)
                || !fresh(vehicle.observationTimeMillis, nowMillis, config.vehicleMaxAgeMillis)
                || (lastIssuedAtMillis >= 0L && nowMillis - lastIssuedAtMillis < config.cooldownMillis)) {
            return null;
        }
        if (vehicle.lockState == LockState.LOCKED && emaDbm >= config.nearDbm) {
            return Action.UNLOCK;
        }
        if (vehicle.lockState == LockState.UNLOCKED && emaDbm <= config.farDbm
                && vehicle.motion == Motion.STATIONARY && vehicle.closures == Closures.ALL_CLOSED) {
            return Action.LOCK;
        }
        return null;
    }

    private void finishPendingIfConfirmed(long nowMillis) {
        if (pending != null && pendingAck && sessionReady(nowMillis)
                && pending.sessionId == sessionId && vehicle != null
                && vehicle.sessionId == pending.sessionId && vehicle.commandId == pending.commandId
                && vehicle.observationTimeMillis > pending.issuedAtMillis
                && fresh(vehicle.observationTimeMillis, nowMillis, config.vehicleMaxAgeMillis)
                && vehicle.lockState == (pending.action == Action.UNLOCK
                        ? LockState.UNLOCKED : LockState.LOCKED)) {
            lastOutcome = new Outcome(pending, OutcomeStatus.CONFIRMED, nowMillis);
            pending = null;
            pendingAck = false;
            clearDwell();
        }
    }

    private void clearIfDwellInvalid(long nowMillis) {
        if (dwellAction != null && dwellAction != desiredAction(nowMillis)) {
            clearDwell();
        }
    }

    private void invalidateObservations(long floorMillis) {
        observationFloorMillis = Math.max(observationFloorMillis, floorMillis);
        rssi = null;
        vehicle = null;
        emaDbm = Double.NaN;
        clearDwell();
    }

    private void clearDwell() {
        dwellAction = null;
        dwellStartedMillis = 0L;
    }

    private static boolean fresh(long observed, long now, long maxAge) {
        return observed <= now && now - observed <= maxAge;
    }

    private static boolean usableIdentity(String identity) {
        return identity != null && !identity.trim().isEmpty();
    }

    private static boolean same(String left, String right) {
        return left == null ? right == null : left.equals(right);
    }

    private static boolean finite(double value) {
        return !Double.isNaN(value) && !Double.isInfinite(value);
    }

    private static void validateObservation(long id, long timeMillis) {
        if (id <= 0L || timeMillis < 0L) {
            throw new IllegalArgumentException("Require positive sessionId and nonnegative observation time");
        }
    }

    private static void requireNonNull(Object value) {
        if (value == null) {
            throw new IllegalArgumentException("Observation is required");
        }
    }
}
