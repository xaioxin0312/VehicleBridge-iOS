package com.vehiclebridge.diagnostics.ble;

import com.vehiclebridge.protocol.DkAuthFrames;
import org.json.JSONException;
import org.json.JSONObject;
import org.json.JSONTokener;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Locale;
import java.util.UUID;

/** Strict local binding. UUIDs/counter are supplied by the operator, never inferred from a model name. */
public final class KeyBinding implements AutoCloseable {
    public final int keyNumber;
    public final String label;
    public final String deviceAddress;
    public final UUID serviceUuid;
    public final UUID writeUuid;
    public final UUID notifyUuid;
    public final Integer initialCounter;
    private byte[] dkey;

    private KeyBinding(byte[] key, int number, String name, String address,
            UUID service, UUID write, UUID notify, Integer counter) {
        dkey = key;
        keyNumber = number;
        label = name;
        deviceAddress = address;
        serviceUuid = service;
        writeUuid = write;
        notifyUuid = notify;
        initialCounter = counter;
    }

    public static KeyBinding fromJson(String text) throws JSONException {
        if (text == null || text.length() > 16384) throw new IllegalArgumentException("Binding size exceeded");
        StrictBindingJson.validate(text);
        JSONTokener tokens = new JSONTokener(text);
        JSONObject object = new JSONObject(tokens);
        if (tokens.nextClean() != 0) throw new IllegalArgumentException("Trailing binding content");
        if (object.has("schema") && !"vehiclebridge/local-dk-binding/1".equals(string(object, "schema"))) {
            throw new IllegalArgumentException("Unsupported binding schema");
        }
        Object keyText = object.get("dkey");
        if (!(keyText instanceof String)) throw new IllegalArgumentException("dkey must be text");
        byte[] key = DkAuthFrames.decodeDkHex((String) keyText);
        try {
            int number = integer(object, "keyNumber", 255);
            String label = object.has("label") ? string(object, "label") : "本机数字钥匙";
            if (label.length() > 80 || label.matches("(?s).*[\\p{Cntrl}].*")) {
                throw new IllegalArgumentException("Invalid binding label");
            }
            String address = object.has("deviceAddress") ? string(object, "deviceAddress") : "";
            if (!address.isEmpty() && !address.matches("(?i)[0-9a-f]{2}(:[0-9a-f]{2}){5}")) {
                throw new IllegalArgumentException("Invalid device address");
            }
            UUID service = null, write = null, notify = null;
            if (object.has("gatt")) {
                JSONObject gatt = object.getJSONObject("gatt");
                service = uuid(gatt, "serviceUuid");
                write = uuid(gatt, "writeUuid");
                notify = uuid(gatt, "notifyUuid");
            }
            Integer counter = object.has("initialCounter") ? integer(object, "initialCounter", 65535) : null;
            KeyBinding result = new KeyBinding(key, number, label, address.toUpperCase(Locale.ROOT),
                    service, write, notify, counter);
            key = null;
            return result;
        } finally { if (key != null) Arrays.fill(key, (byte) 0); }
    }

    /** Reimporting the same key slot may raise, but never lower, its durable counter. */
    int counterAfterImport(KeyBinding previous, int priorCounter) {
        if (priorCounter < -1 || priorCounter > 65536) throw new IllegalArgumentException("Invalid prior counter");
        if (dkey == null || (previous != null && previous.dkey == null)) {
            throw new IllegalStateException("Binding is closed");
        }
        int requested = initialCounter == null ? -1 : initialCounter;
        if (previous != null && previous.keyNumber == keyNumber && MessageDigest.isEqual(previous.dkey, dkey)) {
            return Math.max(priorCounter, requested);
        }
        return requested;
    }
    /** SHA-256 identity only; never stored in UI/log output and does not contain key bytes. */
    String counterIdentity() {
        if (dkey == null) throw new IllegalStateException("Binding is closed");
        try {
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            digest.update("vehiclebridge/counter-identity/1".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            digest.update((byte) keyNumber); digest.update(dkey);
            byte[] hash = digest.digest();
            try { return hex(hash); } finally { Arrays.fill(hash, (byte) 0); }
        } catch (java.security.NoSuchAlgorithmException problem) { throw new IllegalStateException(problem); }
    }
    public boolean hasProfile() { return serviceUuid != null && writeUuid != null && notifyUuid != null; }
    public boolean matchesAddress(String address) {
        return !deviceAddress.isEmpty() && deviceAddress.equalsIgnoreCase(address);
    }
    public byte[] keyCopy() {
        if (dkey == null) throw new IllegalStateException("Binding is closed");
        return dkey.clone();
    }
    public String toJson() throws JSONException {
        JSONObject object = new JSONObject();
        object.put("schema", "vehiclebridge/local-dk-binding/1");
        object.put("dkey", hex(dkey));
        object.put("keyNumber", keyNumber);
        object.put("label", label);
        if (!deviceAddress.isEmpty()) object.put("deviceAddress", deviceAddress);
        if (initialCounter != null) object.put("initialCounter", initialCounter);
        if (hasProfile()) {
            JSONObject gatt = new JSONObject();
            gatt.put("serviceUuid", serviceUuid.toString());
            gatt.put("writeUuid", writeUuid.toString());
            gatt.put("notifyUuid", notifyUuid.toString());
            object.put("gatt", gatt);
        }
        return object.toString();
    }
    public static String string(JSONObject object, String name) throws JSONException {
        Object value = object.get(name);
        if (!(value instanceof String)) throw new IllegalArgumentException("Expected text field");
        return (String) value;
    }
    private static int integer(JSONObject object, String name, int maximum) throws JSONException {
        Object value = object.get(name);
        if (!(value instanceof Integer || value instanceof Long)) {
            throw new IllegalArgumentException("Expected integer field");
        }
        long number = ((Number) value).longValue();
        if (number < 0 || number > maximum) throw new IllegalArgumentException("Integer out of range");
        return (int) number;
    }
    private static UUID uuid(JSONObject object, String name) throws JSONException {
        String value = string(object, name);
        if (!value.matches("(?i)[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")) {
            throw new IllegalArgumentException("Expected full UUID");
        }
        return UUID.fromString(value);
    }
    private static String hex(byte[] value) {
        if (value == null) throw new IllegalStateException("Binding is closed");
        char[] result = new char[value.length * 2];
        char[] digits = "0123456789ABCDEF".toCharArray();
        for (int i = 0; i < value.length; i++) {
            result[i * 2] = digits[(value[i] & 255) >>> 4];
            result[i * 2 + 1] = digits[value[i] & 15];
        }
        return new String(result);
    }
    @Override public void close() {
        if (dkey != null) Arrays.fill(dkey, (byte) 0);
        dkey = null;
    }
}
