package com.vehiclebridge.collector;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.util.Log;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;

public final class CollectorService extends Service {
    public static final String PREFS = "vehiclebridge";
    private static final String TAG = "VehicleBridge";
    private static final int NOTIFICATION_ID = 4101;
    public static final String ACTION_RECONNECT_LOCAL_TCP = "com.vehiclebridge.collector.RECONNECT_LOCAL_TCP";
    private static final int MAX_QUEUED_COMMANDS = 32;
    private final Object loopLock = new Object();
    private HandlerThread workerThread;
    private Handler handler, statusHandler;
    private SimpleMqttClient mqtt;
    private LocalHeadUnitLink local;
    private BydVehicleSource source; // Every OEM call, including LAN queries, stays on this one worker.
    private volatile long generation;
    private volatile boolean running;
    private int queuedCommands;
    private boolean queueNoticePosted, localReconnectQueued;
    // The following run state belongs to the collector worker, never the reader or main thread.
    private RunSettings settings;
    private PairingConfig config;
    private HeadUnitCommandProcessor commands;
    private long reconnectAtNanos;
    private int reconnectDelayMs;

    /** One start gate shared by the Service, settings and dashboard; MQTT is optional for LAN-only. */
    public static final class RunSettings {
        public final String vehicleId;
        public final boolean mqttEnabled, localEnabled;
        public final PairingConfig mqttConfig;
        public final LocalHeadUnitLink.Config localConfig;
        public final LocalHeadUnitLink.Channel replyChannel;
        public RunSettings(String vehicleId, boolean mqttEnabled, boolean localEnabled, PairingConfig mqttConfig,
                           String phoneHost, String replyTransport) {
            this.vehicleId = vehicleId == null ? "" : vehicleId.trim();
            PairingConfig.validateVehicleId(this.vehicleId);
            if (!mqttEnabled && !localEnabled) throw new IllegalArgumentException("请至少启用 MQTT 或局域网链路");
            if (mqttEnabled && (mqttConfig == null || !this.vehicleId.equals(mqttConfig.vehicleId)))
                throw new IllegalArgumentException("MQTT 配置与车辆 ID 不一致");
            this.mqttEnabled = mqttEnabled; this.localEnabled = localEnabled;
            this.mqttConfig = mqttEnabled ? mqttConfig : null;
            localConfig = localEnabled ? new LocalHeadUnitLink.Config(this.vehicleId, phoneHost) : null;
            if (localEnabled && !"UDP".equals(replyTransport) && !"TCP".equals(replyTransport))
                throw new IllegalArgumentException("局域网应答通道须明确选择 UDP 或 TCP");
            replyChannel = localEnabled && "TCP".equals(replyTransport) ? LocalHeadUnitLink.Channel.TCP : LocalHeadUnitLink.Channel.UDP;
        }
    }
    public static RunSettings readRunSettings(SharedPreferences prefs) {
        boolean useMqtt = prefs.getBoolean("mqttEnabled", true), useLocal = prefs.getBoolean("localEnabled", false);
        return new RunSettings(prefs.getString("vehicleId", "BYD-001"), useMqtt, useLocal,
                useMqtt ? readConfig(prefs) : null, prefs.getString("localPhoneHost", ""), prefs.getString("localReplyTransport", "UDP"));
    }

    @Override public void onCreate() {
        super.onCreate();
        workerThread = new HandlerThread("VehicleBridge-collector"); workerThread.start();
        handler = new Handler(workerThread.getLooper()); statusHandler = new Handler(getMainLooper());
        createChannel(); startForeground(NOTIFICATION_ID, notification("准备启动只读采集链路"));
    }
    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        final SharedPreferences prefs = getSharedPreferences(PREFS, MODE_PRIVATE);
        if (intent != null && ACTION_RECONNECT_LOCAL_TCP.equals(intent.getAction())) {
            reconnectLocal(prefs, startId); return running ? START_STICKY : START_NOT_STICKY;
        }
        stopLoop();
        final long runId;
        synchronized (loopLock) { running = true; runId = generation; }
        final int intervalMs = Math.max(1000, Math.min(300000, prefs.getInt("intervalMs", 2000)));
        handler.post(() -> {
            if (!active(runId)) return;
            settings = null; config = null; commands = null; reconnectAtNanos = 0; reconnectDelayMs = 1000;
            try {
                settings = readRunSettings(prefs); config = settings.mqttConfig;
                synchronized (loopLock) {
                    if (!active(runId)) return;
                    prefs.edit().putBoolean("collectorRunning", true).putBoolean("activeMqttEnabled", settings.mqttEnabled)
                            .putBoolean("activeLocalEnabled", settings.localEnabled).putString("activeVehicleId", settings.vehicleId)
                            .putString("activeBroker", config == null ? "" : config.headUnitAddress)
                            .putString("activeTopic", config == null ? "" : config.fromHeadUnitTopic)
                            .putString("activeCommandTopic", config == null ? "" : config.toHeadUnitTopic)
                            .putString("activeResponseTopic", config == null ? "" : config.responseTopic)
                            .putString("activeLocalPhoneHost", settings.localEnabled ? settings.localConfig.phoneHost : "")
                            .putString("activeLocalReplyTransport", settings.replyChannel.name())
                            .putString("lastMqttStatus", settings.mqttEnabled ? "MQTT 准备连接" : "MQTT 已关闭")
                            .putString("lastLocalStatus", settings.localEnabled ? "LAN 准备启动" : "LAN 已关闭")
                            .putBoolean("localTcpConnected", false).putBoolean("localUdpListening", false)
                            .putString("lastLocalError", "").putString("lastError", "").putLong("lastRestartAt", System.currentTimeMillis()).apply();
                }
                setStatus("只读采集已启动；MQTT " + (settings.mqttEnabled ? "开启" : "关闭") + " / LAN " + (settings.localEnabled ? "开启" : "关闭"), runId);
                if (settings.mqttEnabled) commands = new HeadUnitCommandProcessor(config.vehicleId, config.toHeadUnitTopic, new HeadUnitCommandProcessor.Actions() {
                    @Override public boolean active() { return CollectorService.this.active(runId); }
                    @Override public long now() { return System.currentTimeMillis(); }
                    @Override public long collectAndPublish() throws Exception { return publishSnapshot(prefs, runId); }
                    @Override public void publishReply(String json) throws Exception {
                        requireActive(runId);
                        SimpleMqttClient client = currentClient(runId);
                        client.publish(config.responseTopic, json);
                        synchronized (loopLock) {
                            requireActive(runId);
                            prefs.edit().putString("lastCommandReceipt", json).putLong("lastCommandReceiptAt", System.currentTimeMillis()).apply();
                        }
                    }
                }, new HeadUnitCommandProcessor.CacheStore() {
                    @Override public String load() { return prefs.getString("commandDedupeCache", ""); }
                    @Override public void save(String json) {
                        synchronized (loopLock) {
                            // commit is deliberate: reserve UUID before sampling, so a process restart never replays it.
                            if (active(runId) && !prefs.edit().putString("commandDedupeCache", json).commit())
                                throw new IllegalStateException("命令去重缓存写入失败");
                        }
                    }
                });
                if (commands != null && !commands.restoreDiagnostic().isEmpty()) recordCommand(commands.restoreDiagnostic(), prefs, runId);
                if (settings.localEnabled) startLocal(prefs, runId);
                if (settings.mqttEnabled) scheduleTick(prefs, runId, intervalMs, 0);
            } catch (Exception e) { recordError("配置", e, prefs, runId); stopSelf(startId); }
        });
        return START_STICKY;
    }
    public static PairingConfig readConfig(SharedPreferences p) {
        String id = p.getString("vehicleId", "BYD-001");
        return new PairingConfig(id, p.getString("displayName", id), p.getString("broker", ""), p.getString("phoneAddress", ""),
                p.getString("topic", "vehiclebridge/" + id + "/state"), p.getString("commandTopic", "vehiclebridge/" + id + "/command"),
                p.getString("responseTopic", "vehiclebridge/" + id + "/reply"), p.getString("username", ""), p.getString("password", ""));
    }
    private void scheduleTick(SharedPreferences prefs, long runId, int interval, long delay) {
        if (!active(runId)) return;
        handler.postDelayed(new Runnable() {
            @Override public void run() {
                if (!active(runId)) return;
                try {
                    if (System.nanoTime() >= reconnectAtNanos) {
                        ensureConnection(prefs, runId);
                        publishSnapshot(prefs, runId);
                    }
                } catch (Exception e) { connectionFailed(e, prefs, runId); }
                if (active(runId)) handler.postDelayed(this, interval);
            }
        }, delay);
    }
    private void ensureConnection(SharedPreferences prefs, long runId) throws IOException {
        requireActive(runId);
        SimpleMqttClient client;
        synchronized (loopLock) { client = mqtt; }
        if (client != null && client.isConnected()) return;
        if (client != null) client.close();
        final SimpleMqttClient fresh = new SimpleMqttClient();
        fresh.setListener(new SimpleMqttClient.Listener() {
            @Override public void onMessage(SimpleMqttClient.Message message) {
                // Readers enqueue only; OEM and publication stay on the collector worker.
                enqueueRequest(prefs, runId, fresh, () -> {
                    try { recordCommand(commands.handle(message.topic, message.payload, message.qos, message.retained), prefs, runId); }
                    catch (Exception e) { connectionFailed(e, prefs, runId); }
                });
            }
            @Override public void onDisconnected(IOException cause) {
                handler.post(() -> {
                    synchronized (loopLock) { if (!active(runId) || mqtt != fresh) return; }
                    connectionFailed(cause, prefs, runId);
                });
            }
        });
        synchronized (loopLock) { requireActive(runId); mqtt = fresh; }
        mqttStatus(prefs, "正在连接 MQTT；等待 CONNACK", runId);
        fresh.connect(config.headUnitAddress, clientId(prefs), config.username, config.password);
        requireActive(runId);
        mqttStatus(prefs, "MQTT 已连接；订阅实际命令主题并等待 SUBACK", runId);
        fresh.subscribe(config.toHeadUnitTopic);
        requireActive(runId); reconnectAtNanos = 0; reconnectDelayMs = 1000;
        mqttStatus(prefs, "双向 MQTT 已就绪；已订阅命令主题", runId);
    }
    private static final class Snapshot {
        final long sequence; final String payload, source;
        Snapshot(long sequence, String payload, String source) { this.sequence = sequence; this.payload = payload; this.source = source; }
    }
    /** Shared acquisition, durable sequence and JSON construction; no transport precondition. */
    private Snapshot collectSnapshot(SharedPreferences prefs, long runId) throws Exception {
        requireActive(runId);
        if (source == null) source = new BydVehicleSource(this);
        JSONObject sample = source.collect(); requireActive(runId);
        long previous = prefs.getLong("sequence", 0L);
        if (previous == Long.MAX_VALUE) throw new IllegalStateException("sequence 已达到 Int64 上限");
        long sequence = Math.max(0L, previous) + 1L;
        JSONObject envelope = HeadUnitSnapshot.envelope(settings.vehicleId, sequence, System.currentTimeMillis(), sample);
        String payload = envelope.toString(), origin = envelope.optString("source");
        // Failure may create a gap, never a reused sequence for different data.
        synchronized (loopLock) {
            requireActive(runId);
            if (!prefs.edit().putLong("sequence", sequence).putLong("lastSampleSequence", sequence).putString("lastSampleEnvelope", payload)
                    .putString("lastSampleSource", origin).putLong("lastSampleAt", System.currentTimeMillis()).commit())
                throw new IOException("sequence 保存失败");
        }
        return new Snapshot(sequence, payload, origin);
    }
    private long publishSnapshot(SharedPreferences prefs, long runId) throws Exception {
        SimpleMqttClient client = currentClient(runId);
        Snapshot snapshot = collectSnapshot(prefs, runId); requireActive(runId);
        mqttStatus(prefs, "发布车况 seq=" + snapshot.sequence + "；等待匹配 PUBACK", runId);
        client.publish(config.fromHeadUnitTopic, snapshot.payload);
        synchronized (loopLock) {
            requireActive(runId);
            prefs.edit().putLong("lastPublishedSequence", snapshot.sequence).putString("lastPublishedEnvelope", snapshot.payload)
                    .putString("lastPublishedTopic", config.fromHeadUnitTopic).putLong("lastPublishedAt", System.currentTimeMillis())
                    .putString("lastPublishedSource", snapshot.source).putString("lastError", "").apply();
        }
        mqttStatus(prefs, "Broker 已确认车况 seq=" + snapshot.sequence + " source=" + snapshot.source + "；命令订阅中", runId);
        return snapshot.sequence;
    }
    private void startLocal(SharedPreferences prefs, long runId) throws IOException {
        LocalCallbacks callbacks = new LocalCallbacks(prefs, runId);
        LocalHeadUnitLink fresh = new LocalHeadUnitLink(settings.localConfig, callbacks); callbacks.owner = fresh;
        synchronized (loopLock) { requireActive(runId); local = fresh; }
        try { fresh.start(); }
        catch (IOException e) { recordLocalError(e, prefs, runId); }
        finally {
            // stop may race the interval between assigning the link and start entering its own lock.
            boolean stale; synchronized (loopLock) { stale = !active(runId) || local != fresh; }
            if (stale) fresh.stop();
        }
    }
    private final class LocalCallbacks implements LocalHeadUnitLink.Listener {
        final SharedPreferences prefs; final long runId;
        LocalHeadUnitLink owner;
        private LocalHeadUnitLink.Status latest;
        private boolean statusQueued;
        LocalCallbacks(SharedPreferences prefs, long runId) { this.prefs = prefs; this.runId = runId; }
        @Override public void onSnapshotRequested(LocalHeadUnitLink.SnapshotRequest request) {
            // Only the evidenced exact UDP query enters the business worker; TCP remains a reply transport.
            if (request.channel != LocalHeadUnitLink.Channel.UDP) return;
            enqueueRequest(prefs, runId, owner, () -> {
                try {
                    requireLocal(runId, owner, request);
                    Snapshot snapshot = collectSnapshot(prefs, runId);
                    requireLocal(runId, owner, request);
                    LocalHeadUnitLink.Channel channel = settings.replyChannel;
                    LocalHeadUnitLink.SendResult sent = owner.reply(request, snapshot.payload.getBytes(StandardCharsets.UTF_8), channel);
                    synchronized (loopLock) {
                        requireLocal(runId, owner, request);
                        prefs.edit().putLong("lastLocalSequence", snapshot.sequence).putLong("lastLocalAt", System.currentTimeMillis())
                                .putString("lastLocalTransport", channel.name()).putString("lastLocalDelivery", sent.delivery.name())
                                .putInt("lastLocalBytes", sent.bytes).putInt("lastLocalAcknowledgedChunks", sent.acknowledgedChunks)
                                .putString("lastLocalError", "").apply();
                    }
                    setStatus(channel == LocalHeadUnitLink.Channel.UDP ? "LAN UDP 已提交 seq=" + snapshot.sequence + "；手机收包另行验证"
                            : "LAN TCP 分包已确认、END 已写入 seq=" + snapshot.sequence + "；手机业务收包另行验证", runId);
                } catch (Exception e) { recordLocalError(e, prefs, runId); }
            });
        }
        @Override public void onStatus(LocalHeadUnitLink.Status state) {
            synchronized (loopLock) {
                if (!active(runId) || local != owner) return;
                latest = state;
                if (statusQueued) return;
                statusQueued = true;
            }
            handler.post(() -> {
                synchronized (loopLock) {
                    if (!active(runId) || local != owner) return;
                    LocalHeadUnitLink.Status value = latest; statusQueued = false;
                    prefs.edit().putString("lastLocalStatus", value.code).putLong("lastLocalStatusAt", System.currentTimeMillis())
                            .putBoolean("localTcpConnected", value.tcpConnected).putBoolean("localUdpListening", value.udpListening).apply();
                }
            });
        }
    }
    /** Shared bound covers MQTT and LAN requests. Readers perform no OEM calls, disk writes or ACK waits. */
    private void enqueueRequest(SharedPreferences prefs, long runId, Object owner, Runnable action) {
        synchronized (loopLock) {
            if (!active(runId) || !currentOwner(owner)) return;
            if (queuedCommands >= MAX_QUEUED_COMMANDS) {
                if (!queueNoticePosted) {
                    queueNoticePosted = true;
                    statusHandler.post(() -> {
                        synchronized (loopLock) {
                            if (active(runId)) prefs.edit().putString("lastQueueStatus", "请求队列已满；本轮溢出请求未执行")
                                    .putLong("lastQueueAt", System.currentTimeMillis()).apply();
                        }
                    });
                }
                return;
            }
            queuedCommands++;
            if (!handler.post(() -> {
                synchronized (loopLock) {
                    if (!active(runId)) return;
                    queuedCommands = Math.max(0, queuedCommands - 1);
                    if (!currentOwner(owner)) return;
                }
                action.run();
            })) queuedCommands--;
        }
    }
    private boolean currentOwner(Object owner) { return owner != null && (owner == mqtt || owner == local); }
    private void requireLocal(long runId, LocalHeadUnitLink owner, LocalHeadUnitLink.SnapshotRequest request) throws IOException {
        synchronized (loopLock) {
            requireActive(runId);
            if (local != owner || !owner.isCurrent(request)) throw new IOException("LOCAL_STALE_REQUEST");
        }
    }
    private void reconnectLocal(SharedPreferences prefs, int startId) {
        final long runId; final LocalHeadUnitLink owner;
        synchronized (loopLock) {
            runId = generation; owner = local;
            if (!running) { prefs.edit().putString("lastLocalStatus", "LAN 已停止；请保存并启动").apply(); stopSelf(startId); return; }
            if (owner == null || !owner.isRunning() || localReconnectQueued) return;
            localReconnectQueued = true;
        }
        handler.post(() -> {
            try {
                synchronized (loopLock) { if (!active(runId) || local != owner) return; }
                owner.reconnectTcp();
            } catch (IOException e) { recordLocalError(e, prefs, runId); }
            finally { synchronized (loopLock) { if (active(runId)) localReconnectQueued = false; } }
        });
    }
    private void recordLocalError(Exception error, SharedPreferences prefs, long runId) {
        String detail = error.getMessage();
        String code = detail != null && detail.matches("(?:LOCAL|TCP)_[A-Z_]+") ? detail : error.getClass().getSimpleName();
        synchronized (loopLock) {
            if (!active(runId)) return;
            prefs.edit().putString("lastLocalError", code).putLong("lastLocalErrorAt", System.currentTimeMillis()).apply();
        }
        setStatus("LAN 操作失败：" + code + "；保持所选应答通道", runId);
    }
    private void mqttStatus(SharedPreferences prefs, String text, long runId) {
        synchronized (loopLock) { if (active(runId)) prefs.edit().putString("lastMqttStatus", text).apply(); }
        setStatus(text, runId);
    }
    private SimpleMqttClient currentClient(long runId) throws IOException {
        synchronized (loopLock) { requireActive(runId); if (mqtt == null || !mqtt.isConnected()) throw new IOException("MQTT 已断线"); return mqtt; }
    }
    private void connectionFailed(Exception error, SharedPreferences prefs, long runId) {
        if (!active(runId)) return;
        final SimpleMqttClient client;
        synchronized (loopLock) { if (!active(runId)) return; client = mqtt; mqtt = null; }
        if (client != null) client.close();
        int delay = reconnectDelayMs; reconnectDelayMs = Math.min(30000, Math.max(1000, reconnectDelayMs * 2));
        reconnectAtNanos = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(delay);
        synchronized (loopLock) { if (active(runId)) prefs.edit().putLong("lastDisconnectedAt", System.currentTimeMillis()).apply(); }
        recordError("MQTT/采样；约 " + delay + "ms 后重试", error, prefs, runId);
    }
    private void recordCommand(String text, SharedPreferences prefs, long runId) {
        synchronized (loopLock) { if (active(runId)) prefs.edit().putString("lastCommandStatus", text).putLong("lastCommandAt", System.currentTimeMillis()).apply(); }
    }
    private void recordError(String stage, Exception error, SharedPreferences prefs, long runId) {
        if (!active(runId)) return;
        // Never log raw command payloads, pairing JSON, usernames, passwords or URL query strings.
        String message = stage + "：" + error.getClass().getSimpleName();
        String detail = String.valueOf(error.getMessage());
        if ("配置".equals(stage) && error instanceof IllegalArgumentException) message += "；" + detail;
        else if (detail.startsWith("MQTT ") && !detail.contains("://")) message += "；" + detail;
        synchronized (loopLock) {
            if (active(runId)) {
                SharedPreferences.Editor editor = prefs.edit().putString("lastError", message).putLong("lastErrorAt", System.currentTimeMillis());
                if (stage.startsWith("MQTT")) editor.putString("lastMqttStatus", "错误：" + message);
                editor.apply();
            }
        }
        setStatus("错误：" + message, runId); Log.e(TAG, message);
    }
    private boolean active(long runId) { return running && runId == generation; }
    private void requireActive(long runId) throws IOException { if (!active(runId)) throw new IOException("旧 generation 已取消"); }
    private String clientId(SharedPreferences prefs) {
        String id = prefs.getString("clientId", "");
        if (id.isEmpty()) { id = "vb" + UUID.randomUUID().toString().replace("-", "").substring(0, 20); prefs.edit().putString("clientId", id).apply(); }
        return id;
    }
    private void setStatus(final String text, final long runId) {
        statusHandler.post(() -> {
            synchronized (loopLock) {
                if (!active(runId)) return;
                getSharedPreferences(PREFS, MODE_PRIVATE).edit().putString("status", text).putLong("statusAt", System.currentTimeMillis()).apply();
                try { startForeground(NOTIFICATION_ID, notification(text)); } catch (RuntimeException ignored) { }
            }
        });
    }
    private Notification notification(String text) {
        Notification.Builder builder = Build.VERSION.SDK_INT >= 26 ? new Notification.Builder(this, "vehiclebridge") : new Notification.Builder(this);
        return builder.setContentTitle("Vehicle Bridge 车机配对").setContentText(text).setSmallIcon(android.R.drawable.stat_sys_upload).setOngoing(true).build();
    }
    private void createChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel channel = new NotificationChannel("vehiclebridge", "Vehicle Bridge", NotificationManager.IMPORTANCE_LOW);
            ((NotificationManager) getSystemService(NOTIFICATION_SERVICE)).createNotificationChannel(channel);
        }
    }
    private void stopLoop() {
        final SimpleMqttClient client; final LocalHeadUnitLink oldLocal;
        synchronized (loopLock) {
            running = false; generation++; client = mqtt; mqtt = null; oldLocal = local; local = null;
            queuedCommands = 0; queueNoticePosted = false; localReconnectQueued = false;
        }
        if (handler != null) handler.removeCallbacksAndMessages(null);
        if (statusHandler != null) statusHandler.removeCallbacksAndMessages(null);
        // Invalidates LAN request generation and closes sockets before the next run binds its fixed port.
        if (oldLocal != null) oldLocal.stop();
        // Close wakes MQTT ACK waiters; SSL close remains away from the main thread.
        if (client != null) new Thread(client::close, "VehicleBridge-close").start();
    }
    @Override public void onDestroy() {
        stopLoop(); if (workerThread != null) workerThread.quitSafely();
        getSharedPreferences(PREFS, MODE_PRIVATE).edit().putBoolean("collectorRunning", false)
                .putString("status", "已停止；旧请求已取消").putString("lastMqttStatus", "MQTT 已停止").putString("lastLocalStatus", "LOCAL_STOPPED")
                .putBoolean("localTcpConnected", false).putBoolean("localUdpListening", false).putLong("statusAt", System.currentTimeMillis()).apply();
        stopForeground(true); super.onDestroy();
    }
    @Override public IBinder onBind(Intent intent) { return null; }
}
