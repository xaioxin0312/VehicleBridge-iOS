package com.vehiclebridge.diagnostics.ble;

import org.json.JSONObject;
import java.util.Arrays;

/** JVM provider tests; Android production uses its platform org.json implementation. */
public final class KeyBindingTest {
    private static int checks;
    private static final String KEY = "000102030405060708090A0B0C0D0E0F";
    private static final String UUID_TEXT = "00001234-0000-1000-8000-00805f9b34fb";
    public static void main(String[] args) throws Exception {
        try (KeyBinding minimal = KeyBinding.fromJson(base().toString())) {
            check(minimal.keyNumber == 0 && minimal.initialCounter == null, "minimal counter absent");
            check(!minimal.hasProfile() && !minimal.matchesAddress("AA:BB:CC:DD:EE:FF"), "no guessed profile or identity");
            byte[] copy = minimal.keyCopy(); copy[0] = 99;
            check(minimal.keyCopy()[0] == 0, "key copy defensive"); Arrays.fill(copy, (byte) 0);
            try (KeyBinding round = KeyBinding.fromJson(minimal.toJson())) {
                check(Arrays.equals(minimal.keyCopy(), round.keyCopy()), "round trip key");
            }
        }
        JSONObject complete = base().put("keyNumber", 255).put("initialCounter", 65535)
                .put("deviceAddress", "aa:bb:cc:dd:ee:ff").put("gatt", gatt());
        try (KeyBinding full = KeyBinding.fromJson(complete.toString())) {
            check(full.hasProfile() && full.initialCounter == 65535, "maximum explicit counter");
            check(full.matchesAddress("AA:BB:CC:DD:EE:FF") && full.deviceAddress.equals("AA:BB:CC:DD:EE:FF"), "MAC normalized");
            check(full.serviceUuid.toString().equals(UUID_TEXT), "explicit UUID preserved");
            check(full.counterAfterImport(full, 65536) == 65536, "exhausted same key never wraps");
        }
        for (Object invalid : new Object[] {-1, 256, "1", 1.5, true, JSONObject.NULL, 4294967296L}) {
            reject(base().put("keyNumber", invalid).toString(), "keyNumber boundary/type");
        }
        for (Object invalid : new Object[] {-1, 65536, "0", 0.5, true, JSONObject.NULL, 4294967296L}) {
            reject(base().put("initialCounter", invalid).toString(), "counter boundary/type");
        }
        for (String invalid : new String[] {"", KEY + "00", " " + KEY, "0x" + KEY, KEY.substring(1), "GG" + KEY.substring(2), "０" + KEY.substring(1)}) {
            reject(base().put("dkey", invalid).toString(), "strict ASCII hex");
        }
        for (String invalid : new String[] {"x", "AA-BB-CC-DD-EE-FF", " AA:BB:CC:DD:EE:FF", "AA:BB:CC:DD:EE:FF:00"}) {
            reject(base().put("deviceAddress", invalid).toString(), "strict MAC");
        }
        for (String invalid : new String[] {"1234", "1-1-1-1-1", UUID_TEXT + " ", "g" + UUID_TEXT.substring(1)}) {
            reject(base().put("gatt", gatt().put("writeUuid", invalid)).toString(), "strict full UUID");
        }
        reject(base().put("gatt", new JSONObject().put("serviceUuid", UUID_TEXT)).toString(), "partial profile rejected");
        reject(base().put("gatt", JSONObject.NULL).toString(), "null profile rejected");
        reject(base().put("label", "x\n").toString(), "label control rejected");
        reject(base().put("label", repeat('x', 81)).toString(), "label length rejected");
        reject(base().put("schema", "other").toString(), "unknown schema rejected");
        reject(base().toString() + "{}", "trailing object rejected");
        reject(base().toString() + " garbage", "trailing garbage rejected");
        reject(repeat(' ', 16385), "input cap");
        reject(null, "null binding");
        strictJsonCases();
        try (KeyBinding original = KeyBinding.fromJson(base().put("initialCounter", 2).toString());
                KeyBinding lower = KeyBinding.fromJson(base().put("initialCounter", 0).put("deviceAddress", "AA:BB:CC:DD:EE:FF").toString());
                KeyBinding absent = KeyBinding.fromJson(base().toString());
                KeyBinding higher = KeyBinding.fromJson(base().put("initialCounter", 50).toString());
                KeyBinding different = KeyBinding.fromJson(base().put("dkey", "100102030405060708090A0B0C0D0E0F").put("initialCounter", 1).toString())) {
            check(lower.counterAfterImport(original, 25) == 25, "same key changing profile does not roll counter back");
            check(absent.counterAfterImport(original, 25) == 25, "omitted counter preserves same key journal");
            check(higher.counterAfterImport(original, 25) == 50, "explicit increase accepted");
            check(different.counterAfterImport(original, 25) == 1, "distinct key uses explicit counter");
            check(absent.counterAfterImport(null, -1) == -1, "new key without counter stays disabled");
        }
        KeyBinding closed = KeyBinding.fromJson(base().toString()); closed.close(); closed.close();
        expect(() -> closed.keyCopy(), "closed key inaccessible");
        expect(() -> closed.toJson(), "closed key cannot serialize");
        System.out.println("PASS " + checks + " binding assertions (JSON-java JVM provider; Android runtime separate)");
    }
    private static void strictJsonCases() throws Exception {
        String fields = "\"dkey\":\"" + KEY + "\",\"keyNumber\":0";
        String escapedKeyName = "key" + "\\" + "u004Eumber";
        for (String invalid : new String[] {
                "{" + fields + ",\"keyNumber\":1}",
                "{" + fields + ",\"" + escapedKeyName + "\":1}",
                "{" + fields + ",\"dkey\":\"" + KEY + "\"}",
                "{" + fields + ",\"gatt\":{\"serviceUuid\":\"" + UUID_TEXT + "\",\"serviceUuid\":\"" + UUID_TEXT + "\"}}",
                "{" + fields + ",\"extra\":{\"a\":1,\"a\":2}}",
                "{" + fields + ",\"extra\":[{\"a\":1,\"a\":2}]}",
                "{'dkey':'" + KEY + "','keyNumber':0}",
                "{dkey:\"" + KEY + "\",keyNumber:0}",
                "{" + fields + ",}", "{" + fields + ";}",
                "{/*comment*/" + fields + "}", "{" + fields + "//comment\n}",
                "{" + fields + ",\"extra\":[1,]}", "{" + fields + ",\"extra\":[,1]}",
                "{" + fields + ",\"extra\":01}", "{" + fields + ",\"extra\":+1}",
                "{" + fields + ",\"extra\":.1}", "{" + fields + ",\"extra\":1.}",
                "{" + fields + ",\"extra\":1e}", "{" + fields + ",\"extra\":1e+}",
                "{" + fields + ",\"extra\":NaN}", "{" + fields + ",\"extra\":Infinity}",
                "{" + fields + ",\"extra\":True}", "{" + fields + ",\"extra\":undefined}",
                "{" + fields + ",\"extra\":\"bad\\x20\"}",
                "{" + fields + ",\"extra\":\"bad\\u00G0\"}",
                "{" + fields + ",\"extra\":\"bad\\u１２３４\"}",
                "{" + fields + ",\"extra\":\"unescaped\ncontrol\"}",
                "{" + fields + ",\"extra\":\"unterminated}",
                "{" + fields + ",\"extra\":" + repeat('[', 18) + "0" + repeat(']', 18) + "}",
                "\ufeff{" + fields + "}", "\u00a0{" + fields + "}",
                "[{" + fields + "}]", "null", "", " ", "{" + fields,
                "{" + fields + ",\"initialCounter\":1.0}", "{" + fields + ",\"keyNumber\":1e0}"
        }) reject(invalid, "strict JSON syntax or duplicate field");
        String extras = ",\"extra\":[null,true,false,-1.25e+2,{\"a\\/b\":\"\\b\\f\\n\\r\\t\\\"\\\\\\/\"}]";
        try (KeyBinding valid = KeyBinding.fromJson(" \t\r\n{" + fields + extras + "}\r\n")) {
            check(valid.keyNumber == 0, "RFC JSON whitespace, nested values and escapes accepted");
        }
        try (KeyBinding valid = KeyBinding.fromJson("{" + fields.replace("keyNumber", escapedKeyName) + "}")) {
            check(valid.keyNumber == 0, "escaped member name decoded consistently");
        }
    }
    private static JSONObject base() throws Exception { return new JSONObject().put("dkey", KEY).put("keyNumber", 0); }
    private static JSONObject gatt() throws Exception { return new JSONObject().put("serviceUuid", UUID_TEXT).put("writeUuid", UUID_TEXT).put("notifyUuid", UUID_TEXT); }
    private static String repeat(char value, int count) { char[] text = new char[count]; Arrays.fill(text, value); return new String(text); }
    private static void reject(String text, String label) throws Exception { expect(() -> { try (KeyBinding ignored = KeyBinding.fromJson(text)) { } }, label); }
    private interface Attempt { void run() throws Exception; }
    private static void expect(Attempt action, String label) throws Exception {
        checks++; try { action.run(); } catch (org.json.JSONException | IllegalArgumentException | IllegalStateException expected) { return; }
        throw new AssertionError(label);
    }
    private static void check(boolean value, String label) { checks++; if (!value) throw new AssertionError(label); }
}
