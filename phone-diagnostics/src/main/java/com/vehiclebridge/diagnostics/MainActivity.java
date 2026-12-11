package com.vehiclebridge.diagnostics;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanRecord;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.ContentResolver;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.location.LocationManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelUuid;
import android.os.SystemClock;
import android.provider.Settings;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.OutputStream;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Foreground, read-only GATT discovery. No key import, characteristic reads or writes. */
@SuppressLint("MissingPermission") // Each entry point validates permissions; callbacks handle revocation.
public final class MainActivity extends Activity {
    private static final int REQUEST_PERMISSIONS = 10;
    private static final int EXPORT_DOCUMENT = 11;
    private static final String REF_SERVICE = "42594420-4155-544f-e0a9-e50e24dcca9e";
    private static final String REF_WRITE = "42590002-4155-544f-e0a9-e50e24dcca9e";
    private static final String REF_NOTIFY = "42590003-4155-544f-e0a9-e50e24dcca9e";
    private static final ExecutorService EXPORT_IO = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final LinkedHashMap<String, SeenDevice> devices = new LinkedHashMap<>();
    private final List<String> events = new ArrayList<>();
    private TextView status;
    private TextView reportView;
    private LinearLayout deviceList;
    private BluetoothAdapter adapter;
    private BluetoothLeScanner scanner;
    private ScanCallback scanCallback;
    private BluetoothGatt activeGatt;
    private Runnable scanDeadline;
    private Runnable connectionDeadline;
    private int scanGeneration;
    private int connectionGeneration;
    private boolean foreground;
    private boolean destroyed;
    private SeenDevice selected;
    private JSONObject lastProfile;
    private String exportSnapshot;
    private static boolean exportWriteInProgress;
    private static String exportResultMessage;
    private static WeakReference<MainActivity> foregroundActivity = new WeakReference<>(null);
    private long profileCapturedAtMs;
    private long connectionStartedAtMs;
    private boolean changed;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        if (state != null) exportSnapshot = state.getString("pendingExportSnapshot");
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        int p = (int) (16 * getResources().getDisplayMetrics().density);
        page.setPadding(p, p, p, p);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(page);
        setContentView(scroll);
        scroll.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                android.graphics.Insets bars = insets.getInsets(
                        android.view.WindowInsets.Type.systemBars()
                                | android.view.WindowInsets.Type.displayCutout());
                page.setPadding(p + bars.left, p + bars.top, p + bars.right, p + bars.bottom);
            } else {
                page.setPadding(p + insets.getSystemWindowInsetLeft(),
                        p + insets.getSystemWindowInsetTop(),
                        p + insets.getSystemWindowInsetRight(),
                        p + insets.getSystemWindowInsetBottom());
            }
            return insets;
        });
        scroll.requestApplyInsets();
        TextView title = new TextView(this);
        title.setText("VehicleBridge 手机蓝牙诊断 0.1.0");
        title.setTextSize(22);
        page.addView(title);
        TextView info = new TextView(this);
        info.setText("安装在 Android 手机上，在自己的车辆旁使用。\n本版只记录广播、RSSI 和 GATT 服务/特征清单；没有开关锁指令、账号登录或密钥导入。\n扫描结果先按名称和信号筛选，再由你选择设备。仅凭名称或 UUID 仍不足以证明数字钥匙兼容。");
        page.addView(info);
        button(page, "打开独立前台数字钥匙页", v -> startActivity(new Intent(this, DigitalKeyActivity.class)));
        button(page, "1. 扫描附近蓝牙（15 秒）", v -> startScan());
        button(page, "停止扫描 / 断开诊断", v -> {
            stopScan();
            closeGatt();
            event("已停止当前诊断");
        });
        button(page, "2. 导出所选设备诊断 JSON", v -> exportReport());
        button(page, "清除本次记录", v -> clearRecords());
        status = new TextView(this);
        status.setTextSize(16);
        page.addView(status);
        TextView listTitle = new TextView(this);
        listTitle.setText("附近设备（点选后仅发现服务）");
        page.addView(listTitle);
        deviceList = new LinearLayout(this);
        deviceList.setOrientation(LinearLayout.VERTICAL);
        page.addView(deviceList);
        reportView = new TextView(this);
        reportView.setTextIsSelectable(true);
        page.addView(reportView);
        BluetoothManager manager = (BluetoothManager) getSystemService(BLUETOOTH_SERVICE);
        adapter = manager == null ? null : manager.getAdapter();
        event("准备就绪。可先在原厂 App 确认蓝牙钥匙有效，再返回本工具扫描。");
    }

    private void button(LinearLayout parent, String label, View.OnClickListener action) {
        Button b = new Button(this);
        b.setText(label);
        b.setOnClickListener(action);
        parent.addView(b);
    }

    @Override protected void onStart() {
        super.onStart();
        foreground = true;
        foregroundActivity = new WeakReference<>(this);
        if (exportResultMessage != null) {
            String message = exportResultMessage;
            exportResultMessage = null;
            event(message);
        } else if (exportWriteInProgress) {
            event("正在后台保存诊断文件，请等待保存结果。");
        }
        main.post(refresh);
    }

    @Override protected void onSaveInstanceState(Bundle state) {
        if (exportSnapshot != null) state.putString("pendingExportSnapshot", exportSnapshot);
        super.onSaveInstanceState(state);
    }

    @Override protected void onStop() {
        foreground = false;
        if (foregroundActivity.get() == this) foregroundActivity.clear();
        stopScan();
        closeGatt();
        main.removeCallbacks(refresh);
        super.onStop();
    }

    @Override protected void onDestroy() {
        destroyed = true;
        main.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            if (!foreground || destroyed) return;
            if (changed) render();
            main.postDelayed(this, 750);
        }
    };

    private boolean checkReady(boolean request) {
        if (adapter == null) {
            event("手机未提供 BLE 适配器");
            return false;
        }
        List<String> missing = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31) {
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) != PackageManager.PERMISSION_GRANTED) {
                missing.add(Manifest.permission.BLUETOOTH_SCAN);
            }
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
                missing.add(Manifest.permission.BLUETOOTH_CONNECT);
            }
            boolean fineGranted = checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)
                    == PackageManager.PERMISSION_GRANTED;
            boolean coarseGranted = checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
                    == PackageManager.PERMISSION_GRANTED;
            if (!fineGranted || !coarseGranted) {
                // Android 12 permission dialogs may ignore FINE by itself. Request the pair together.
                missing.add(Manifest.permission.ACCESS_COARSE_LOCATION);
                missing.add(Manifest.permission.ACCESS_FINE_LOCATION);
            }
        } else {
            if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                missing.add(Manifest.permission.ACCESS_COARSE_LOCATION);
            }
            if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                missing.add(Manifest.permission.ACCESS_FINE_LOCATION);
            }
        }
        if (!missing.isEmpty()) {
            if (request) requestPermissions(missing.toArray(new String[0]), REQUEST_PERMISSIONS);
            else event("请先授予附近设备和精确位置权限，再重新扫描。");
            return false;
        }
        try {
            if (!adapter.isEnabled()) {
                event("请打开手机蓝牙后重新扫描。");
                startActivity(new Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE));
                return false;
            }
            LocationManager lm = (LocationManager) getSystemService(LOCATION_SERVICE);
            boolean locationOn = lm != null && (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
                    || lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER));
            if (!locationOn) {
                event("扫描需要系统位置服务开启；本应用没有联网权限，也不采集地理坐标。");
                startActivity(new Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS));
                return false;
            }
        } catch (SecurityException e) {
            event("权限已变化，请重新进入应用并授予权限。");
            return false;
        }
        return true;
    }

    @Override public void onRequestPermissionsResult(int request, String[] ps, int[] results) {
        super.onRequestPermissionsResult(request, ps, results);
        if (request == REQUEST_PERMISSIONS) {
            event("权限选择已保存。点击扫描继续；若未授予精确位置，先到系统设置修改。");
        }
    }

    private void startScan() {
        if (!foreground || !checkReady(true)) return;
        stopScan();
        closeGatt();
        devices.clear();
        events.clear();
        selected = null;
        lastProfile = null;
        profileCapturedAtMs = 0;
        connectionStartedAtMs = 0;
        final int ticket = ++scanGeneration;
        try {
            scanner = adapter.getBluetoothLeScanner();
            if (scanner == null) {
                event("扫描器尚未就绪，请稍后再试。");
                return;
            }
            scanCallback = new ScanCallback() {
                @Override public void onScanResult(int type, ScanResult result) {
                    main.post(() -> record(ticket, result));
                }
                @Override public void onBatchScanResults(List<ScanResult> results) {
                    main.post(() -> {
                        for (ScanResult result : results) record(ticket, result);
                    });
                }
                @Override public void onScanFailed(int code) {
                    main.post(() -> {
                        if (ticket != scanGeneration || destroyed) return;
                        stopScan();
                        event("扫描失败，系统错误码 " + code + "。可稍后再扫，避免短时间频繁启动。");
                    });
                }
            };
            scanner.startScan(null, new ScanSettings.Builder()
                    .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                    .setReportDelay(0).build(), scanCallback);
            scanDeadline = () -> {
                if (ticket != scanGeneration) return;
                stopScan();
                event("扫描结束，发现 " + devices.size() + " 个设备。点选车辆候选设备发现服务。");
            };
            main.postDelayed(scanDeadline, 15000);
            event("正在扫描 15 秒；可先退出原厂 App 的钥匙页，减少连接占用。");
        } catch (SecurityException | IllegalStateException e) {
            stopScan();
            event("扫描启动失败：" + e.getClass().getSimpleName());
        }
    }

    private void record(int ticket, ScanResult result) {
        if (destroyed || !foreground || ticket != scanGeneration || scanCallback == null) return;
        // Android uses 127 for unavailable RSSI. Do not count it as a valid strong observation.
        int rssi = result.getRssi();
        if (rssi >= 0 || rssi < -126) return;
        try {
            String address = result.getDevice().getAddress();
            SeenDevice item = devices.get(address);
            if (item == null) {
                if (devices.size() >= 64) return;
                item = new SeenDevice(result.getDevice(), address);
                devices.put(address, item);
            }
            item.observe(result);
            changed = true;
        } catch (SecurityException ignored) {
            stopScan();
            event("扫描期间权限发生变化，已停止。");
        }
    }

    private void stopScan() {
        ++scanGeneration;
        if (scanDeadline != null) main.removeCallbacks(scanDeadline);
        scanDeadline = null;
        ScanCallback old = scanCallback;
        scanCallback = null;
        BluetoothLeScanner oldScanner = scanner;
        scanner = null;
        if (old != null && oldScanner != null) {
            try { oldScanner.stopScan(old); }
            catch (SecurityException | IllegalStateException ignored) { }
        }
    }

    private void choose(SeenDevice item) {
        if (!foreground || !checkReady(false)) return;
        new AlertDialog.Builder(this).setTitle("发现所选设备的服务")
                .setMessage(item.name + "\n" + item.address
                        + "\n仅建立临时 GATT 连接并读取服务/特征清单，不读取特征值，不写入指令或通知描述符。")
                .setPositiveButton("发现服务", (dialog, which) -> connect(item))
                .setNegativeButton("返回", null).show();
    }

    private void connect(SeenDevice item) {
        if (!foreground || !checkReady(false)) return;
        stopScan();
        closeGatt();
        selected = item;
        lastProfile = null;
        events.clear();
        profileCapturedAtMs = 0;
        connectionStartedAtMs = System.currentTimeMillis();
        final int ticket = ++connectionGeneration;
        event("正在连接 " + item.name + " 并发现服务（20 秒超时）");
        try {
            BluetoothGattCallback callback = new BluetoothGattCallback() {
                @Override public void onConnectionStateChange(BluetoothGatt gatt, int code, int state) {
                    main.post(() -> {
                        if (!isCurrent(ticket, gatt)) return;
                        if (code != BluetoothGatt.GATT_SUCCESS) {
                            event("GATT 连接错误 status=" + code + "；这是连接结果，不代表钥匙兼容性。");
                            closeGatt();
                        } else if (state == BluetoothProfile.STATE_CONNECTED) {
                            try {
                                if (!gatt.discoverServices()) {
                                    event("系统未接受服务发现请求");
                                    closeGatt();
                                }
                            } catch (SecurityException e) {
                                event("服务发现权限已变化");
                                closeGatt();
                            }
                        } else if (state == BluetoothProfile.STATE_DISCONNECTED) {
                            event("诊断连接已断开；未产生车辆锁态结论。");
                            closeGatt();
                        }
                    });
                }
                @Override public void onServicesDiscovered(BluetoothGatt gatt, int code) {
                    main.post(() -> {
                        if (!isCurrent(ticket, gatt)) return;
                        if (code != BluetoothGatt.GATT_SUCCESS) {
                            event("服务发现失败 status=" + code);
                        } else {
                            try {
                                lastProfile = profile(gatt.getServices());
                                profileCapturedAtMs = System.currentTimeMillis();
                                event("服务清单已记录，共 " + gatt.getServices().size()
                                        + " 项。连接即将关闭；现在可导出诊断 JSON。");
                            } catch (JSONException | SecurityException e) {
                                event("服务清单整理失败：" + e.getClass().getSimpleName());
                            }
                        }
                        closeGatt();
                        render();
                    });
                }
            };
            activeGatt = item.device.connectGatt(this, false, callback, BluetoothDevice.TRANSPORT_LE);
            if (activeGatt == null) {
                event("系统未创建 GATT 连接");
                return;
            }
            connectionDeadline = () -> {
                if (ticket != connectionGeneration || activeGatt == null) return;
                event("连接或服务发现已超时；可关闭原厂钥匙页后重试一次。");
                closeGatt();
            };
            main.postDelayed(connectionDeadline, 20000);
        } catch (SecurityException | IllegalArgumentException | IllegalStateException e) {
            closeGatt();
            event("GATT 启动失败：" + e.getClass().getSimpleName());
        }
    }

    private boolean isCurrent(int ticket, BluetoothGatt gatt) {
        if (!destroyed && foreground && ticket == connectionGeneration && activeGatt == gatt) return true;
        // This is an old callback. Its session was already closed on the main thread.
        return false;
    }

    private void closeGatt() {
        ++connectionGeneration;
        if (connectionDeadline != null) main.removeCallbacks(connectionDeadline);
        connectionDeadline = null;
        BluetoothGatt old = activeGatt;
        activeGatt = null;
        if (old != null) {
            try { old.disconnect(); } catch (SecurityException ignored) { }
            try { old.close(); } catch (SecurityException ignored) { }
        }
    }

    private JSONObject profile(List<BluetoothGattService> services) throws JSONException {
        JSONObject result = new JSONObject();
        JSONArray serviceList = new JSONArray();
        boolean refShape = false;
        for (BluetoothGattService service : services) {
            JSONObject s = new JSONObject();
            s.put("uuid", service.getUuid().toString());
            s.put("type", service.getType());
            s.put("instanceId", service.getInstanceId());
            JSONArray chars = new JSONArray();
            boolean hasWrite = false;
            boolean hasNotify = false;
            for (BluetoothGattCharacteristic ch : service.getCharacteristics()) {
                JSONObject c = new JSONObject();
                c.put("uuid", ch.getUuid().toString());
                c.put("instanceId", ch.getInstanceId());
                c.put("properties", ch.getProperties());
                c.put("propertyNames", properties(ch.getProperties()));
                JSONArray desc = new JSONArray();
                for (BluetoothGattDescriptor d : ch.getDescriptors()) desc.put(d.getUuid().toString());
                c.put("descriptors", desc);
                chars.put(c);
                if (ch.getUuid().toString().equals(REF_WRITE)) {
                    hasWrite = (ch.getProperties() & (BluetoothGattCharacteristic.PROPERTY_WRITE
                            | BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE)) != 0;
                }
                if (ch.getUuid().toString().equals(REF_NOTIFY)) {
                    hasNotify = (ch.getProperties() & (BluetoothGattCharacteristic.PROPERTY_NOTIFY
                            | BluetoothGattCharacteristic.PROPERTY_INDICATE)) != 0;
                }
            }
            s.put("characteristics", chars);
            serviceList.put(s);
            if (service.getUuid().toString().equals(REF_SERVICE) && hasWrite && hasNotify) refShape = true;
        }
        result.put("services", serviceList);
        result.put("referenceGattShapeObserved", refShape);
        result.put("protocolConclusion", "not_determined_by_gatt_discovery");
        result.put("credentialAvailable", false);
        result.put("authenticationAttempted", false);
        result.put("controlCommandSent", false);
        result.put("vehicleLockState", "unknown");
        return result;
    }

    private JSONArray properties(int p) {
        JSONArray names = new JSONArray();
        if ((p & 1) != 0) names.put("BROADCAST");
        if ((p & 2) != 0) names.put("READ");
        if ((p & 4) != 0) names.put("WRITE_NO_RESPONSE");
        if ((p & 8) != 0) names.put("WRITE");
        if ((p & 16) != 0) names.put("NOTIFY");
        if ((p & 32) != 0) names.put("INDICATE");
        if ((p & 64) != 0) names.put("SIGNED_WRITE");
        if ((p & 128) != 0) names.put("EXTENDED_PROPS");
        return names;
    }

    private JSONObject report() throws JSONException {
        JSONObject r = new JSONObject();
        r.put("schema", "vehiclebridge/ble-diagnostic/1");
        r.put("appVersion", "0.1.0");
        r.put("capturedAtUnixMs", profileCapturedAtMs > 0 ? (Object) profileCapturedAtMs : JSONObject.NULL);
        r.put("connectionStartedAtUnixMs", connectionStartedAtMs);
        r.put("reportCreatedAtUnixMs", System.currentTimeMillis());
        r.put("androidApi", Build.VERSION.SDK_INT);
        r.put("phoneModel", Build.MANUFACTURER + " " + Build.MODEL);
        r.put("vehicleReportedByOwner", "2021 Song PLUS DM-i; OEM BLE key works offline");
        r.put("vehicleIdentityVerified", false);
        r.put("readOnly", true);
        r.put("nearbyDevicesExcluded", true);
        if (selected != null) r.put("selectedDevice", selected.json());
        if (lastProfile != null) r.put("gatt", lastProfile);
        r.put("events", new JSONArray(events));
        return r;
    }

    private void exportReport() {
        if (exportSnapshot != null || exportWriteInProgress) {
            event("已有诊断导出正在进行，请先完成系统保存操作。");
            return;
        }
        if (selected == null || lastProfile == null) {
            event("先点选设备完成服务发现，再导出完整诊断。");
            return;
        }
        try {
            JSONObject snapshot = report();
            snapshot.put("exportRequestedAtUnixMs", System.currentTimeMillis());
            exportSnapshot = snapshot.toString(2);
            Intent intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            intent.setType("application/json");
            intent.putExtra(Intent.EXTRA_TITLE, "VehicleBridge-BLE-diagnostic.json");
            startActivityForResult(intent, EXPORT_DOCUMENT);
        } catch (JSONException | android.content.ActivityNotFoundException e) {
            exportSnapshot = null;
            event("导出启动失败：" + e.getClass().getSimpleName());
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != EXPORT_DOCUMENT) return;
        final String snapshot = exportSnapshot;
        exportSnapshot = null;
        if (result != RESULT_OK || data == null || data.getData() == null) return;
        if (snapshot == null) {
            event("待保存的诊断快照已丢失，请重新发现服务后导出。");
            return;
        }
        final Uri uri = data.getData();
        final ContentResolver resolver = getApplicationContext().getContentResolver();
        final Handler completion = new Handler(Looper.getMainLooper());
        exportWriteInProgress = true;
        event("正在后台保存诊断文件，请等待保存结果。");
        EXPORT_IO.execute(() -> {
            String outcome;
            try (OutputStream stream = resolver.openOutputStream(uri, "wt")) {
                if (stream == null) throw new java.io.IOException("Missing output stream");
                stream.write(snapshot.getBytes(StandardCharsets.UTF_8));
                stream.flush();
                outcome = "诊断已保存到你选择的位置。文件含所选设备地址，可提供此文件继续适配。";
            } catch (java.io.IOException | RuntimeException e) {
                outcome = "诊断保存失败：" + e.getClass().getSimpleName();
            }
            final String message = outcome;
            completion.post(() -> {
                exportWriteInProgress = false;
                MainActivity current = foregroundActivity.get();
                if (current != null && !current.destroyed && current.foreground) {
                    current.event(message);
                } else {
                    exportResultMessage = message;
                }
            });
        });
    }

    private void clearRecords() {
        stopScan();
        closeGatt();
        devices.clear();
        events.clear();
        selected = null;
        lastProfile = null;
        profileCapturedAtMs = 0;
        connectionStartedAtMs = 0;
        exportSnapshot = null;
        event("本次内存记录已清除；你已导出的文件仍保存在原位置。");
        render();
    }

    private void event(String text) {
        if (destroyed) return;
        status.setText(text);
        if (events.size() >= 40) events.remove(0);
        events.add(text);
        changed = true;
    }

    private void render() {
        changed = false;
        deviceList.removeAllViews();
        List<SeenDevice> sorted = new ArrayList<>(devices.values());
        sorted.sort((a, b) -> Integer.compare(b.rssi, a.rssi));
        for (SeenDevice d : sorted) {
            button(deviceList, d.name + "\n" + d.address + " | " + d.rssi
                    + " dBm | " + d.count + " 次", v -> choose(d));
        }
        if (lastProfile != null && selected != null) {
            try {
                reportView.setText("所选设备：" + selected.name + "\n"
                        + "GATT 形状只用于筛选协议，不代表认证或开锁已完成。\n" + report().toString(2));
            } catch (JSONException e) {
                reportView.setText("诊断格式错误");
            }
        } else {
            reportView.setText(selected == null ? "尚未选择诊断设备。" : "所选：" + selected.name + "；等待服务清单。");
        }
    }

    private static final class SeenDevice {
        final BluetoothDevice device;
        final String address;
        String name = "未广播名称";
        int rssi;
        int min = 0;
        int max = -127;
        long sum;
        int count;
        long lastSeenMs;
        JSONArray serviceUuids = new JSONArray();
        JSONArray manufacturerIds = new JSONArray();
        SeenDevice(BluetoothDevice d, String a) { device = d; address = a; }
        void observe(ScanResult result) {
            rssi = result.getRssi();
            min = Math.min(min, rssi);
            max = Math.max(max, rssi);
            sum += rssi;
            ++count;
            lastSeenMs = SystemClock.elapsedRealtime();
            ScanRecord record = result.getScanRecord();
            if (record != null) {
                String n = record.getDeviceName();
                if (n != null && !n.trim().isEmpty()) {
                    n = n.replaceAll("[\\p{Cntrl}\\p{Cf}]", "").trim();
                    if (!n.isEmpty()) name = n.substring(0, Math.min(80, n.length()));
                }
                List<ParcelUuid> uuids = record.getServiceUuids();
                if (uuids != null && !uuids.isEmpty()) {
                    serviceUuids = new JSONArray();
                    for (ParcelUuid uuid : uuids) serviceUuids.put(uuid.toString());
                }
                if (record.getManufacturerSpecificData() != null && record.getManufacturerSpecificData().size() > 0) {
                    manufacturerIds = new JSONArray();
                    for (int i = 0; i < record.getManufacturerSpecificData().size(); i++) {
                        manufacturerIds.put(record.getManufacturerSpecificData().keyAt(i));
                    }
                }
            }
        }
        JSONObject json() throws JSONException {
            JSONObject r = new JSONObject();
            r.put("name", name);
            r.put("address", address);
            r.put("rssiLast", rssi);
            r.put("rssiMin", min);
            r.put("rssiMax", max);
            r.put("rssiMean", count == 0 ? JSONObject.NULL : (double) sum / count);
            r.put("observations", count);
            r.put("sampleAgeMs", Math.max(0, SystemClock.elapsedRealtime() - lastSeenMs));
            r.put("advertisedServiceUuids", serviceUuids);
            r.put("manufacturerCompanyIds", manufacturerIds);
            r.put("rawAdvertisementIncluded", false);
            return r;
        }
    }
}
