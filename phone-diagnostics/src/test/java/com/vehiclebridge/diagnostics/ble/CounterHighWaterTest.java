package com.vehiclebridge.diagnostics.ble;

import org.json.JSONObject;

/** Tests the exact journal mutations used by SecureKeyStore before an atomic encrypted persist. */
public final class CounterHighWaterTest {
    private static int checks;
    private static final String KEY = "000102030405060708090A0B0C0D0E0F";
    public static void main(String[] args) throws Exception {
        try (KeyBinding a = binding(KEY, 0, 2); KeyBinding lower = binding(KEY, 0, 0);
                KeyBinding absent = binding(KEY, 0, null); KeyBinding higher = binding(KEY, 0, 50);
                KeyBinding b = binding("100102030405060708090A0B0C0D0E0F", 0, 1);
                KeyBinding slot = binding(KEY, 1, 3); KeyBinding maximum = binding(KEY, 0, 65535)) {
            JSONObject doc = fresh();
            CounterHighWater.replaceBinding(doc, a);
            check(doc.getInt("nextCounter") == 2, "new explicit counter");
            String identity = a.counterIdentity();
            check(identity.matches("[0-9A-F]{64}") && !identity.contains(KEY), "non-key tombstone digest");
            check(!identity.equals(b.counterIdentity()) && !identity.equals(slot.counterIdentity()), "key and slot identities differ");
            check(CounterHighWater.reserveControl(doc, 5, 100) == 2, "reservation returns old next");
            check(doc.getInt("nextCounter") == 3 && doc.getBoolean("unresolved"), "reservation consumes and closes journal");
            check(doc.getJSONObject("counterHighWater").getInt(identity) == 3, "reservation writes tombstone in same document");
            check(doc.getInt("pendingCommand") == 5 && doc.getInt("pendingCounter") == 2
                    && doc.getLong("pendingAtUnixMs") == 100, "pending metadata exact");
            final JSONObject pendingDoc = doc;
            expect(() -> CounterHighWater.reserveControl(pendingDoc, 7, 101), "pending prevents another reserve");
            expect(() -> CounterHighWater.replaceBinding(pendingDoc, b), "pending prevents key switch");
            expect(() -> CounterHighWater.deleteBinding(pendingDoc), "pending prevents delete");
            doc = roundTrip(doc);
            CounterHighWater.validateAndMigrate(doc);
            check(doc.getBoolean("unresolved") && doc.getInt("nextCounter") == 3, "pending survives serialization and migration");
            resolved(doc);
            CounterHighWater.deleteBinding(doc);
            check(!doc.has("binding") && doc.getInt("nextCounter") == -1, "delete removes active key only");
            check(doc.getJSONObject("counterHighWater").getInt(identity) == 3, "delete retains high water");
            doc = roundTrip(doc);
            CounterHighWater.replaceBinding(doc, lower);
            check(doc.getInt("nextCounter") == 3, "delete/reimport lower never rolls back");
            CounterHighWater.replaceBinding(doc, absent);
            check(doc.getInt("nextCounter") == 3, "reimport omitted counter preserves tombstone");
            CounterHighWater.replaceBinding(doc, b);
            check(doc.getInt("nextCounter") == 1, "different key explicit counter");
            check(CounterHighWater.reserveControl(doc, 7, 200) == 1, "different key reserve");
            resolved(doc);
            CounterHighWater.replaceBinding(doc, slot);
            check(doc.getInt("nextCounter") == 3, "different key slot independent");
            check(CounterHighWater.reserveControl(doc, 5, 201) == 3, "different slot reserve");
            resolved(doc);
            CounterHighWater.replaceBinding(doc, lower);
            check(doc.getInt("nextCounter") == 3, "switch back to first key retains high water");
            CounterHighWater.replaceBinding(doc, b);
            check(doc.getInt("nextCounter") == 2, "switch back to other key retains consumed counter");
            CounterHighWater.replaceBinding(doc, slot);
            check(doc.getInt("nextCounter") == 4, "switch back to other slot retains consumed counter");
            CounterHighWater.replaceBinding(doc, higher);
            check(doc.getInt("nextCounter") == 50, "explicit increase accepted");
            CounterHighWater.replaceBinding(doc, lower);
            check(doc.getInt("nextCounter") == 50, "increase becomes durable floor");
            CounterHighWater.replaceBinding(doc, maximum);
            check(CounterHighWater.reserveControl(doc, 5, 300) == 65535, "last counter may be consumed once");
            resolved(doc);
            CounterHighWater.deleteBinding(doc);
            CounterHighWater.replaceBinding(doc, maximum);
            check(doc.getInt("nextCounter") == 65536, "exhaustion survives delete/reimport");
            final JSONObject exhausted = doc;
            expect(() -> CounterHighWater.reserveControl(exhausted, 5, 301), "exhaustion never wraps");
            CounterHighWater.replaceBinding(doc, b); CounterHighWater.replaceBinding(doc, lower);
            check(doc.getInt("nextCounter") == 65536, "exhaustion survives key switch back");

            JSONObject legacy = fresh().put("binding", new JSONObject(a.toJson())).put("nextCounter", 25);
            CounterHighWater.validateAndMigrate(legacy);
            check(legacy.getJSONObject("counterHighWater").getInt(identity) == 25, "legacy active journal migrated");
            legacy.put("nextCounter", 0);
            CounterHighWater.validateAndMigrate(legacy);
            check(legacy.getInt("nextCounter") == 25, "tombstone repairs lower persisted next");
            legacy.put("nextCounter", 30);
            CounterHighWater.validateAndMigrate(legacy);
            check(legacy.getJSONObject("counterHighWater").getInt(identity) == 30, "higher persisted next raises tombstone");
            JSONObject requested = fresh().put("binding", new JSONObject(higher.toJson()));
            CounterHighWater.validateAndMigrate(requested);
            check(requested.getInt("nextCounter") == 50, "legacy explicit initial is conservative floor");
            JSONObject unconfigured = fresh(); CounterHighWater.replaceBinding(unconfigured, absent);
            check(unconfigured.getInt("nextCounter") == -1, "new omitted counter stays disabled");
            expect(() -> CounterHighWater.reserveControl(unconfigured, 5, 1), "unconfigured never reserves");
            CounterHighWater.deleteBinding(unconfigured);
            check(unconfigured.getJSONObject("counterHighWater").length() == 0, "no fabricated counter for unconfigured key");
            corruptionCases(a, identity);
        }
        System.out.println("PASS " + checks + " high-water journal assertions");
    }
    private static void corruptionCases(KeyBinding binding, String identity) throws Exception {
        for (Object invalid : new Object[] {"1", 1.5, true, JSONObject.NULL, -1, 65537, 4294967296L}) {
            JSONObject corrupt = new JSONObject().put(identity, invalid);
            expect(() -> CounterHighWater.validate(corrupt), "strict tombstone numeric type/range");
        }
        for (String invalid : new String[] {"x", identity.toLowerCase(java.util.Locale.ROOT), identity + "0"}) {
            expect(() -> CounterHighWater.validate(new JSONObject().put(invalid, 1)), "strict digest form");
        }
        for (Object invalid : new Object[] {"1", 1.0, true, JSONObject.NULL, -2, 65537}) {
            JSONObject corrupt = fresh().put("nextCounter", invalid);
            expect(() -> CounterHighWater.validateAndMigrate(corrupt), "strict persisted next type/range");
        }
        for (Object invalid : new Object[] {"1", 1.0, true, JSONObject.NULL, 2}) {
            JSONObject corrupt = fresh().put("version", invalid);
            expect(() -> CounterHighWater.validateAndMigrate(corrupt), "strict persisted version");
        }
        for (Object invalid : new Object[] {"false", 0, JSONObject.NULL}) {
            JSONObject corrupt = fresh().put("unresolved", invalid);
            expect(() -> CounterHighWater.validateAndMigrate(corrupt), "strict unresolved type");
        }
        for (Object invalid : new Object[] {"x", JSONObject.NULL, new org.json.JSONArray()}) {
            JSONObject corrupt = fresh().put("counterHighWater", invalid);
            expect(() -> CounterHighWater.validateAndMigrate(corrupt), "counter map must be object");
        }
        expect(() -> CounterHighWater.validateAndMigrate(fresh().put("nextCounter", 1)), "unbound next inconsistent");
        expect(() -> CounterHighWater.validateAndMigrate(fresh().put("unresolved", true)), "unbound pending closed");
        expect(() -> CounterHighWater.validateAndMigrate(fresh().put("pendingCommand", 5)), "stray pending metadata rejected");
        JSONObject pending = fresh(); CounterHighWater.replaceBinding(pending, binding);
        CounterHighWater.reserveControl(pending, 5, 100);
        for (String field : new String[] {"pendingCommand", "pendingCounter", "pendingAtUnixMs"}) {
            JSONObject corrupt = roundTrip(pending); corrupt.remove(field);
            expect(() -> CounterHighWater.validateAndMigrate(corrupt), "missing pending field rejected");
        }
        JSONObject badCommand = roundTrip(pending).put("pendingCommand", 6);
        expect(() -> CounterHighWater.validateAndMigrate(badCommand), "unsupported persisted command");
        JSONObject badCounter = roundTrip(pending).put("pendingCounter", 65535);
        expect(() -> CounterHighWater.validateAndMigrate(badCounter), "pending counter must precede next");
        JSONObject badTime = roundTrip(pending).put("pendingAtUnixMs", -1);
        expect(() -> CounterHighWater.validateAndMigrate(badTime), "negative pending time");
        JSONObject capacity = new JSONObject();
        for (int i = 0; i < 128; i++) capacity.put(String.format(java.util.Locale.ROOT, "%064X", i), i);
        CounterHighWater.validate(capacity); checks++;
        expect(() -> CounterHighWater.remember(capacity, binding, 10), "full map rejects new identity without eviction");
        capacity.put(identity, 10);
        expect(() -> CounterHighWater.validate(capacity), "over-capacity map rejected");
        capacity.remove(String.format(java.util.Locale.ROOT, "%064X", 0));
        CounterHighWater.remember(capacity, binding, 11);
        check(capacity.length() == 128 && capacity.getInt(identity) == 11, "existing identity advances at capacity");
        expect(() -> CounterHighWater.remember(capacity, binding, 65537), "remember rejects counter wrap");
    }
    private static KeyBinding binding(String key, int slot, Integer initial) throws Exception {
        JSONObject value = new JSONObject().put("dkey", key).put("keyNumber", slot);
        if (initial != null) value.put("initialCounter", initial);
        return KeyBinding.fromJson(value.toString());
    }
    private static JSONObject fresh() throws Exception { return new JSONObject().put("version", 1).put("unresolved", false).put("nextCounter", -1); }
    private static JSONObject roundTrip(JSONObject value) throws Exception { return new JSONObject(value.toString()); }
    private static void resolved(JSONObject value) throws Exception {
        value.put("unresolved", false); value.remove("pendingCommand"); value.remove("pendingCounter"); value.remove("pendingAtUnixMs");
    }
    private interface Attempt { void run() throws Exception; }
    private static void expect(Attempt action, String label) throws Exception {
        checks++; try { action.run(); } catch (org.json.JSONException | IllegalArgumentException | IllegalStateException expected) { return; }
        throw new AssertionError(label);
    }
    private static void check(boolean value, String label) { checks++; if (!value) throw new AssertionError(label); }
}
