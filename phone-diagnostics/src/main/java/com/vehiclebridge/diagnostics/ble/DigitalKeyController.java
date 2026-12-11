package com.vehiclebridge.diagnostics.ble;

import android.annotation.SuppressLint;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCallback;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import com.vehiclebridge.protocol.DkAuthFrames;
import com.vehiclebridge.protocol.DkControlFrames;
import com.vehiclebridge.protocol.DkNotificationStream;
import com.vehiclebridge.protocol.DkWireCodec;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.UUID;

/** Explicit foreground transport. All state and callbacks are serialized on the main looper. */
@SuppressLint("MissingPermission")
public final class DigitalKeyController {
    public interface Listener { void changed(); }
    public enum Phase {
        IDLE, CONNECTING, DISCOVERING, SUBSCRIBING, CHANNEL_READY, WAKE_WRITING,
        WAKE_READY, WAIT_RANDOM, WAIT_AUTH, AUTHENTICATED, WAIT_ACK, ACKNOWLEDGED
    }
    private enum Write { NONE, WAKE, RANDOM, AUTH, CONTROL }
    public static final class DeviceRow {
        private final BluetoothDevice device;
        public final String address;
        public final String name;
        public final int rssi;
        DeviceRow(BluetoothDevice device, String name, int rssi) {
            this.device = device; this.address = device.getAddress(); this.name = name; this.rssi = rssi;
        }
    }
    private static final UUID CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");
    private final Context context;
    private final Listener listener;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final BluetoothAdapter adapter;
    private final SecureRandom entropy = new SecureRandom();
    private final LinkedHashMap<String, DeviceRow> seen = new LinkedHashMap<>();
    private final List<String> events = new ArrayList<>();
    private SecureKeyStore store;
    private KeyBinding binding;
    private ControlTransactionGuard transaction = new ControlTransactionGuard(true);
    private boolean storageFault;
    private boolean foreground;
    private boolean temporarilyPaused;
    private boolean receiverRegistered;
    private BluetoothLeScanner scanner;
    private ScanCallback scanCallback;
    private int scanGeneration;
    private BluetoothGatt gatt;
    private int generation;
    private boolean authenticationConnection;
    private BluetoothGattCharacteristic writer;
    private BluetoothGattCharacteristic notifier;
    private BluetoothGattDescriptor subscription;
    private DkNotificationStream stream = new DkNotificationStream();
    private byte[] appRandom;
    private byte[] carRandom;
    private DkWireCodec.VehicleRandom deferredRandom;
    private Integer deferredAuth;
    private Write write = Write.NONE;
    private Phase phase = Phase.IDLE;
    private DeviceRow selected;
    private String profile = "尚未发现 GATT 结构";
    private String message = "等待手动扫描或导入绑定";
    private String vehicleState = "未知；尚未收到本会话 0x3D 状态";
    private long vehicleStateAt;
    private Runnable phaseDeadline, scanDeadline, sessionDeadline, ackDeadline;

    public DigitalKeyController(Context context, Listener listener) {
        this.context = context.getApplicationContext(); this.listener = listener;
        BluetoothManager manager = (BluetoothManager) this.context.getSystemService(Context.BLUETOOTH_SERVICE);
        adapter = manager == null ? null : manager.getAdapter();
        try {
            store = new SecureKeyStore(this.context);
            binding = store.binding();
            transaction = new ControlTransactionGuard(store.unresolved());
            if (store.unresolved()) message = "上次控制结果未知：先核实实车，再显式解除闭锁";
        } catch (Exception problem) {
            storageFault = true;
            message = "本机加密存储未就绪；请设置并解锁设备屏幕锁后重新进入。现有文件将保留";
        }
    }

    private final BroadcastReceiver bluetoothState = new BroadcastReceiver() {
        @Override public void onReceive(Context ignored, Intent intent) {
            if (BluetoothAdapter.ACTION_STATE_CHANGED.equals(intent.getAction())
                    && intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR) != BluetoothAdapter.STATE_ON) {
                stop("蓝牙状态变化，当前会话已结束");
            }
        }
    };
    public void setForeground(boolean value) {
        foreground = value;
        if (value) {
            if (!receiverRegistered) {
                if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(bluetoothState,
                        new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED), Context.RECEIVER_EXPORTED);
                else context.registerReceiver(bluetoothState, new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED));
                receiverRegistered = true;
            }
            if (binding == null && store != null) {
                try { binding = store.binding(); } catch (Exception problem) { storageFault = true; }
            }
            changed();
        } else {
            stop("页面离开前台，BLE 已停止；未完成控制保持结果未知闭锁");
            if (binding != null) { binding.close(); binding = null; }
            if (receiverRegistered) { context.unregisterReceiver(bluetoothState); receiverRegistered = false; }
        }
    }
    private boolean active() { return foreground && !temporarilyPaused; }
    public boolean temporarilyPaused() { return temporarilyPaused; }
    public void pauseTemporarily() {
        temporarilyPaused = true;
        stop("临时下车已暂停：扫描、连接和发送已停止；计数与结果未知闭锁保留");
    }
    public void resumeExplicitly() {
        if (!foreground) return;
        temporarilyPaused = false;
        event("已显式恢复；未连接、未发送。需重新手动扫描和认证，结果未知仍需独立核实");
    }
    public boolean hasAdapter() { return adapter != null; }
    public List<DeviceRow> devices() { return new ArrayList<>(seen.values()); }
    public DeviceRow selected() { return selected; }
    public Phase phase() { return phase; }
    public boolean scanning() { return scanCallback != null; }
    public String profile() { return profile; }
    public String message() { return message; }
    public String vehicleState() {
        return vehicleState + (vehicleStateAt == 0 ? "" : "\n接收时间(ms)：" + vehicleStateAt + "；CRC通知不证明状态来源或命令因果");
    }
    public String bindingSummary() {
        if (storageFault) return "加密存储未就绪，认证和控制关闭";
        if (binding == null) return "尚未绑定 dkey + keyNumber";
        return binding.label + "；keyNumber=" + binding.keyNumber
                + "\n固定设备：" + (binding.deviceAddress.isEmpty() ? "未设置（认证前需重新绑定地址）" : binding.deviceAddress)
                + "\nGATT：" + (binding.hasProfile() ? "已显式配置，仍需逐项匹配" : "未配置，保留只读发现")
                + "\n下一计数：" + (store.nextCounter() < 0 ? "未配置" : store.nextCounter());
    }
    public String events() { return String.join("\n", events); }
    public boolean unknownResult() {
        return transaction.state() == ControlTransactionGuard.State.UNKNOWN || (store != null && store.unresolved()
                && transaction.state() != ControlTransactionGuard.State.WAITING);
    }
    public boolean canConnectAuthentication() {
        return active() && !storageFault && binding != null && binding.hasProfile() && selected != null
                && binding.matchesAddress(selected.address) && !unknownResult();
    }
    public boolean canWake() { return active() && phase == Phase.CHANNEL_READY && write == Write.NONE; }
    public boolean canRandom() { return active() && phase == Phase.WAKE_READY && write == Write.NONE; }
    public boolean canControl() {
        return active() && phase == Phase.AUTHENTICATED && write == Write.NONE && !storageFault
                && store != null && !store.unresolved() && store.nextCounter() >= 0
                && store.nextCounter() <= 65535 && transaction.canBegin();
    }
    public void importBinding(String json) {
        if (!active() || storageFault || store == null) { event("先让本机加密存储就绪"); return; }
        if (store.unresolved()) { event("先核实实车并解除结果未知闭锁，再修改绑定"); return; }
        closeConnection();
        try (KeyBinding imported = KeyBinding.fromJson(json)) {
            store.replaceBinding(imported);
            if (binding != null) binding.close();
            binding = store.binding();
            transaction = new ControlTransactionGuard(false);
            event("绑定已加密保存；页面和日志不显示 dkey。需要手动扫描及认证");
        } catch (Exception problem) { event("绑定未保存：检查 JSON 字段、设备屏幕锁和本机存储"); }
    }
    public void deleteBinding() {
        if (store == null || storageFault) return;
        closeConnection();
        try {
            store.deleteBinding();
            if (binding != null) binding.close();
            binding = null;
            event("本机绑定已删除");
        } catch (Exception problem) { event("先处理结果未知闭锁并确认本机存储状态"); }
    }
    public void recoverAfterPhysicalCheck() {
        if (store == null || storageFault) return;
        closeConnection();
        try {
            store.recoverAfterPhysicalCheck();
            transaction = new ControlTransactionGuard(false);
            event("已按你的实车核实解除闭锁；计数未回退，下一次需重新建立认证会话");
        } catch (Exception problem) { storageFault = true; event("恢复记录保存失败，控制保持关闭"); }
    }

    public void startScan() {
        if (!active() || adapter == null) return;
        stopScan(); closeConnection(); selected = null; profile = "尚未发现 GATT 结构"; seen.clear();
        final int ticket = ++scanGeneration;
        try {
            if (!adapter.isEnabled()) { event("先打开手机蓝牙"); return; }
            scanner = adapter.getBluetoothLeScanner();
            if (scanner == null) { event("系统扫描器未就绪"); return; }
            scanCallback = new ScanCallback() {
                @Override public void onScanResult(int type, ScanResult result) { main.post(() -> scanResult(ticket, result)); }
                @Override public void onBatchScanResults(List<ScanResult> results) {
                    if (results == null) return;
                    for (int i = 0; i < Math.min(80, results.size()); i++) {
                        final ScanResult result = results.get(i); main.post(() -> scanResult(ticket, result));
                    }
                }
                @Override public void onScanFailed(int error) { main.post(() -> {
                    if (ticket == scanGeneration) { stopScan(); event("扫描结束，系统错误码=" + error); }
                }); }
            };
            scanner.startScan(null, new ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), scanCallback);
            scanDeadline = () -> { if (ticket == scanGeneration) { stopScan(); event("15 秒扫描已结束，手动选择设备"); } };
            main.postDelayed(scanDeadline, 15000);
            event("正在前台扫描（最多 80 个设备，15 秒）");
        } catch (SecurityException | IllegalStateException problem) { stopScan(); event("扫描未启动，请检查附近设备/位置权限和蓝牙状态"); }
    }
    private void scanResult(int ticket, ScanResult result) {
        if (!active() || ticket != scanGeneration || scanCallback == null || result == null || result.getDevice() == null) return;
        try {
            BluetoothDevice device = result.getDevice();
            if (!seen.containsKey(device.getAddress()) && seen.size() >= 80) return;
            String name = result.getScanRecord() == null ? null : result.getScanRecord().getDeviceName();
            if (name == null) name = device.getName();
            name = name == null ? "未命名设备" : name.replaceAll("\\p{Cntrl}", "");
            if (name.length() > 80) name = name.substring(0, 80);
            seen.put(device.getAddress(), new DeviceRow(device, name, result.getRssi())); changed();
        } catch (SecurityException problem) { stop("扫描权限已变化"); }
    }
    private void stopScan() {
        ++scanGeneration;
        if (scanDeadline != null) main.removeCallbacks(scanDeadline); scanDeadline = null;
        ScanCallback old = scanCallback; BluetoothLeScanner oldScanner = scanner; scanCallback = null; scanner = null;
        if (old != null && oldScanner != null) try { oldScanner.stopScan(old); } catch (SecurityException | IllegalStateException ignored) { }
    }
    public void inspect(String address) {
        DeviceRow row = seen.get(address);
        if (active() && row != null) { selected = row; connect(false); }
    }
    public void connectAuthentication() { if (canConnectAuthentication()) connect(true); }
    private void connect(boolean authenticate) {
        stopScan(); closeConnection();
        authenticationConnection = authenticate;
        transaction = new ControlTransactionGuard(store == null || store.unresolved());
        final int ticket = ++generation;
        phase = Phase.CONNECTING; vehicleState = "未知；尚未收到本会话 0x3D 状态"; vehicleStateAt = 0;
        try {
            gatt = selected.device.connectGatt(context, false, callback(ticket), BluetoothDevice.TRANSPORT_LE);
            if (gatt == null) { fail("系统未建立 GATT 连接"); return; }
            deadline(20000, "连接超时");
            event(authenticate ? "连接显式配置的数字钥匙通道" : "连接并只读发现服务；不会订阅或写入");
        } catch (SecurityException | IllegalArgumentException | IllegalStateException problem) { fail("连接未启动，请检查设备权限和蓝牙状态"); }
    }
    private BluetoothGattCallback callback(final int ticket) {
        return new BluetoothGattCallback() {
            @Override public void onConnectionStateChange(BluetoothGatt connection, int status, int state) {
                main.post(() -> {
                    if (!current(ticket, connection)) return;
                    if (status != BluetoothGatt.GATT_SUCCESS || state == BluetoothProfile.STATE_DISCONNECTED) {
                        fail("BLE 已断开/连接错误，status=" + status); return;
                    }
                    if (state == BluetoothProfile.STATE_CONNECTED && phase == Phase.CONNECTING) {
                        phase = Phase.DISCOVERING; deadline(30000, "GATT 发现超时");
                        try { if (!connection.discoverServices()) fail("系统未接受服务发现"); }
                        catch (SecurityException problem) { fail("服务发现权限已变化"); }
                    }
                });
            }
            @Override public void onServicesDiscovered(BluetoothGatt connection, int status) {
                main.post(() -> { if (current(ticket, connection) && phase == Phase.DISCOVERING) discovered(status); });
            }
            @Override public void onDescriptorWrite(BluetoothGatt connection, BluetoothGattDescriptor descriptor, int status) {
                main.post(() -> {
                    if (!current(ticket, connection) || phase != Phase.SUBSCRIBING || descriptor != subscription) return;
                    if (status != BluetoothGatt.GATT_SUCCESS) { fail("通知订阅写入失败，status=" + status); return; }
                    clearDeadline(); phase = Phase.CHANNEL_READY;
                    sessionDeadline = () -> { if (ticket == generation) fail("前台会话 90 秒有效期已结束，请重新认证"); };
                    main.postDelayed(sessionDeadline, 90000);
                    event("通知通道已就绪；下一步手动发送唤醒，再发送随机数认证");
                });
            }
            @Override public void onCharacteristicWrite(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, int status) {
                final long callbackAt = SystemClock.elapsedRealtime();
                main.post(() -> {
                    if (!current(ticket, connection) || characteristic != writer || write == Write.NONE) return;
                    Write completed = write; write = Write.NONE;
                    if (status != BluetoothGatt.GATT_SUCCESS) { fail("BLE 写回调失败，status=" + status); return; }
                    if (completed == Write.WAKE && phase == Phase.WAKE_WRITING) {
                        clearDeadline(); phase = Phase.WAKE_READY; event("唤醒写入已回调；点击随机数认证继续");
                    } else if (completed == Write.RANDOM && deferredRandom != null) {
                        DkWireCodec.VehicleRandom value = deferredRandom; deferredRandom = null; receivedRandom(value);
                    } else if (completed == Write.AUTH && deferredAuth != null) {
                        int value = deferredAuth; deferredAuth = null; receivedAuth(value);
                    } else if (completed == Write.CONTROL && phase == Phase.WAIT_ACK) {
                        finishControlReply(transaction.markWriteSucceeded(callbackAt));
                    }
                });
            }
            @Override public void onCharacteristicChanged(BluetoothGatt connection, BluetoothGattCharacteristic characteristic, byte[] value) {
                receive(ticket, connection, characteristic, value);
            }
            @SuppressWarnings("deprecation")
            @Override public void onCharacteristicChanged(BluetoothGatt connection, BluetoothGattCharacteristic characteristic) {
                if (Build.VERSION.SDK_INT < 33) receive(ticket, connection, characteristic, characteristic.getValue());
            }
        };
    }
    private void discovered(int status) {
        if (status != BluetoothGatt.GATT_SUCCESS) { fail("GATT 发现失败，status=" + status); return; }
        try {
            List<BluetoothGattService> services = gatt.getServices();
            if (services.size() > 32) { fail("GATT 服务超过 32 项上限"); return; }
            int characteristicCount = 0, descriptorCount = 0;
            StringBuilder details = new StringBuilder("只读 GATT 结构（未读取特征值）\n");
            for (BluetoothGattService service : services) {
                details.append(service.getUuid()).append('\n');
                for (BluetoothGattCharacteristic characteristic : service.getCharacteristics()) {
                    if (++characteristicCount > 128) { fail("特征超过 128 项上限"); return; }
                    details.append("  ").append(characteristic.getUuid()).append(" properties=0x")
                            .append(Integer.toHexString(characteristic.getProperties())).append('\n');
                    for (BluetoothGattDescriptor descriptor : characteristic.getDescriptors()) {
                        if (++descriptorCount > 256) { fail("描述符超过 256 项上限"); return; }
                        details.append("    ").append(descriptor.getUuid()).append('\n');
                    }
                }
            }
            profile = details.toString();
            if (!authenticationConnection) { closeConnection(); event("GATT 只读结构已记录，连接已关闭；没有发送帧"); return; }
            if (binding == null || !binding.hasProfile() || !binding.matchesAddress(selected.address) || unknownResult()) {
                fail("绑定地址/GATT 未显式确认或存在结果未知闭锁"); return;
            }
            BluetoothGattService matched = null;
            for (BluetoothGattService service : services) if (service.getUuid().equals(binding.serviceUuid)) {
                if (matched != null) { fail("配置服务存在重复实例，暂停认证"); return; } matched = service;
            }
            if (matched == null) { fail("目标没有匹配配置服务，保留诊断记录"); return; }
            for (BluetoothGattCharacteristic characteristic : matched.getCharacteristics()) {
                if (characteristic.getUuid().equals(binding.writeUuid)) {
                    if (writer != null) { fail("写特征存在重复实例"); return; } writer = characteristic;
                }
                if (characteristic.getUuid().equals(binding.notifyUuid)) {
                    if (notifier != null) { fail("通知特征存在重复实例"); return; } notifier = characteristic;
                }
            }
            // Require response writes: no guessed pacing of WRITE_NO_RESPONSE traffic.
            if (writer == null || (writer.getProperties() & BluetoothGattCharacteristic.PROPERTY_WRITE) == 0 || notifier == null) {
                fail("配置写特征缺少带响应 WRITE，或缺少通知特征"); return;
            }
            int properties = notifier.getProperties();
            byte[] value;
            if ((properties & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0) value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE;
            else if ((properties & BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0) value = BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
            else { fail("配置通知特征没有 NOTIFY/INDICATE"); return; }
            for (BluetoothGattDescriptor descriptor : notifier.getDescriptors()) if (descriptor.getUuid().equals(CCCD)) {
                if (subscription != null) { fail("CCCD 存在重复实例"); return; } subscription = descriptor;
            }
            if (subscription == null) { fail("配置通知特征缺少 CCCD"); return; }
            phase = Phase.SUBSCRIBING; deadline(8000, "通知订阅超时");
            if (!gatt.setCharacteristicNotification(notifier, true) || !writeDescriptor(subscription, value)) {
                fail("系统未接受通知订阅"); return;
            }
            event("精确 GATT 映射已匹配，正在显式订阅通知；匹配不代表车型兼容");
        } catch (SecurityException | IllegalStateException problem) { fail("服务配置访问失败，请检查蓝牙和权限"); }
    }
    @SuppressWarnings("deprecation")
    private boolean writeDescriptor(BluetoothGattDescriptor descriptor, byte[] value) {
        if (Build.VERSION.SDK_INT >= 33) return gatt.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS;
        descriptor.setValue(value.clone()); return gatt.writeDescriptor(descriptor);
    }
    public void wake() {
        if (!canWake()) return;
        phase = Phase.WAKE_WRITING; deadline(8000, "唤醒写入超时");
        send(DkWireCodec.wakeFrame(), Write.WAKE);
    }
    public void randomAndAuthenticate() {
        if (!canRandom() || binding == null) return;
        appRandom = new byte[8]; entropy.nextBytes(appRandom);
        phase = Phase.WAIT_RANDOM; deadline(8000, "车辆随机数响应超时");
        send(DkWireCodec.appRandomFrame(appRandom, binding.keyNumber), Write.RANDOM);
    }
    @SuppressWarnings("deprecation")
    private boolean send(byte[] frame, Write operation) {
        try {
            if (!active() || gatt == null || writer == null || write != Write.NONE) { fail("发送条件已变化，会话已结束"); return false; }
            write = operation;
            boolean queued;
            if (Build.VERSION.SDK_INT >= 33) queued = gatt.writeCharacteristic(writer, frame,
                    BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) == BluetoothStatusCodes.SUCCESS;
            else {
                writer.setWriteType(BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT);
                queued = writer.setValue(frame.clone()) && gatt.writeCharacteristic(writer);
            }
            if (!queued) {
                write = Write.NONE;
                if (operation == Write.CONTROL) {
                    transaction.notSubmitted();
                    try { store.resolveAcknowledged(); } catch (Exception problem) { storageFault = true; }
                }
                fail("系统同步返回未入队；本次会话结束，计数保留已消费");
            }
            return queued;
        } catch (SecurityException | IllegalArgumentException | IllegalStateException problem) {
            fail("写入中断；若已登记控制，将保持结果未知闭锁"); return false;
        } finally { Arrays.fill(frame, (byte) 0); }
    }
    private void receive(int ticket, BluetoothGatt connection, BluetoothGattCharacteristic characteristic, byte[] value) {
        final long receivedAt = SystemClock.elapsedRealtime();
        if (value == null || value.length > 4096) return;
        byte[] copy = value.clone();
        main.post(() -> {
            try {
                if (!current(ticket, connection) || characteristic != notifier || phase == Phase.SUBSCRIBING) return;
                for (DkWireCodec.Notification frame : stream.feed(copy)) {
                    if (!current(ticket, connection) || characteristic != notifier) break;
                    handleFrame(frame, receivedAt);
                }
            } catch (IllegalArgumentException problem) { event("已忽略格式不匹配的通知"); }
            finally { Arrays.fill(copy, (byte) 0); }
        });
    }
    private void handleFrame(DkWireCodec.Notification frame, long receivedAt) {
        try {
            if (phase == Phase.WAIT_RANDOM && frame.responseType() == 0x2A) {
                DkWireCodec.VehicleRandom value = DkWireCodec.parseVehicleRandom(frame);
                if (write == Write.RANDOM) { if (deferredRandom == null) deferredRandom = value; }
                else if (write == Write.NONE) receivedRandom(value);
            } else if (phase == Phase.WAIT_AUTH && frame.responseType() == 0x2B) {
                int result = DkWireCodec.parseAuthResult(frame);
                if (write == Write.AUTH) { if (deferredAuth == null) deferredAuth = result; }
                else if (write == Write.NONE) receivedAuth(result);
            } else if (phase == Phase.WAIT_ACK && frame.responseType() == 0x24) {
                DkWireCodec.ControlReply reply = DkWireCodec.parseControlReply(frame);
                finishControlReply(transaction.receiveReply(reply.echoedCommand, reply.result, receivedAt));
            } else if ((phase == Phase.AUTHENTICATED || phase == Phase.WAIT_ACK || phase == Phase.ACKNOWLEDGED)
                    && frame.responseType() == 0x3D) {
                DkWireCodec.VehicleStatus status = DkWireCodec.parseVehicleStatus(frame);
                vehicleState = status.reportsLockedWithClosedClosures() ? "本会话通知报告：四门已锁且六门盖关闭" :
                        status.allDoorLocksUnlocked() ? "本会话通知报告：四门解锁" : "本会话通知报告：门盖/门锁混合或未知码";
                vehicleState += "\n原始电源字段=" + status.powerGearRaw + "（不推断驻车）";
                vehicleStateAt = System.currentTimeMillis(); changed();
            }
        } catch (IllegalArgumentException problem) { /* Unrelated types/prefixes do not advance the session. */ }
    }
    private void finishControlReply(boolean concluded) {
        if (transaction.state() == ControlTransactionGuard.State.UNKNOWN) {
            fail(transaction.result() >= 0 ? "收到匹配的负 ACK，result=" + transaction.result()
                    + "；实车结果仍未知，保留持久闭锁，需显式核实" : "控制回执或写回调已过期，结果未知闭锁");
            return;
        }
        if (!concluded || !transaction.reportsPositiveAck()) return;
        if (ackDeadline != null) main.removeCallbacks(ackDeadline); ackDeadline = null;
        try { store.resolveAcknowledged(); }
        catch (Exception problem) { storageFault = true; fail("回执已收到但本机日志保存失败，控制保持关闭"); return; }
        phase = Phase.ACKNOWLEDGED;
        event("当前控制写成功且收到匹配的正 ACK；实际锁态仍需单独核实。此会话控制已关闭");
    }
    private void receivedRandom(DkWireCodec.VehicleRandom value) {
        if (phase != Phase.WAIT_RANDOM) return;
        if (!value.permitsAuthAttempt()) { fail("车辆随机数标志未允许认证：keyState=" + value.keyState
                + ", crcFlag=" + value.reportedCrcFlag); return; }
        carRandom = value.random();
        byte[] key = binding.keyCopy();
        try {
            byte[] auth = DkAuthFrames.build(key, carRandom, appRandom);
            phase = Phase.WAIT_AUTH; deadline(8000, "认证回执超时"); send(auth, Write.AUTH);
            event("车辆随机数已校验；等待本次 DK 认证回执");
        } catch (IllegalArgumentException | IllegalStateException problem) { fail("DK 认证帧构造失败"); }
        finally { Arrays.fill(key, (byte) 0); }
    }
    private void receivedAuth(int result) {
        if (phase != Phase.WAIT_AUTH) return;
        if (result != 1) { fail("认证回执未成功，result=" + result); return; }
        clearDeadline(); phase = Phase.AUTHENTICATED;
        event("收到本次 DK 成功回执；手动命令可用性仍受计数与持久闭锁限制");
    }
    public void control(DkControlFrames.Command command) {
        if (!canControl() || command == null) return;
        byte[] key = null, frame = null;
        try {
            int expected = store.nextCounter(); key = binding.keyCopy();
            frame = DkControlFrames.build(key, carRandom, appRandom, command, expected, null);
            int reserved = store.reserveControl(command.wireCode);
            if (reserved != expected) throw new IllegalStateException("Counter changed");
            transaction.begin(command.wireCode, reserved, SystemClock.elapsedRealtime());
            transaction.markPossiblySent(); phase = Phase.WAIT_ACK;
            final int ticket = generation;
            ackDeadline = () -> { if (ticket == generation && transaction.timeout(SystemClock.elapsedRealtime())) {
                fail("控制 ACK 8 秒超时：结果未知，禁止重试；先核实实车");
            } };
            main.postDelayed(ackDeadline, ControlTransactionGuard.ACK_TIMEOUT_MS);
            byte[] sending = frame; frame = null; send(sending, Write.CONTROL);
            if (phase == Phase.WAIT_ACK) event("手动" + (command == DkControlFrames.Command.LOCK ? "锁车" : "解锁")
                    + "已登记，等待 echo 匹配 ACK（8 秒，无自动重试）");
        } catch (Exception problem) { fail("控制准备/日志保存失败；控制已关闭，请检查持久结果状态"); }
        finally { if (key != null) Arrays.fill(key, (byte) 0); if (frame != null) Arrays.fill(frame, (byte) 0); }
    }
    private void deadline(long milliseconds, String reason) {
        clearDeadline(); final int ticket = generation;
        phaseDeadline = () -> { if (ticket == generation) fail(reason); }; main.postDelayed(phaseDeadline, milliseconds);
    }
    private void clearDeadline() { if (phaseDeadline != null) main.removeCallbacks(phaseDeadline); phaseDeadline = null; }
    private boolean current(int ticket, BluetoothGatt connection) { return active() && ticket == generation && gatt == connection; }
    public void stop(String reason) { stopScan(); closeConnection(); event(reason); }
    private void fail(String reason) { closeConnection(); event(reason); }
    private void closeConnection() {
        ++generation; clearDeadline();
        if (sessionDeadline != null) main.removeCallbacks(sessionDeadline); sessionDeadline = null;
        if (ackDeadline != null) main.removeCallbacks(ackDeadline); ackDeadline = null;
        transaction.interrupted();
        BluetoothGatt old = gatt; gatt = null;
        writer = null; notifier = null; subscription = null; write = Write.NONE; phase = Phase.IDLE;
        vehicleState = "未知；连接已结束，需本会话的新状态通知"; vehicleStateAt = 0;
        stream.reset(); stream = new DkNotificationStream(); deferredAuth = null; deferredRandom = null;
        if (appRandom != null) Arrays.fill(appRandom, (byte) 0); appRandom = null;
        if (carRandom != null) Arrays.fill(carRandom, (byte) 0); carRandom = null;
        if (old != null) {
            try { old.disconnect(); } catch (SecurityException ignored) { }
            try { old.close(); } catch (SecurityException ignored) { }
        }
    }
    private void event(String value) {
        message = value; if (events.size() >= 40) events.remove(0);
        events.add(value); changed();
    }
    private void changed() { listener.changed(); }
}
