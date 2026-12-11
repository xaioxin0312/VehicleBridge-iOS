package com.vehiclebridge.collector;

import java.net.URI;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import org.json.JSONException;
import org.json.JSONObject;

/** Cross-platform vehiclebridge/pairing/1. Preference key "topic" remains the state direction. */
public final class PairingConfig {
    public static final String SCHEMA = "vehiclebridge/pairing/1";
    public static final int MAX_QR_BYTES = 2900;
    public final String vehicleId, displayName, headUnitAddress, phoneAddress;
    public final String fromHeadUnitTopic, toHeadUnitTopic, responseTopic, username, password;

    public PairingConfig(String vehicleId, String displayName, String headUnitAddress, String phoneAddress,
                         String stateTopic, String commandTopic, String responseTopic, String username, String password) {
        this.vehicleId = clean(vehicleId); validateVehicleId(this.vehicleId);
        this.displayName = clean(displayName).isEmpty() ? this.vehicleId : clean(displayName);
        validateText(this.displayName, "显示名称", 65535);
        this.headUnitAddress = address(clean(headUnitAddress), false);
        String phone = clean(phoneAddress);
        if (phone.isEmpty() && this.headUnitAddress.toLowerCase(Locale.ROOT).startsWith("mqtts://")) phone = this.headUnitAddress;
        if (phone.isEmpty()) throw new IllegalArgumentException("车机使用 mqtt 时，请明确填写手机可用的 mqtts/wss 入口");
        this.phoneAddress = address(phone, true);
        this.fromHeadUnitTopic = clean(stateTopic); this.toHeadUnitTopic = clean(commandTopic); this.responseTopic = clean(responseTopic);
        validateTopic(this.fromHeadUnitTopic); validateTopic(this.toHeadUnitTopic); validateTopic(this.responseTopic);
        if (this.fromHeadUnitTopic.equals(this.toHeadUnitTopic) || this.fromHeadUnitTopic.equals(this.responseTopic)
                || this.toHeadUnitTopic.equals(this.responseTopic)) throw new IllegalArgumentException("车况、命令、回执三个主题须各不相同");
        this.username = username == null ? "" : username; this.password = password == null ? "" : password;
        validateText(this.username, "用户名", 65535); validateUnicode(this.password, "密码", 65535, true);
    }
    public static PairingConfig parse(String text) throws JSONException {
        if (text == null || text.getBytes(StandardCharsets.UTF_8).length > MAX_QR_BYTES)
            throw new IllegalArgumentException("配对 JSON 超过 2900 UTF-8 字节");
        JSONObject root = HeadUnitJson.object(text);
        if (!SCHEMA.equals(string(root, "schema"))) throw new IllegalArgumentException("配对 schema 应为 " + SCHEMA);
        Object mqttValue = root.opt("mqtt");
        if (!(mqttValue instanceof JSONObject)) throw new IllegalArgumentException("配对 mqtt 对象缺失");
        JSONObject mqtt = (JSONObject) mqttValue;
        return new PairingConfig(string(root, "vehicleId"), optionalString(root, "displayName"),
                string(mqtt, "headUnitAddress"), optionalString(mqtt, "phoneAddress"), string(mqtt, "fromHeadUnitTopic"),
                string(mqtt, "toHeadUnitTopic"), string(mqtt, "responseTopic"), optionalString(mqtt, "username"), optionalString(mqtt, "password"));
    }
    /** This exact content is both encoded in QR and copied, only following an explicit UI action. */
    public String toPairingJson() throws JSONException {
        JSONObject mqtt = new JSONObject();
        mqtt.put("headUnitAddress", headUnitAddress); mqtt.put("phoneAddress", phoneAddress);
        mqtt.put("fromHeadUnitTopic", fromHeadUnitTopic); mqtt.put("toHeadUnitTopic", toHeadUnitTopic); mqtt.put("responseTopic", responseTopic);
        mqtt.put("username", username); mqtt.put("password", password);
        JSONObject root = new JSONObject(); root.put("schema", SCHEMA); root.put("vehicleId", vehicleId);
        root.put("displayName", displayName); root.put("mqtt", mqtt);
        String json = root.toString();
        if (json.getBytes(StandardCharsets.UTF_8).length > MAX_QR_BYTES)
            throw new IllegalArgumentException("配对内容超过 2900 UTF-8 字节，请缩短名称、主题或连接参数后生成");
        return json;
    }
    public String publicSummary() {
        return displayName + " (" + vehicleId + ")\n车机：" + headUnitAddress + "\n手机：" + publicAddress(phoneAddress)
                + "\n车况 → " + fromHeadUnitTopic + "\n命令 ← " + toHeadUnitTopic + "\n回执 → " + responseTopic
                + "\n凭据：" + (username.isEmpty() && password.isEmpty() ? "未设置" : "已设置（隐藏）");
    }
    private static String publicAddress(String address) {
        int query = address.indexOf('?');
        return query < 0 ? address : address.substring(0, query) + "?（参数隐藏）";
    }
    @Override public String toString() { return publicSummary(); }
    public static void validateVehicleId(String value) {
        validateText(value, "车辆 ID", 65535);
        if (value.isEmpty() || value.indexOf('/') >= 0 || value.indexOf('+') >= 0 || value.indexOf('#') >= 0)
            throw new IllegalArgumentException("车辆 ID 须为非空、无通配符的单一主题层级");
    }
    public static void validateTopic(String value) {
        validateText(value, "主题", 65535);
        if (value.isEmpty() || value.indexOf('+') >= 0 || value.indexOf('#') >= 0)
            throw new IllegalArgumentException("主题须非空、无通配符且最多 65535 UTF-8 字节");
    }
    private static void validateText(String value, String field, int maxBytes) { validateUnicode(value, field, maxBytes, false); }
    private static void validateUnicode(String value, String field, int maxBytes, boolean binary) {
        if (value == null || (!binary && value.indexOf('\0') >= 0) || value.getBytes(StandardCharsets.UTF_8).length > maxBytes)
            throw new IllegalArgumentException(field + " 含 NUL 或超过 UTF-8 字节上限");
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            int code = c;
            if (Character.isHighSurrogate(c)) {
                if (++i >= value.length() || !Character.isLowSurrogate(value.charAt(i))) throw new IllegalArgumentException(field + " 含无效 Unicode");
                code = Character.toCodePoint(c, value.charAt(i));
            } else if (Character.isLowSurrogate(c)) throw new IllegalArgumentException(field + " 含无效 Unicode");
            if (!binary && ((code >= 0xfdd0 && code <= 0xfdef) || (code & 0xffff) == 0xfffe || (code & 0xffff) == 0xffff))
                throw new IllegalArgumentException(field + " 含 Unicode noncharacter");
        }
    }
    private static String address(String text, boolean phone) {
        try {
            URI uri = new URI(text);
            String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
            boolean websocket = "wss".equals(scheme);
            if (phone ? !("mqtts".equals(scheme) || websocket) : !("mqtt".equals(scheme) || "mqtts".equals(scheme)))
                throw new IllegalArgumentException(phone ? "手机入口须为 mqtts:// 或 wss://" : "车机入口须为 mqtt:// 或 mqtts://");
            if (uri.getHost() == null || uri.getHost().isEmpty() || uri.getRawUserInfo() != null || uri.getRawFragment() != null
                    || uri.getPort() < -1 || uri.getPort() == 0 || uri.getPort() > 65535
                    || (!websocket && (uri.getRawQuery() != null || (uri.getRawPath() != null && !uri.getRawPath().isEmpty() && !"/".equals(uri.getRawPath())))))
                throw new IllegalArgumentException("Broker 地址须含有效主机/端口，不嵌入账号或片段；仅 wss 支持路径/查询");
            return text;
        } catch (URISyntaxException e) { throw new IllegalArgumentException("Broker 地址格式错误"); }
    }
    private static String clean(String value) { return value == null ? "" : value.trim(); }
    static String string(JSONObject json, String key) {
        Object value = json.opt(key);
        if (!(value instanceof String)) throw new IllegalArgumentException(key + " 须为字符串");
        return (String) value;
    }
    private static String optionalString(JSONObject json, String key) { return json.has(key) ? string(json, key) : ""; }
}
