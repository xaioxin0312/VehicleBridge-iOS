package com.vehiclebridge.diagnostics.ble;

import org.json.JSONObject;
import org.json.JSONException;
import java.util.Iterator;

/** Non-key high-water tombstones survive deleting or switching the active binding. */
final class CounterHighWater {
    private CounterHighWater() { }
    static JSONObject counters(JSONObject document) throws JSONException {
        if (!document.has("counterHighWater")) document.put("counterHighWater", new JSONObject());
        Object value = document.get("counterHighWater");
        if (!(value instanceof JSONObject)) throw new IllegalArgumentException("Invalid counter high-water map");
        JSONObject counters = (JSONObject) value;
        validate(counters);
        return counters;
    }
    /** Validates persisted types and migrates old v1 journals conservatively in memory. */
    static void validateAndMigrate(JSONObject document) throws JSONException {
        if (integral(document.get("version"), 1, 1) != 1 || !(document.get("unresolved") instanceof Boolean)) {
            throw new IllegalArgumentException("Invalid local storage format");
        }
        int next = (int) integral(document.get("nextCounter"), -1, 65536);
        JSONObject counters = counters(document);
        if (document.has("binding")) {
            Object value = document.get("binding");
            if (!(value instanceof JSONObject)) throw new IllegalArgumentException("Invalid stored binding");
            try (KeyBinding binding = KeyBinding.fromJson(value.toString())) {
                // Neither a legacy nextCounter nor a tombstone may lower the other one.
                next = Math.max(next, next(counters, binding));
                remember(counters, binding, next);
                document.put("nextCounter", next);
            }
        } else if (next != -1 || document.getBoolean("unresolved")) {
            throw new IllegalArgumentException("Unbound local journal is inconsistent");
        }
        if (document.getBoolean("unresolved")) {
            int command = (int) integral(document.get("pendingCommand"), 5, 7);
            int pending = (int) integral(document.get("pendingCounter"), 0, 65535);
            integral(document.get("pendingAtUnixMs"), 0, Long.MAX_VALUE);
            if ((command != 5 && command != 7) || next <= pending) {
                throw new IllegalArgumentException("Invalid pending control journal");
            }
        } else if (document.has("pendingCommand") || document.has("pendingCounter") || document.has("pendingAtUnixMs")) {
            throw new IllegalArgumentException("Unexpected pending control metadata");
        }
    }
    static void replaceBinding(JSONObject changed, KeyBinding replacement) throws JSONException {
        validateAndMigrate(changed);
        if (changed.getBoolean("unresolved")) throw new IllegalStateException("Unresolved control needs explicit recovery");
        JSONObject counters = counters(changed);
        if (changed.has("binding")) {
            try (KeyBinding previous = KeyBinding.fromJson(changed.getJSONObject("binding").toString())) {
                remember(counters, previous, changed.getInt("nextCounter"));
            }
        }
        int next = next(counters, replacement);
        remember(counters, replacement, next);
        changed.put("binding", new JSONObject(replacement.toJson()));
        changed.put("nextCounter", next);
    }
    static void deleteBinding(JSONObject changed) throws JSONException {
        validateAndMigrate(changed);
        if (changed.getBoolean("unresolved")) throw new IllegalStateException("Unresolved control needs explicit recovery");
        if (changed.has("binding")) {
            try (KeyBinding previous = KeyBinding.fromJson(changed.getJSONObject("binding").toString())) {
                remember(counters(changed), previous, changed.getInt("nextCounter"));
            }
        }
        changed.remove("binding");
        changed.put("nextCounter", -1);
    }
    static int reserveControl(JSONObject changed, int command, long now) throws JSONException {
        validateAndMigrate(changed);
        if (changed.getBoolean("unresolved") || !changed.has("binding") || (command != 5 && command != 7) || now < 0) {
            throw new IllegalStateException("Local control journal is closed");
        }
        int counter = changed.getInt("nextCounter");
        if (counter < 0 || counter > 65535) throw new IllegalStateException("Counter requires rebinding");
        try (KeyBinding current = KeyBinding.fromJson(changed.getJSONObject("binding").toString())) {
            remember(counters(changed), current, counter + 1);
        }
        changed.put("nextCounter", counter + 1);
        changed.put("unresolved", true);
        changed.put("pendingCommand", command);
        changed.put("pendingCounter", counter);
        changed.put("pendingAtUnixMs", now);
        return counter;
    }
    static void remember(JSONObject counters, KeyBinding binding, int next) throws JSONException {
        validate(counters);
        if (next < -1 || next > 65536) throw new IllegalArgumentException("Invalid next counter");
        if (next == -1) return;
        String identity = binding.counterIdentity();
        int previous = counters.has(identity) ? integer(counters.get(identity)) : -1;
        // Bound storage growth; existing identities remain usable at the limit.
        if (previous < 0 && counters.length() >= 128) throw new IllegalStateException("Counter identity capacity reached");
        counters.put(identity, Math.max(previous, next));
    }
    static int next(JSONObject counters, KeyBinding binding) throws JSONException {
        validate(counters);
        String identity = binding.counterIdentity();
        int requested = binding.initialCounter == null ? -1 : binding.initialCounter;
        return Math.max(requested, counters.has(identity) ? integer(counters.get(identity)) : -1);
    }
    static void validate(JSONObject counters) throws JSONException {
        if (counters.length() > 128) throw new IllegalArgumentException("Counter identity capacity exceeded");
        Iterator<String> names = counters.keys();
        while (names.hasNext()) {
            String name = names.next();
            if (!name.matches("[0-9A-F]{64}")) throw new IllegalArgumentException("Invalid counter identity");
            integer(counters.get(name));
        }
    }
    private static int integer(Object value) { return (int) integral(value, 0, 65536); }
    private static long integral(Object value, long minimum, long maximum) {
        if (!(value instanceof Integer || value instanceof Long)) throw new IllegalArgumentException("Counter must be integral");
        long next = ((Number) value).longValue();
        if (next < minimum || next > maximum) throw new IllegalArgumentException("Counter out of range");
        return next;
    }
}
