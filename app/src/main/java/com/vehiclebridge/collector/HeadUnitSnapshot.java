package com.vehiclebridge.collector;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** One envelope contract for periodic and command-triggered sampling; demo never becomes real metrics. */
public final class HeadUnitSnapshot {
    private HeadUnitSnapshot() { }
    /** Protocol maximum ms since epoch; later timestamps are treated as clock errors, never accepted. */
    private static final long MAX_TIMESTAMP = 253402300799999L;
    public static JSONObject envelope(String vehicleId, long sequence, long timestamp, JSONObject sample) throws JSONException {
        PairingConfig.validateVehicleId(vehicleId);
        if (sequence <= 0 || timestamp < 0 || timestamp > MAX_TIMESTAMP || sample == null) throw new IllegalArgumentException("车况 sequence/timestamp/sample 无效");
        String source = sample.optString("source", "demo");
        if (!"byd".equals(source) && !"demo".equals(source)) throw new IllegalArgumentException("车况 source 无效");
        Object metrics = sample.opt("metrics");
        if (metrics != null && !(metrics instanceof JSONObject)) throw new IllegalArgumentException("车况 metrics 无效");
        Object raw = sample.opt("raw");
        if (raw != null && !(raw instanceof JSONObject)) throw new IllegalArgumentException("车况 raw 无效");
        Object diagnostics = sample.opt("diagnostics");
        if (diagnostics != null && !(diagnostics instanceof JSONArray)) throw new IllegalArgumentException("车况 diagnostics 无效");
        JSONObject envelope = new JSONObject(); envelope.put("schema", "vehiclebridge/1"); envelope.put("vehicleId", vehicleId);
        envelope.put("timestamp", timestamp); envelope.put("sequence", sequence); envelope.put("source", source);
        envelope.put("metrics", metrics == null ? new JSONObject() : metrics);
        envelope.put("raw", raw == null ? new JSONObject() : raw);
        envelope.put("diagnostics", diagnostics == null ? new JSONArray() : diagnostics);
        return envelope;
    }
}
