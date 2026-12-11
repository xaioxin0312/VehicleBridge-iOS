package com.vehiclebridge.diagnostics.ble;

import com.vehiclebridge.proximity.ProximityPolicy;

/** Offline-only fixture runner. Has no reference to Bluetooth, controller, keys or journal. */
public final class ProximityPreview {
    private ProximityPreview() { }
    public static ProximityPolicy.Config config(double near, double far, long nearDwell, long farDwell) {
        if (nearDwell < 100 || nearDwell > 60000 || farDwell < 100 || farDwell > 60000) {
            throw new IllegalArgumentException("Preview dwell must be 100..60000 ms");
        }
        ProximityPolicy.Config defaults = ProximityPolicy.Config.defaults();
        return new ProximityPolicy.Config(near, far, defaults.emaAlpha, nearDwell, farDwell,
                defaults.cooldownMillis, defaults.rssiMaxAgeMillis, defaults.vehicleMaxAgeMillis,
                defaults.sessionMaxAgeMillis, defaults.pendingTimeoutMillis);
    }
    public static final class Result {
        public final ProximityPolicy.Candidate candidate;
        public final boolean confirmed;
        Result(ProximityPolicy.Candidate candidate, boolean confirmed) {
            this.candidate = candidate; this.confirmed = confirmed;
        }
    }
    public static Result run(ProximityPolicy.Config config, boolean enabled, boolean far,
            boolean stationaryEvidence) {
        if (config == null || config.nearDwellMillis > 60000 || config.farDwellMillis > 60000) {
            throw new IllegalArgumentException("Bounded preview configuration required");
        }
        ProximityPolicy policy = new ProximityPolicy(config);
        policy.setEnabled(enabled, 0);
        long dwell = far ? config.farDwellMillis : config.nearDwellMillis;
        int rssi = far ? (int) Math.floor(config.farDbm) : (int) Math.ceil(config.nearDbm);
        for (long now = 0; now <= dwell; now = Math.min(dwell, now + 100)) {
            policy.onSession(new ProximityPolicy.SessionStatus(1, now, "offline-fixture", "offline-fixture", true, true), now);
            policy.onRssi(new ProximityPolicy.RssiObservation(1, now, rssi), now);
            policy.onVehicle(new ProximityPolicy.VehicleObservation(1, now, 0,
                    far ? ProximityPolicy.LockState.UNLOCKED : ProximityPolicy.LockState.LOCKED,
                    stationaryEvidence ? ProximityPolicy.Motion.STATIONARY : ProximityPolicy.Motion.UNKNOWN,
                    ProximityPolicy.Closures.ALL_CLOSED), now);
            ProximityPolicy.Candidate candidate = policy.poll(now);
            if (candidate != null) return new Result(candidate, policy.lastOutcome() != null);
            if (now == dwell) break;
        }
        return new Result(null, false);
    }
}
