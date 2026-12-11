package com.vehiclebridge.diagnostics.ble;

import com.vehiclebridge.proximity.ProximityPolicy;

/** Exercises the exact offline helper consumed by the Activity, without transport dependencies. */
public final class ProximityPreviewTest {
    private static int checks;
    public static void main(String[] args) {
        ProximityPolicy.Config config = ProximityPreview.config(-70, -82, 1000, 5000);
        check(ProximityPreview.run(config, false, false, true).candidate == null, "default off near");
        check(ProximityPreview.run(config, false, true, true).candidate == null, "default off far");
        ProximityPreview.Result near = ProximityPreview.run(config, true, false, false);
        check(near.candidate != null && near.candidate.action == ProximityPolicy.Action.UNLOCK, "near synthetic candidate");
        check(near.candidate.issuedAtMillis == 1000, "near exact dwell");
        check(!near.confirmed, "offline candidate never confirmed");
        check(ProximityPreview.run(config, true, true, false).candidate == null, "unknown stationary evidence blocks far");
        ProximityPreview.Result far = ProximityPreview.run(config, true, true, true);
        check(far.candidate != null && far.candidate.action == ProximityPolicy.Action.LOCK, "synthetic stationary far candidate");
        check(far.candidate.issuedAtMillis == 5000 && !far.confirmed, "far exact dwell remains unconfirmed");
        check(ProximityPreview.run(ProximityPreview.config(-60, -90, 137, 60000), true, false, false).candidate.issuedAtMillis == 137,
                "non-grid dwell honored");
        check(ProximityPreview.run(ProximityPreview.config(0, -127, 100, 100), true, true, true).candidate != null, "RSSI endpoint config");
        expect(() -> ProximityPreview.config(-82, -70, 100, 100), "threshold order");
        expect(() -> ProximityPreview.config(Double.NaN, -82, 100, 100), "nonfinite threshold");
        expect(() -> ProximityPreview.config(-70, -82, 0, 100), "zero dwell");
        expect(() -> ProximityPreview.config(-70, -82, 100, 60001), "bounded preview workload");
        System.out.println("PASS " + checks + " Activity preview assertions (actual sends=0)");
    }
    private static void check(boolean value, String name) { checks++; if (!value) throw new AssertionError(name); }
    private static void expect(Runnable action, String name) { checks++; try { action.run(); } catch (IllegalArgumentException expected) { return; } throw new AssertionError(name); }
}
