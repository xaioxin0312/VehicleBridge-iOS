import android.content.Context;
import com.vehiclebridge.collector.BydVehicleSource;
import org.json.JSONArray;
import org.json.JSONObject;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Exercises the real production adapter and constructor; no copied conversion helpers. */
public final class BydVehicleSourceContractTest {
    private static int checks;
    private static int collections;
    private static boolean sdkPresent;
    private static final int[] FIXED_TYRE_IDS = {0x99000124, 0x99000128, 0x9900012c, 0x99000130};
    private static final String[] TYRE_FEATURES = {
            "INSTRUMENT_2IN1_LF_TYRE_TEMPERATURE", "INSTRUMENT_2IN1_RF_TYRE_TEMPERATURE",
            "INSTRUMENT_2IN1_LB_TYRE_TEMPERATURE", "INSTRUMENT_2IN1_RB_TYRE_TEMPERATURE",
            "INSTRUMENT_2IN1_LF_TYRE_PRESSURE", "INSTRUMENT_2IN1_RF_TYRE_PRESSURE",
            "INSTRUMENT_2IN1_LB_TYRE_PRESSURE", "INSTRUMENT_2IN1_RB_TYRE_PRESSURE"};
    private static final String[] WHEELS = {"lf", "rf", "lb", "rb"};

    private static void check(boolean value, String description) {
        checks++;
        if (!value) throw new AssertionError(description);
    }

    private static Integer sdkField(String name) {
        for (String suffix : new String[]{"", "$Ac"}) {
            try {
                Field field = Class.forName("android.hardware.bydauto.BYDAutoFeatureIds" + suffix).getField(name);
                return field.getInt(null);
            } catch (ReflectiveOperationException ignored) { }
        }
        return null;
    }

    private static int expectedId(String name, int fallback) {
        Integer value = sdkField(name);
        return value == null ? fallback : value;
    }

    private static final class Call {
        final String method;
        final String label;
        final int group;
        final int[] ids;
        Call(String method, String label, int group, int[] ids) {
            this.method = method; this.label = label; this.group = group; this.ids = ids.clone();
        }
    }

    /** Object return types deliberately allow malformed vendor responses to reach adapter checks. */
    public static class FakeManager {
        final List<Call> calls = new ArrayList<>();
        final Map<String, Object> responses = new HashMap<>();
        final Set<String> failures = new HashSet<>();
        final int[] tyreValues = {250, 251, 252, 253, 15, -5, 38, 40, 260, 261, 262, 263};
        Object speed = new float[]{42.5f, 12.5f, -15f, 99f, -2.25f};
        Object soc = 57.8f;

        FakeManager() {
            responses.put("AC", new int[]{1, 25, -12, 33, 3, 1, 0, 1, 2, 0, 1, 0, 1, 1});
            responses.put("battery", new int[]{150, 350, 80, 70});
            responses.put("body", new int[]{125, 50, 400, 123456, 23456, 34567, 1, 1, 0, 563, 0});
            responses.put("closures", new int[]{5, 95, 42, 94, 3, 4, 1, 2, 1, 2, 1, 2, 1, 2});
        }

        public Object getIntArray(int group, int[] ids) {
            String label;
            if (ids[0] == FIXED_TYRE_IDS[0]) label = "tyres";
            else if (ids[0] == expectedId("AC_POWER_STATE", 0x40400010)) label = "AC";
            else if (ids[0] == expectedId("BODYWORK_BATTERY_CAPACITY", 0x44500010)) label = "battery";
            else if (ids[0] == expectedId("STATISTIC_ELEC_DRIVING_RANGE", 0x4a50203e)) label = "body";
            else if (ids[0] == expectedId("BODYWORK_WINDOW_LEFT_FRONT_PERCENT", 0x38800018)) label = "closures";
            else throw new AssertionError("unexpected getIntArray first ID: " + Integer.toHexString(ids[0]));
            calls.add(new Call("getIntArray", label, group, ids));
            if (failures.contains(label)) throw new SecurityException("fixture " + label + " access denied");
            if (responses.containsKey(label)) return responses.get(label);
            int[] result = new int[ids.length];
            for (int i = 0; i < ids.length; i++) {
                int slot = -1;
                for (int j = 0; j < FIXED_TYRE_IDS.length; j++) if (ids[i] == FIXED_TYRE_IDS[j]) slot = j;
                for (int j = 0; j < TYRE_FEATURES.length; j++) {
                    Integer dynamic = sdkField(TYRE_FEATURES[j]);
                    if (dynamic != null && dynamic != 0 && ids[i] == dynamic) slot = j + 4;
                }
                if (slot < 0) throw new AssertionError("queried an unconfigured tyre ID: " + ids[i]);
                result[i] = tyreValues[slot];
            }
            return result;
        }

        public Object getDoubleArray(int group, int[] ids) {
            calls.add(new Call("getDoubleArray", "speed", group, ids));
            if (failures.contains("speed")) throw new SecurityException("fixture speed access denied");
            return speed;
        }

        public Object getDouble(int group, int id) {
            calls.add(new Call("getDouble", "SOC", group, new int[]{id}));
            if (failures.contains("SOC")) throw new SecurityException("fixture SOC access denied");
            return soc;
        }
    }

    public static final class InheritedManager extends FakeManager { }

    private static final class FakeContext extends Context {
        final Object manager;
        String serviceName;
        int serviceCalls;
        RuntimeException failure;
        FakeContext(Object manager) { this.manager = manager; }
        @Override public Object getSystemService(String name) {
            serviceName = name;
            serviceCalls++;
            if (failure != null) throw failure;
            return manager;
        }
    }

    private static JSONObject collect(Object manager) {
        FakeContext context = new FakeContext(manager);
        BydVehicleSource source = new BydVehicleSource(context);
        check(source.isAvailable() == (manager != null), "manager availability comes from Context service");
        JSONObject result = source.collect();
        collections++;
        check("auto".equals(context.serviceName) && context.serviceCalls == 1, "constructor calls Context.getSystemService(auto)");
        check(result.has("metrics") && result.has("raw") && result.has("diagnostics"), "complete envelope");
        check(result.toString() != null, "envelope contains JSON-serializable numbers");
        new JSONObject(result.toString());
        return result;
    }

    private static JSONObject metrics(JSONObject sample) { return sample.getJSONObject("metrics"); }
    private static JSONObject raw(JSONObject sample) { return sample.getJSONObject("raw"); }

    private static void number(JSONObject object, String key, double expected) {
        check(object.has(key) && Math.abs(object.optDouble(key, Double.NaN) - expected) < 0.0001,
                key + " expected " + expected + ", actual " + object.opt(key));
    }

    private static void absent(JSONObject object, String... keys) {
        for (String key : keys) check(!object.has(key), "missing/invalid metric omitted: " + key);
    }

    private static void diagnostic(JSONObject sample, String text) {
        check(sample.getJSONArray("diagnostics").toString().contains(text), "diagnostic contains " + text);
    }

    private static Call call(FakeManager manager, String label) {
        Call found = null;
        for (Call item : manager.calls) if (label.equals(item.label)) {
            check(found == null, "one API read for " + label);
            found = item;
        }
        check(found != null, "API read recorded: " + label);
        return found;
    }

    private static void api(FakeManager manager, String label, String method, int group, int... ids) {
        Call actual = call(manager, label);
        check(method.equals(actual.method) && actual.group == group, label + " method/group");
        check(Arrays.equals(actual.ids, ids), label + " feature IDs: " + Arrays.toString(actual.ids));
    }

    private static void contractAndUnits() {
        FakeManager manager = new FakeManager();
        JSONObject result = collect(manager);
        JSONObject m = metrics(result);
        check("byd".equals(result.getString("source")), "real service provenance");
        check(manager.calls.size() == 7, "five integer arrays, one float array and one direct float read");
        api(manager, "AC", "getIntArray", 0,
                expectedId("AC_POWER_STATE", 0x40400010), expectedId("AC_TEMP_MAIN", 0x40400028),
                expectedId("AC_TEMP_INSIDE", 0x3d800030), expectedId("AC_TEMP_OUT", 0x40400038),
                expectedId("AC_WIND_LEVEL", 0x4040001c), expectedId("AC_CYCLE_MODE", 0x40400014),
                expectedId("AC_VENTILATION_STATE", 0x4e60000a), expectedId("AC_COMPRESSOR_MODE", 0x40400009),
                expectedId("AC_WIND_MODE", 0x40400018), expectedId("AC_QUICK_CLEAN_AIR", 0x3da00008),
                expectedId("AC_DEFROST_FRONT_STATE", 0x40400016), expectedId("AC_DEFROST_REAR_STATE", 0x43400031),
                expectedId("AC_CTRL_MODE", 0x40400012), expectedId("AC_TEMPCTRL_SEPARATE_STATE", 0x40400024));
        api(manager, "battery", "getIntArray", 0, 0x44500010, 0x44400008, 0x44700820, 0x44700810);
        api(manager, "body", "getIntArray", 0, 0x4a50203e, 0x4a507040, 0x4a504038, 0x4a502010,
                0x4a504024, 0x4a504010, 0x21800011, 0x0550000d, 0x39400034, 0x44700028, 0x40700008);
        api(manager, "speed", "getDoubleArray", 0, 0x12100008, 0x10d00030, 0x11f00008,
                expectedId("STATISTIC_ELEC_PERCENTAGE", 0x4a505038), 0x44400018);
        api(manager, "SOC", "getDouble", 1014, expectedId("STATISTIC_ELEC_PERCENTAGE", 0x4a505038));
        api(manager, "closures", "getIntArray", 0,
                expectedId("BODYWORK_WINDOW_LEFT_FRONT_PERCENT", 0x38800018), 0x4b900010, 0x38800020, 0x4b900018,
                0x41a00008, 0x41a00010, 0x29400008, 0x2940000a, 0x2940000c, 0x2940000e,
                0x2940001c, 0x2940001a, 0x4fb00016, 0x13400008);
        Call tyreCall = call(manager, "tyres");
        check("getIntArray".equals(tyreCall.method) && tyreCall.group == 1007, "tyres use getIntArray group 1007");
        check(tyreCall.ids.length == (sdkPresent ? 12 : 4), "only evidence-backed tyre IDs queried");
        for (int i = 0; i < 4; i++) check(tyreCall.ids[i] == FIXED_TYRE_IDS[i], "fixed primary tyre ID " + i);
        for (int id : tyreCall.ids) check(id != 0, "zero feature ID is never queried");
        for (int i = 4; i < tyreCall.ids.length; i++) check(tyreCall.ids[i] == sdkField(TYRE_FEATURES[i - 4]), "runtime tyre ID " + i);
        number(m, "socPct", 57.3); // 56.3 + trunc(57.8 - 56.3), not speed[3] == 99.
        number(raw(result), "socPercentDirect", 57.8);
        number(m, "speedKph", 42.5);
        number(m, "steeringAngleDeg", -15);
        number(m, "chargeCurrentA", -2.25);
        number(m, "batteryCapacityAh", 150);
        number(m, "chargeVoltageV", 350);
        number(m, "batteryHighTempC", 40);
        number(m, "batteryLowTempC", 30);
        number(m, "insideTempC", -12);
        number(m, "outsideTempC", 33);
        number(m, "acTempRaw", 25);
        absent(m, "acTempC", "totalMileageKm");
        number(m, "totalMileageKmRaw", 123456);
        number(m, "evMileageRaw", 23456);
        number(m, "hevMileageRaw", 34567);
        diagnostic(result, "Haiou/model");
        diagnostic(result, "Mileage scaling awaits");
        number(m, "windowLfPct", 0);
        number(m, "windowRfPct", 100);
        number(m, "windowLrPct", 42);
        number(m, "windowRrPct", 94);
        number(m, "windowMoonRaw", 3);
        number(m, "windowSunRaw", 4);
        String[] doorKeys = {"doorLfState", "doorRfState", "doorLrState", "doorRrState", "hoodState", "tailgateState", "fuelCapState", "apaState"};
        for (int i = 0; i < doorKeys.length; i++) number(m, doorKeys[i], i % 2 == 0 ? 1 : 2);
        for (int i = 0; i < 4; i++) {
            number(m, WHEELS[i] + "TyrePressureKpa", 250 + i);
            if (sdkPresent) number(m, WHEELS[i] + "TyreTempC", manager.tyreValues[i + 4]);
            else absent(m, WHEELS[i] + "TyreTempC");
        }
        check(raw(result).getJSONArray("tyres").length() == 12, "raw preserves original m1 logical layout");
        if (!sdkPresent) {
            diagnostic(result, "Tyre feature ID unavailable: INSTRUMENT_2IN1_LF_TYRE_TEMPERATURE");
            for (int i = 4; i < 12; i++) check(raw(result).getJSONArray("tyres").isNull(i), "unqueried tyre slot is null " + i);
        }
        check(!result.getJSONArray("diagnostics").toString().contains("collector exception"), "normal collection completed");
    }

    private static void socBranches() {
        float[][] cases = {
                {563, 57.8f, 57.3f}, {563, 56.9f, 56.3f}, {563, 57.3f, 56.3f},
                {563, 54f, 56.3f}, {563, 60.9f, 60.3f}, {0, 64.2f, 64.2f},
                {1001, 64.2f, 64.2f}, {-10011, 64.2f, 64.2f}, {65535, 64.2f, 64.2f},
                {1000, 100f, 100f}, {1, 0f, 0.1f}, {0, 0f, 0f},
                {563, Float.NaN, 56.3f}, {563, Float.POSITIVE_INFINITY, 56.3f},
                {563, -2147482624f, 56.3f}, {563, 101f, 56.3f}
        };
        for (float[] row : cases) {
            FakeManager manager = new FakeManager();
            ((int[]) manager.responses.get("body"))[9] = (int) row[0];
            manager.soc = row[1];
            JSONObject sample = collect(manager);
            number(metrics(sample), "socPct", row[2]);
            api(manager, "SOC", "getDouble", 1014, expectedId("STATISTIC_ELEC_PERCENTAGE", 0x4a505038));
        }
        for (float invalid : new float[]{Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY, -1, 101, -2147482624f}) {
            FakeManager manager = new FakeManager();
            ((int[]) manager.responses.get("body"))[9] = 0;
            manager.soc = invalid;
            JSONObject sample = collect(manager);
            absent(metrics(sample), "socPct");
            diagnostic(sample, "SOC unavailable");
            if (Float.isNaN(invalid) || Float.isInfinite(invalid)) check(raw(sample).isNull("socPercentDirect"), "nonfinite direct SOC raw becomes JSON null");
            else number(raw(sample), "socPercentDirect", invalid);
        }
        FakeManager failedDirect = new FakeManager();
        failedDirect.failures.add("SOC");
        JSONObject sample = collect(failedDirect);
        number(metrics(sample), "socPct", 56.3);
        diagnostic(sample, "getDouble SOC: SecurityException");
    }

    private static void doorLockBranches() {
        int[][] cases = {{2, 1, 2}, {1, 2, 2}, {0, 1, 1}, {1, 0, 0},
                {-10011, 0, 0}, {2, -10011, 2}, {1, -10011, -1}, {-99999, 65535, -1}};
        for (int[] row : cases) {
            FakeManager manager = new FakeManager();
            int[] body = (int[]) manager.responses.get("body");
            body[8] = row[0]; body[10] = row[1];
            JSONObject m = metrics(collect(manager));
            if (row[2] < 0) absent(m, "doorLock");
            else number(m, "doorLock", row[2]);
        }
    }

    private static void temperatureBounds() {
        int[][] cases = {{-49, -10, 0, 200}, {-50, -128, -1, 201}, {190, 190, 65535, -10011}};
        for (int[] row : cases) {
            FakeManager manager = new FakeManager();
            int[] ac = (int[]) manager.responses.get("AC");
            int[] battery = (int[]) manager.responses.get("battery");
            ac[2] = row[0]; ac[3] = row[1]; battery[2] = row[2]; battery[3] = row[3];
            JSONObject m = metrics(collect(manager));
            if (row[0] == -49) number(m, "insideTempC", -49); else absent(m, "insideTempC");
            if (row[1] == -128) absent(m, "outsideTempC"); else number(m, "outsideTempC", row[1]);
            if (row[2] == 0) number(m, "batteryHighTempC", -40); else absent(m, "batteryHighTempC");
            if (row[3] == 200) number(m, "batteryLowTempC", 160); else absent(m, "batteryLowTempC");
        }
    }

    private static void windowRulesAndMissing() {
        for (int invalid : new int[]{-10011, -10013, 65535, -99999, 255}) {
            FakeManager manager = new FakeManager();
            ((int[]) manager.responses.get("closures"))[0] = invalid;
            JSONObject sample = collect(manager);
            absent(metrics(sample), "windowLfPct", "windowRfPct", "doorLfState", "hoodState", "windowMoonRaw");
            number(metrics(sample), "lfTyrePressureKpa", 250);
            check(raw(sample).getJSONArray("closures").getInt(0) == invalid, "closure sentinel remains raw");
            diagnostic(sample, "LF window validity gate failed");
        }
        FakeManager manager = new FakeManager();
        manager.responses.put("closures", new int[]{6, 94, 95, 100, 5, 95, 2, 1, 2, 1, 1, 2, 1, 0});
        JSONObject m = metrics(collect(manager));
        number(m, "windowLfPct", 6); number(m, "windowRfPct", 94);
        number(m, "windowLrPct", 100); number(m, "windowRrPct", 100);
        number(m, "windowMoonRaw", 5); number(m, "windowSunRaw", 95);
        manager.responses.put("closures", new int[]{50, 255, 101, -10011, 65535, -10013, -99999});
        JSONObject sample = collect(manager);
        absent(metrics(sample), "windowRfPct", "windowLrPct", "windowRrPct", "windowMoonRaw", "windowSunRaw", "doorLfState");
        number(metrics(sample), "windowLfPct", 50);
        diagnostic(sample, "getIntArray closures: expected 14 values, got 7");
    }

    private static void tyreSelectionAndBounds() {
        FakeManager manager = new FakeManager();
        manager.tyreValues[0] = 0;
        manager.tyreValues[1] = -10011;
        manager.tyreValues[2] = 399;
        manager.tyreValues[3] = 400;
        manager.tyreValues[4] = 0;
        manager.tyreValues[5] = -39;
        manager.tyreValues[6] = -40;
        manager.tyreValues[7] = 150;
        JSONObject sample = collect(manager);
        JSONObject m = metrics(sample);
        if (sdkPresent) number(m, "lfTyrePressureKpa", 260); else absent(m, "lfTyrePressureKpa");
        absent(m, "rfTyrePressureKpa", "rbTyrePressureKpa"); // Nonzero sentinel does not choose alternate 261.
        number(m, "lbTyrePressureKpa", 399);
        if (sdkPresent) {
            number(m, "lfTyreTempC", 0); number(m, "rfTyreTempC", -39);
            absent(m, "lbTyreTempC", "rbTyreTempC");
        }
        check(raw(sample).getJSONArray("tyres").getInt(1) == -10011, "pressure sentinel preserved, not replaced by alternate");
        if (!sdkPresent) return;
        try {
            Field zeroField = Class.forName("android.hardware.bydauto.BYDAutoFeatureIds").getField(TYRE_FEATURES[1]);
            Field sentinelField = Class.forName("android.hardware.bydauto.BYDAutoFeatureIds").getField(TYRE_FEATURES[6]);
            int previousZero = zeroField.getInt(null), previousSentinel = sentinelField.getInt(null);
            try {
                zeroField.setInt(null, 0); sentinelField.setInt(null, -10011);
                FakeManager compact = new FakeManager();
                compact.tyreValues[2] = 0;
                JSONObject compactSample = collect(compact);
                Call actual = call(compact, "tyres");
                check(actual.ids.length == 10, "zero and sentinel runtime IDs excluded before API call");
                for (int id : actual.ids) check(id != 0 && id != -10011, "no unavailable dynamic ID queried");
                absent(metrics(compactSample), "rfTyreTempC", "lbTyrePressureKpa");
                number(metrics(compactSample), "lbTyreTempC", 38);
                number(metrics(compactSample), "rbTyreTempC", 40);
                check(raw(compactSample).getJSONArray("tyres").isNull(5), "compact response restored to RF temperature null slot");
                check(raw(compactSample).getJSONArray("tyres").isNull(10), "compact response restored to LB pressure null slot");
                check(raw(compactSample).getJSONArray("tyreFeatureIds").getInt(5) == 0, "unavailable ID recorded as zero, not guessed");
                diagnostic(compactSample, "Tyre feature ID unavailable: " + TYRE_FEATURES[1]);
            } finally { zeroField.setInt(null, previousZero); sentinelField.setInt(null, previousSentinel); }
        } catch (ReflectiveOperationException e) { throw new AssertionError("SDK fixture configuration", e); }
    }

    private static void missingShortAndExceptions() {
        JSONObject unavailable = collect(null);
        check("demo".equals(unavailable.getString("source")), "unavailable manager provenance remains demo");
        check(metrics(unavailable).length() == 0 && raw(unavailable).length() == 0, "demo has no invented sensor values");
        diagnostic(unavailable, "BYDAutoManager unavailable");
        FakeContext context = new FakeContext(null);
        context.failure = new SecurityException("fixture service blocked");
        BydVehicleSource source = new BydVehicleSource(context);
        JSONObject denied = source.collect(); collections++;
        check(!source.isAvailable() && metrics(denied).length() == 0, "service exception has no fabricated metrics");
        diagnostic(denied, "getSystemService(auto): SecurityException");
        FakeManager throwing = new FakeManager();
        throwing.failures.addAll(Arrays.asList("AC", "battery", "body", "closures", "tyres", "speed", "SOC"));
        JSONObject failed = collect(throwing);
        check(metrics(failed).length() == 0, "all method exceptions leave metrics empty");
        diagnostic(failed, "getIntArray tyres: SecurityException");
        diagnostic(failed, "getDoubleArray speed: SecurityException");
        diagnostic(failed, "getDouble SOC: SecurityException");
        check(!failed.getJSONArray("diagnostics").toString().contains("InvocationTargetException"), "reflection exception root cause is reported");
        JSONObject missingMethods = collect(new Object());
        check(metrics(missingMethods).length() == 0, "missing SDK methods do not become zero readings");
        diagnostic(missingMethods, "NoSuchMethodException");
        FakeManager shortRead = new FakeManager();
        shortRead.responses.put("AC", new int[]{1});
        shortRead.responses.put("battery", new int[0]);
        shortRead.responses.put("body", new int[0]);
        shortRead.responses.put("closures", new int[0]);
        shortRead.responses.put("tyres", new int[0]);
        shortRead.speed = new float[0]; shortRead.soc = 72f;
        JSONObject shortSample = collect(shortRead);
        number(metrics(shortSample), "acPowerState", 1); number(metrics(shortSample), "socPct", 72);
        absent(metrics(shortSample), "batteryCapacityAh", "doorLock", "windowLfPct", "lfTyrePressureKpa", "speedKph");
        diagnostic(shortSample, "expected 14 values, got 1");
        diagnostic(shortSample, "getDoubleArray speed: expected 5 values, got 0");
        check(!shortSample.getJSONArray("diagnostics").toString().contains("collector exception"), "short arrays remain isolated read failures");
        FakeManager partial = new FakeManager(); partial.failures.add("AC");
        JSONObject partialSample = collect(partial);
        number(metrics(partialSample), "socPct", 57.3); number(metrics(partialSample), "lfTyrePressureKpa", 250);
        FakeManager inherited = new InheritedManager();
        number(metrics(collect(inherited)), "speedKph", 42.5);
    }

    private static void badTypesAndSentinels() {
        FakeManager badTypes = new FakeManager();
        for (String label : new String[]{"AC", "battery", "body", "closures", "tyres"}) badTypes.responses.put(label, "bad type");
        badTypes.speed = "bad type"; badTypes.soc = "bad type";
        JSONObject invalid = collect(badTypes);
        check(metrics(invalid).length() == 0, "wrong API result types have no metrics");
        diagnostic(invalid, "getIntArray AC: unexpected result java.lang.String");
        diagnostic(invalid, "getDouble SOC: unexpected result java.lang.String");
        FakeManager nulls = new FakeManager();
        for (String label : new String[]{"AC", "battery", "body", "closures", "tyres"}) nulls.responses.put(label, null);
        nulls.speed = null; nulls.soc = null;
        JSONObject nullSample = collect(nulls);
        check(metrics(nullSample).length() == 0, "null API results have no metrics");
        diagnostic(nullSample, "unexpected result null");
        FakeManager sentinels = new FakeManager();
        sentinels.responses.put("AC", new int[]{-10011, 65535, -99999, -10013, -10011, -10013, 65535, -99999});
        sentinels.responses.put("battery", new int[]{-10011, 65535, -10013, -99999});
        sentinels.responses.put("body", new int[]{-10011, -10013, 65535, -99999, -10011, -10013, 65535, -99999});
        sentinels.speed = new float[]{Float.NaN, -10011f, Float.POSITIVE_INFINITY, 80f, -2147482624f};
        sentinels.soc = -2147482624f;
        JSONObject sentinelSample = collect(sentinels);
        absent(metrics(sentinelSample), "acPowerState", "acTempRaw", "insideTempC", "outsideTempC", "batteryCapacityAh", "chargeVoltageV",
                "batteryHighTempC", "batteryLowTempC", "batteryRangeKm", "totalMileageKmRaw", "socPct", "speedKph", "acceleratorRaw", "steeringAngleDeg", "chargeCurrentA");
        JSONArray rawSpeed = raw(sentinelSample).getJSONArray("speed");
        check(rawSpeed.isNull(0) && rawSpeed.isNull(2), "nonfinite raw floats represented as JSON null");
        check(rawSpeed.getInt(1) == -10011, "finite failure sentinel retained in raw");
        FakeManager doubles = new FakeManager();
        doubles.speed = new double[]{12.25, 4.5, -22.75, 5, -8.5}; doubles.soc = Double.valueOf(55.0);
        number(metrics(collect(doubles)), "speedKph", 12.25);
        number(metrics(collect(doubles)), "chargeCurrentA", -8.5);
        FakeManager fresh = new FakeManager();
        BydVehicleSource reusable = new BydVehicleSource(new FakeContext(fresh));
        number(metrics(reusable.collect()), "speedKph", 42.5); collections++;
        fresh.speed = null;
        absent(metrics(reusable.collect()), "speedKph"); collections++;
    }

    public static void main(String[] args) {
        sdkPresent = sdkField("STATISTIC_ELEC_PERCENTAGE") != null;
        check(args.length == 1 && args[0].equals(sdkPresent ? "with-sdk" : "no-sdk"), "fixture classpath mode matches requested test branch");
        contractAndUnits();
        socBranches();
        doorLockBranches();
        temperatureBounds();
        windowRulesAndMissing();
        tyreSelectionAndBounds();
        missingShortAndExceptions();
        badTypesAndSentinels();
        System.out.println("vehicle source contract: PASS (" + checks + " assertions; " + collections
                + " production collect calls; " + args[0] + "; API IDs/groups, SOC, locks, closures, units, errors)");
    }
}
