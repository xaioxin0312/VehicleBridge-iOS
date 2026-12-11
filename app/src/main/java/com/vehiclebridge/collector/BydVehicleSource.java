package com.vehiclebridge.collector;

import android.annotation.SuppressLint;
import android.content.Context;
import org.json.JSONArray;
import org.json.JSONObject;
import java.lang.reflect.Array;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.HashMap;
import java.util.Map;

/** Read-only reflection adapter for the BYD head-unit manager discovered in 1111.apk. */
public final class BydVehicleSource {
    private final Context context;
    private final Map<String, Integer> featureIds = new HashMap<>();
    private Object manager;
    private String initDiagnostic;

    // "auto" is an OEM system service recovered from the original BYD application.
    @SuppressLint("WrongConstant")
    public BydVehicleSource(Context context) {
        this.context = context.getApplicationContext();
        loadFeatureIds();
        try {
            manager = this.context.getSystemService("auto");
        } catch (Throwable t) {
            initDiagnostic = "getSystemService(auto): " + shortError(t);
        }
        if (manager == null && initDiagnostic == null) initDiagnostic = "BYDAutoManager unavailable";
    }

    public boolean isAvailable() { return manager != null; }

    public JSONObject collect() {
        JSONObject result = new JSONObject();
        JSONObject metrics = new JSONObject();
        JSONObject raw = new JSONObject();
        JSONArray diagnostics = new JSONArray();
        try {
            if (initDiagnostic != null) diagnostics.put(initDiagnostic);
            if (manager == null) {
                result.put("source", "demo");
                result.put("metrics", metrics);
                result.put("raw", raw);
                result.put("diagnostics", diagnostics);
                return result;
            }
            result.put("source", "byd");
            int[] acIds = new int[]{id("AC_POWER_STATE", 0x40400010), id("AC_TEMP_MAIN", 0x40400028), id("AC_TEMP_INSIDE", 0x3d800030), id("AC_TEMP_OUT", 0x40400038), id("AC_WIND_LEVEL", 0x4040001c), id("AC_CYCLE_MODE", 0x40400014), id("AC_VENTILATION_STATE", 0x4e60000a), id("AC_COMPRESSOR_MODE", 0x40400009), id("AC_WIND_MODE", 0x40400018), id("AC_QUICK_CLEAN_AIR", 0x3da00008), id("AC_DEFROST_FRONT_STATE", 0x40400016), id("AC_DEFROST_REAR_STATE", 0x43400031), id("AC_CTRL_MODE", 0x40400012), id("AC_TEMPCTRL_SEPARATE_STATE", 0x40400024)};
            int[] batteryIds = new int[]{id("BODYWORK_BATTERY_CAPACITY", 0x44500010), id("CHARGING_CHARGE_BATTERY_VOLT", 0x44400008), id("STATISTIC_HIGHEST_BATTERY_TEMP", 0x44700820), id("STATISTIC_LOWEST_BATTERY_TEMP", 0x44700810)};
            int[] bodyIds = new int[]{id("STATISTIC_ELEC_DRIVING_RANGE", 0x4a50203e), id("STATISTIC_FUEL_PERCENTAGE", 0x4a507040), id("STATISTIC_FUEL_DRIVING_RANGE", 0x4a504038), id("STATISTIC_TOTAL_MILEAGE", 0x4a502010), id("STATISTIC_MILEAGE_EV", 0x4a504024), id("STATISTIC_MILEAGE_HEV", 0x4a504010), id("GEARBOX_EPB_STATE", 0x21800011), id("CHARGING_CHARGER_CONNECT_STATE", 0x0550000d), id("DOOR_LOCK_COMMAND_AREA_LEFT_FRONT", 0x39400034), id("STATISTIC_REMAINING_BATTERY_POWER", 0x44700028), id("OTA_LF_DOOR_LOCK", 0x40700008)};
            int[] speedIds = new int[]{id("SPEED_AUTO_SPEED", 0x12100008), id("SPEED_ACCELERATOR_DEPTH_10D", 0x10d00030), id("BODYWORK_STEERING_WHEEL_ANGEL", 0x11f00008), id("STATISTIC_ELEC_PERCENTAGE", 0x4a505038), id("CHARGING_CHARGE_CURRENT", 0x44400018)};

            int[] ac = readInts(0, acIds, "AC", diagnostics);
            int[] battery = readInts(0, batteryIds, "battery", diagnostics);
            int[] body = readInts(0, bodyIds, "body", diagnostics);
            float[] speed = readFloats(0, speedIds, diagnostics);
            putArray(raw, "ac", ac); putArray(raw, "battery", battery); putArray(raw, "body", body); putArray(raw, "speed", speed);

            putInt(metrics, "acPowerState", normalized(at(ac, 0)));
            // Haiou adds 17 only under a runtime setting we have not established.
            putInt(metrics, "acTempRaw", normalized(at(ac, 1)));
            if (normalized(at(ac, 1)) != null) diagnostics.put("AC set-point Celsius awaits runtime Haiou/model confirmation; acTempRaw retained");
            putInt(metrics, "insideTempC", temperature(at(ac, 2)));
            putInt(metrics, "outsideTempC", outsideTemperature(at(ac, 3)));
            String[] acFields = {"acWindLevel", "acCycleMode", "acVentilationState", "acCompressorMode", "acWindMode", "acAirCleanState", "acFrontDefrostState", "acRearDefrostState", "acControlMode", "acSeparateTemperatureState"};
            for (int i = 0; i < acFields.length; i++) putInt(metrics, acFields[i], normalized(at(ac, i + 4)));
            putInt(metrics, "batteryCapacityAh", nonNegative(at(battery, 0)));
            putInt(metrics, "chargeVoltageV", nonNegative(at(battery, 1)));
            putInt(metrics, "batteryHighTempC", validTemp(at(battery, 2)) ? at(battery, 2) - 40 : null);
            putInt(metrics, "batteryLowTempC", validTemp(at(battery, 3)) ? at(battery, 3) - 40 : null);
            putInt(metrics, "batteryRangeKm", normalized(at(body, 0)));
            putInt(metrics, "fuelPct", normalized(at(body, 1)));
            putInt(metrics, "fuelRangeKm", normalized(at(body, 2)));
            putInt(metrics, "totalMileageKmRaw", normalized(at(body, 3)));
            putInt(metrics, "evMileageRaw", normalized(at(body, 4)));
            putInt(metrics, "hevMileageRaw", normalized(at(body, 5)));
            putInt(metrics, "epbState", normalized(at(body, 6)));
            putInt(metrics, "chargerConnected", normalized(at(body, 7)));
            putInt(metrics, "doorLockFrontLeft", normalized(at(body, 8)));
            Integer otaLock = normalized(at(body, 10));
            Integer commandLock = normalized(at(body, 8));
            // 1111's p3/m.i keeps 2 from either source, otherwise the OTA value.
            putInt(metrics, "doorLock", Integer.valueOf(2).equals(commandLock) ? commandLock : otaLock);
            putFloat(metrics, "speedKph", physicalFloat(at(speed, 0)));
            putFloat(metrics, "acceleratorRaw", physicalFloat(at(speed, 1)));
            putFloat(metrics, "steeringAngleDeg", physicalFloat(at(speed, 2)));
            putFloat(metrics, "chargeCurrentA", physicalFloat(at(speed, 4)));

            // v3/k.B(): group 1014 reads ELEC_PERCENTAGE, not REMAINING_BATTERY_POWER.
            Float directSoc = readFloat(1014, id("STATISTIC_ELEC_PERCENTAGE", 0x4a505038), diagnostics);
            raw.put("socPercentDirect", directSoc == null || Float.isNaN(directSoc) || Float.isInfinite(directSoc) ? JSONObject.NULL : directSoc);
            Integer remaining = normalized(at(body, 9));
            Float soc = validSoc(directSoc) ? directSoc : null;
            if (remaining != null && remaining > 0 && remaining < 1001) {
                soc = remaining * 0.1f;
                if (validSoc(directSoc)) {
                    float delta = directSoc - soc;
                    if (delta > 1.0f) soc += (int) delta;
                }
            }
            if (validSoc(soc)) metrics.put("socPct", soc);
            else diagnostics.put("SOC unavailable; getDouble(1014, STATISTIC_ELEC_PERCENTAGE) and body remaining encoding checked");
            collectClosures(metrics, raw, diagnostics);
            collectTyres(metrics, raw, diagnostics);
            diagnostics.put("Mileage scaling awaits runtime SDK/model confirmation; raw mileage fields retained");
            diagnostics.put("featureIds=" + featureIds.size());
            if (ac == null) diagnostics.put("getIntArray AC failed");
            if (battery == null) diagnostics.put("getIntArray battery failed");
            if (body == null) diagnostics.put("getIntArray body failed");
            if (speed == null) diagnostics.put("getDoubleArray speed failed");
        } catch (Throwable t) {
            diagnostics.put("collector exception: " + shortError(t));
        }
        try { result.put("metrics", metrics); result.put("raw", raw); result.put("diagnostics", diagnostics); } catch (Exception ignored) {}
        return result;
    }

    private void collectClosures(JSONObject metrics, JSONObject raw, JSONArray diagnostics) throws Exception {
        // v3/k.n1(): group 0; only the four side windows use g.b() quantization.
        int[] ids = {
                id("BODYWORK_WINDOW_LEFT_FRONT_PERCENT", 0x38800018),
                id("BODYWORK_WINDOW_RIGHT_FRONT_PERCENT", 0x4b900010),
                id("BODYWORK_WINDOW_LEFT_REAR_PERCENT", 0x38800020),
                id("BODYWORK_WINDOW_RIGHT_REAR_PERCENT", 0x4b900018),
                id("BODYWORK_MOON_ROOF_OPEN_PERCENT", 0x41a00008),
                id("BODYWORK_SUNSHADE_PANEL_PERCENT", 0x41a00010),
                id("BODYWORK_LEFT_HAND_FRONT_DOOR", 0x29400008),
                id("BODYWORK_RIGHT_HAND_FRONT_DOOR", 0x2940000a),
                id("BODYWORK_LEFT_HAND_REAR_DOOR", 0x2940000c),
                id("BODYWORK_RIGHT_HAND_REAR_DOOR", 0x2940000e),
                id("BODYWORK_HOOD", 0x2940001c),
                id("BODYWORK_LUGGAGE_DOOR", 0x2940001a),
                id("BODYWORK_FUEL_TANK_CAP", 0x4fb00016),
                id("PANORAMA_APA_STATE", 0x13400008)
        };
        int[] values = readInts(0, ids, "closures", diagnostics);
        putArray(raw, "closures", values);
        Integer first = normalized(at(values, 0));
        // The original consumer gates this complete block on the LF window read.
        if (first == null || first == 255) {
            diagnostics.put("Closures unavailable; LF window validity gate failed");
            return;
        }
        String[] windows = {"windowLfPct", "windowRfPct", "windowLrPct", "windowRrPct"};
        for (int i = 0; i < windows.length; i++) {
            Integer value = windowPercent(at(values, i));
            putInt(metrics, windows[i], value);
            if (value == null) diagnostics.put(windows[i] + " unavailable; raw closure value retained");
        }
        // Moon roof / sunshade and door enums are not side-window percentages.
        String[] states = {"windowMoonRaw", "windowSunRaw", "doorLfState", "doorRfState",
                "doorLrState", "doorRrState", "hoodState", "tailgateState", "fuelCapState", "apaState"};
        for (int i = 0; i < states.length; i++) putInt(metrics, states[i], normalized(at(values, i + 4)));
    }

    private void collectTyres(JSONObject metrics, JSONObject raw, JSONArray diagnostics) throws Exception {
        // v3/k.m1(): the first four IDs are fixed, even when SDK fields exist.
        int[] ids = new int[12];
        ids[0] = 0x99000124; ids[1] = 0x99000128; ids[2] = 0x9900012c; ids[3] = 0x99000130;
        String[] names = {"INSTRUMENT_2IN1_LF_TYRE_TEMPERATURE", "INSTRUMENT_2IN1_RF_TYRE_TEMPERATURE",
                "INSTRUMENT_2IN1_LB_TYRE_TEMPERATURE", "INSTRUMENT_2IN1_RB_TYRE_TEMPERATURE",
                "INSTRUMENT_2IN1_LF_TYRE_PRESSURE", "INSTRUMENT_2IN1_RF_TYRE_PRESSURE",
                "INSTRUMENT_2IN1_LB_TYRE_PRESSURE", "INSTRUMENT_2IN1_RB_TYRE_PRESSURE"};
        int count = 4;
        for (int i = 0; i < names.length; i++) {
            Integer value = featureIds.get(names[i]);
            // Missing or zero runtime IDs have no evidence-backed nonzero fallback.
            if (value == null || value == 0 || normalized(value) == null) {
                diagnostics.put("Tyre feature ID unavailable: " + names[i]);
            } else {
                ids[i + 4] = value;
                count++;
            }
        }
        int[] readIds = new int[count];
        int next = 0;
        for (int value : ids) if (value != 0) readIds[next++] = value;
        int[] readings = readInts(1007, readIds, "tyres", diagnostics);
        // Preserve the original 12 logical slots; never turn an unqueried ID into a zero reading.
        Integer[] values = new Integer[ids.length];
        next = 0;
        for (int i = 0; i < ids.length; i++) if (ids[i] != 0) values[i] = at(readings, next++);
        putArray(raw, "tyreFeatureIds", ids);
        putArray(raw, "tyres", values);
        String[] wheels = {"lf", "rf", "lb", "rb"};
        for (int i = 0; i < wheels.length; i++) {
            // Only an actual primary zero selects the alternate; a nonzero error never does.
            Integer pressure = Integer.valueOf(0).equals(values[i]) ? values[i + 8] : values[i];
            pressure = normalized(pressure);
            if (pressure != null && pressure > 0 && pressure < 400) {
                putInt(metrics, wheels[i] + "TyrePressureKpa", pressure);
            } else diagnostics.put(wheels[i] + " tyre pressure unavailable; raw kPa retained");
            Integer temperature = normalized(values[i + 4]);
            if (temperature != null && temperature > -40 && temperature < 150) {
                putInt(metrics, wheels[i] + "TyreTempC", temperature);
            } else if (ids[i + 4] != 0) diagnostics.put(wheels[i] + " tyre temperature unavailable; raw Celsius retained");
        }
    }

    private void loadFeatureIds() {
        String[] names = {"android.hardware.bydauto.BYDAutoFeatureIds", "android.hardware.bydauto.BYDAutoFeatureIds$Ac"};
        for (String name : names) {
            try {
                Class<?> c = Class.forName(name);
                for (Field f : c.getFields()) {
                    if (f.getType() == int.class) featureIds.put(f.getName(), f.getInt(null));
                }
            } catch (Throwable ignored) { }
        }
    }

    private int id(String name, int fallback) { Integer value = featureIds.get(name); return value == null ? fallback : value; }

    private int[] readInts(int group, int[] ids, String label, JSONArray diagnostics) {
        try {
            Object value = invoke("getIntArray", new Class<?>[]{int.class, int[].class}, group, ids);
            if (value instanceof int[]) {
                int[] readings = (int[]) value;
                if (readings.length != ids.length) diagnostics.put("getIntArray " + label + ": expected " + ids.length + " values, got " + readings.length);
                return readings;
            }
            diagnostics.put("getIntArray " + label + ": unexpected result " + valueType(value));
        } catch (Throwable t) { diagnostics.put("getIntArray " + label + ": " + shortError(t)); }
        return null;
    }

    private float[] readFloats(int group, int[] ids, JSONArray diagnostics) {
        try {
            Object value = invoke("getDoubleArray", new Class<?>[]{int.class, int[].class}, group, ids);
            if (value instanceof float[]) {
                float[] readings = (float[]) value;
                if (readings.length != ids.length) diagnostics.put("getDoubleArray speed: expected " + ids.length + " values, got " + readings.length);
                return readings;
            }
            if (value instanceof double[]) {
                double[] d = (double[]) value;
                float[] f = new float[d.length];
                for (int i = 0; i < d.length; i++) f[i] = (float) d[i];
                if (d.length != ids.length) diagnostics.put("getDoubleArray speed: expected " + ids.length + " values, got " + d.length);
                return f;
            }
            diagnostics.put("getDoubleArray speed: unexpected result " + valueType(value));
        } catch (Throwable t) { diagnostics.put("getDoubleArray speed: " + shortError(t)); }
        return null;
    }

    private Float readFloat(int group, int id, JSONArray diagnostics) {
        try {
            Object value = invoke("getDouble", new Class<?>[]{int.class, int.class}, group, id);
            if (value instanceof Number) return ((Number)value).floatValue();
            diagnostics.put("getDouble SOC: unexpected result " + valueType(value));
        } catch (Throwable t) { diagnostics.put("getDouble SOC: " + shortError(t)); }
        return null;
    }

    private static String valueType(Object value) { return value == null ? "null" : value.getClass().getName(); }

    private Object invoke(String name, Class<?>[] types, Object... args) throws Exception {
        Method m;
        try { m = manager.getClass().getMethod(name, types); }
        catch (NoSuchMethodException e) { m = manager.getClass().getDeclaredMethod(name, types); }
        m.setAccessible(true);
        return m.invoke(manager, args);
    }

    private static Integer at(int[] a, int i) { return a != null && i < a.length ? a[i] : null; }
    private static Float at(float[] a, int i) { return a != null && i < a.length ? a[i] : null; }
    private static boolean validTemp(Integer v) { return v != null && v >= 0 && v <= 200; }
    private static Integer temperature(Integer v) { v = normalized(v); return v != null && v > -50 && v < 190 ? v : null; }
    private static Integer outsideTemperature(Integer v) { v = normalized(v); return v != null && v != -128 ? v : null; }
    private static boolean validSoc(Float v) { return v != null && !Float.isNaN(v) && !Float.isInfinite(v) && v >= 0 && v <= 100; }
    private static Integer normalized(Integer v) { return v == null || v == -10011 || v == -10013 || v == 65535 || v == -99999 ? null : v; }
    private static Integer nonNegative(Integer v) { v = normalized(v); return v != null && v >= 0 ? v : null; }
    private static Float physicalFloat(Float v) {
        return v == null || Float.isNaN(v) || Float.isInfinite(v) || v == -10011f || v == -10013f
                || v == 65535f || v == -99999f || v == -2147482624f ? null : v;
    }
    private static Integer windowPercent(Integer v) {
        v = normalized(v);
        if (v == null || v < 0 || v > 100) return null;
        return v < 6 ? 0 : v > 94 ? 100 : v;
    }
    private static void putInt(JSONObject o, String k, Integer v) throws Exception { if (v != null) o.put(k, v); }
    private static void putFloat(JSONObject o, String k, Float v) throws Exception { if (v != null && !Float.isNaN(v) && !Float.isInfinite(v)) o.put(k, v); }

    private static void putArray(JSONObject o, String key, Object array) throws Exception {
        if (array == null) return;
        JSONArray out = new JSONArray(); int n = Array.getLength(array);
        for (int i=0;i<n;i++) {
            Object value = Array.get(array, i);
            if ((value instanceof Float && (Float.isNaN((Float)value) || Float.isInfinite((Float)value)))
                    || (value instanceof Double && (Double.isNaN((Double)value) || Double.isInfinite((Double)value)))) {
                out.put(JSONObject.NULL);
            } else out.put(value);
        }
        o.put(key, out);
    }
    private static String shortError(Throwable t) {
        while (t instanceof java.lang.reflect.InvocationTargetException && t.getCause() != null) t = t.getCause();
        String s = t.getClass().getSimpleName() + ": " + String.valueOf(t.getMessage());
        return s.length() > 220 ? s.substring(0, 220) : s;
    }
}
