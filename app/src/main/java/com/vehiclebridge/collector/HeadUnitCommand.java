package com.vehiclebridge.collector;

import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import org.json.JSONException;
import org.json.JSONObject;

/** Immutable validated command; parsing never dispatches vehicle actions. */
public final class HeadUnitCommand {
    public static final String SCHEMA = "vehiclebridge/command/1";
    public static final int MAX_BYTES = 4096;
    public final String vehicleId, requestId, action;
    public final long issuedAt, expiresAt;
    public final boolean legacy;
    private HeadUnitCommand(String vehicleId, String requestId, String action, long issuedAt, long expiresAt, boolean legacy) {
        this.vehicleId = vehicleId; this.requestId = requestId; this.action = action;
        this.issuedAt = issuedAt; this.expiresAt = expiresAt; this.legacy = legacy;
    }
    public static HeadUnitCommand parse(byte[] bytes, String targetVehicle) throws JSONException {
        if (bytes == null || bytes.length == 0 || bytes.length > MAX_BYTES) throw new IllegalArgumentException("命令须为 1..4096 UTF-8 字节");
        final String text;
        try { text = StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString(); }
        catch (CharacterCodingException e) { throw new IllegalArgumentException("命令 UTF-8 错误"); }
        if (text.equals(targetVehicle + "联动=车辆状态")) return new HeadUnitCommand(targetVehicle, "", "snapshot", 0, Long.MAX_VALUE, true);
        JSONObject json = HeadUnitJson.object(text);
        if (!SCHEMA.equals(PairingConfig.string(json, "schema"))) throw new IllegalArgumentException("命令 schema 错误");
        String vehicle = PairingConfig.string(json, "vehicleId");
        if (!targetVehicle.equals(vehicle)) throw new IllegalArgumentException("命令目标车辆不匹配");
        String request = PairingConfig.string(json, "requestId");
        if (!isUuid(request)) throw new IllegalArgumentException("requestId 须为标准 UUID");
        String action = PairingConfig.string(json, "action");
        if (action.isEmpty() || action.indexOf('\0') >= 0) throw new IllegalArgumentException("命令 action 缺失");
        long issued = integer(json, "issuedAt"), expires = integer(json, "expiresAt");
        if (issued < 0 || expires <= issued || expires - issued > 30000L)
            throw new IllegalArgumentException("命令有效期须为 1..30000ms 的 epoch 毫秒整数");
        return new HeadUnitCommand(vehicle, request, action, issued, expires, false);
    }
    String cacheKey() { return requestId.toLowerCase(java.util.Locale.ROOT); }
    public String timeFailure(long now) {
        if (legacy) return "";
        if (issuedAt > now && issuedAt - now > 5000L) return "车机时钟偏差：issuedAt 超前超过 5000ms";
        if (now > expiresAt) return "命令已超过 expiresAt；未重放";
        return "";
    }
    static boolean isUuid(String value) {
        return value != null && value.matches("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
                && UUID.fromString(value).toString().equalsIgnoreCase(value);
    }
    private static long integer(JSONObject json, String key) {
        Object value = json.opt(key);
        if (!(value instanceof Integer) && !(value instanceof Long)) throw new IllegalArgumentException(key + " 须为 epoch 毫秒整数");
        return ((Number) value).longValue();
    }
}
