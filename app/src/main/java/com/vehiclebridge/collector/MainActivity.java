package com.vehiclebridge.collector;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.os.Build;
import android.os.Bundle;
import android.text.InputType;
import android.text.format.DateFormat;
import android.view.View;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import com.google.zxing.common.BitMatrix;
import java.nio.charset.StandardCharsets;

/** The head unit exposes pairing, a foreground collector and separate transport diagnostics. */
public final class MainActivity extends Activity {
    private SharedPreferences prefs;
    private EditText broker, phoneAddress, vehicleId, displayName, topic, commandTopic, responseTopic, username, password, interval, localPhoneHost;
    private CheckBox mqttEnabled, localEnabled;
    private RadioButton replyUdp, replyTcp;
    private TextView status, pairingError;
    private final SharedPreferences.OnSharedPreferenceChangeListener statusListener = (p, key) -> {
        if (key == null || key.startsWith("status") || key.startsWith("last") || key.startsWith("active")
                || key.startsWith("local") || "collectorRunning".equals(key)) runOnUiThread(this::updateStatus);
    };
    @Override protected void onCreate(Bundle state) {
        super.onCreate(state); prefs = getSharedPreferences(CollectorService.PREFS, MODE_PRIVATE); buildUi();
    }
    private void buildUi() {
        int pad = dp(16);
        ScrollView scroll = new ScrollView(this);
        LinearLayout root = new LinearLayout(this); root.setOrientation(LinearLayout.VERTICAL); root.setPadding(pad, pad, pad, pad);
        TextView title = new TextView(this); title.setText("Vehicle Bridge\n车机配对与只读车况"); title.setTextSize(24); root.addView(title);
        TextView note = new TextView(this);
        note.setText("MQTT 与局域网可独立启停。只开局域网时可留空 Broker；返回或切换页面后，前台采集服务继续运行。\n车辆数据来源及 OEM 权限以真机诊断为准。\n"); root.addView(note);
        vehicleId = field(root, "车辆 ID（稳定单层标识；保存时去除首尾空格，两条链路共用）", false);
        displayName = field(root, "显示名称（可留空）", false);
        mqttEnabled = new CheckBox(this); mqttEnabled.setText("启用 MQTT 周期采样 / snapshot 查询"); root.addView(mqttEnabled);
        broker = field(root, "车机 Broker（mqtt:// 或 mqtts://）", false);
        phoneAddress = field(root, "手机入口（mqtts:// 或 wss://；mqtts 车机可沿用）", false);
        topic = field(root, "车况主题：车机 → 手机", false);
        commandTopic = field(root, "命令主题：手机 → 车机", false);
        responseTopic = field(root, "回执主题：车机 → 手机", false);
        username = field(root, "Broker 用户名", false); password = field(root, "Broker 密码", true);
        interval = field(root, "MQTT 周期采样间隔（1000..300000ms）", false); interval.setInputType(InputType.TYPE_CLASS_NUMBER);
        localEnabled = new CheckBox(this); localEnabled.setText("启用局域网只读车辆状态查询"); root.addView(localEnabled);
        localPhoneHost = field(root, "手机局域网 IPv4 / 主机名（明确填写；可附 :5366）", false);
        TextView ports = new TextView(this);
        ports.setText("固定端口：手机 TCP 5366、手机 UDP 19321、车机 UDP 19323。\n车机仅处理 UDP 原文 <车辆ID>联动=车辆状态；手机需打开局域网前台页面。TCP 只承载明确选择的应答。\n"); root.addView(ports);
        TextView replyLabel = new TextView(this); replyLabel.setText("UDP 查询的应答通道（失败保持所选通道）"); root.addView(replyLabel);
        RadioGroup replies = new RadioGroup(this); replies.setOrientation(RadioGroup.VERTICAL);
        replyUdp = new RadioButton(this); replyUdp.setId(View.generateViewId()); replyUdp.setText("UDP 应答（默认；仅证明已提交数据报）"); replies.addView(replyUdp);
        replyTcp = new RadioButton(this); replyTcp.setId(View.generateViewId()); replyTcp.setText("TCP 应答（显式选择；分包 ACK + END 写入）"); replies.addView(replyTcp); root.addView(replies);
        LinearLayout controls = row(root);
        Button start = button(controls, "保存并启动"); Button stop = button(controls, "停止");
        LinearLayout localControls = row(root); Button reconnect = button(localControls, "手动重连手机 TCP（沿用运行配置）");
        LinearLayout pairing = row(root);
        Button qr = button(pairing, "生成 MQTT 配对二维码"); Button copy = button(pairing, "复制配对 JSON");
        pairingError = new TextView(this); pairingError.setTextColor(0xffb00020); root.addView(pairingError);
        status = new TextView(this); status.setTextSize(14); status.setPadding(0, pad, 0, pad); root.addView(status);
        TextView facts = new TextView(this);
        facts.setText("只读采样共用一个 worker 和单调 sequence。\nMQTT PUBACK 表示 Broker 接收；业务 succeeded 关联该已确认快照。\nUDP 提交、TCP 分包 ACK、手机业务收包分别验证。OEM 缺失时保留 source=demo、空 metrics 和具体诊断。"); root.addView(facts);
        start.setOnClickListener(v -> startCollector()); stop.setOnClickListener(v -> stopCollector()); reconnect.setOnClickListener(v -> reconnectLocal());
        qr.setOnClickListener(v -> showPairing()); copy.setOnClickListener(v -> copyPairing());
        scroll.addView(root); setContentView(scroll); loadValues(); updateStatus();
    }
    private EditText field(LinearLayout root, String label, boolean secret) {
        TextView caption = new TextView(this); caption.setText(label); root.addView(caption);
        EditText edit = new EditText(this); edit.setSingleLine(true); edit.setTextSize(16);
        edit.setInputType(InputType.TYPE_CLASS_TEXT | (secret ? InputType.TYPE_TEXT_VARIATION_PASSWORD : InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS));
        if (secret) edit.setSaveEnabled(false);
        root.addView(edit); return edit;
    }
    private LinearLayout row(LinearLayout root) { LinearLayout row = new LinearLayout(this); row.setOrientation(LinearLayout.HORIZONTAL); root.addView(row); return row; }
    private Button button(LinearLayout row, String title) { Button button = new Button(this); button.setText(title); row.addView(button, new LinearLayout.LayoutParams(0, -2, 1)); return button; }
    private int dp(int value) { return (int) (getResources().getDisplayMetrics().density * value); }
    private void loadValues() {
        set(vehicleId, "vehicleId", "BYD-001"); set(displayName, "displayName", "");
        set(broker, "broker", "mqtts://BROKER_HOST:8883"); set(phoneAddress, "phoneAddress", "");
        String id = prefs.getString("vehicleId", "BYD-001");
        set(topic, "topic", "vehiclebridge/" + id + "/state"); set(commandTopic, "commandTopic", "vehiclebridge/" + id + "/command");
        set(responseTopic, "responseTopic", "vehiclebridge/" + id + "/reply");
        set(username, "username", ""); set(password, "password", ""); interval.setText(String.valueOf(prefs.getInt("intervalMs", 2000)));
        mqttEnabled.setChecked(prefs.getBoolean("mqttEnabled", true)); localEnabled.setChecked(prefs.getBoolean("localEnabled", false));
        set(localPhoneHost, "localPhoneHost", "");
        if ("TCP".equals(prefs.getString("localReplyTransport", "UDP"))) replyTcp.setChecked(true); else replyUdp.setChecked(true);
    }
    private void set(EditText edit, String key, String fallback) { edit.setText(prefs.getString(key, fallback)); }
    private static String text(EditText edit) { return edit.getText().toString(); }
    private PairingConfig validatedConfig() {
        return new PairingConfig(text(vehicleId), text(displayName), text(broker), text(phoneAddress), text(topic), text(commandTopic), text(responseTopic), text(username), text(password));
    }
    private void save(PairingConfig config) {
        int ms;
        try { ms = Integer.parseInt(text(interval).trim()); } catch (NumberFormatException e) { ms = 2000; }
        ms = Math.max(1000, Math.min(300000, ms)); interval.setText(String.valueOf(ms));
        if (config != null) { phoneAddress.setText(config.phoneAddress); displayName.setText(config.displayName); }
        String id = config == null ? text(vehicleId).trim() : config.vehicleId; vehicleId.setText(id);
        prefs.edit().putString("vehicleId", id).putString("displayName", config == null ? text(displayName).trim() : config.displayName)
                .putString("broker", config == null ? text(broker).trim() : config.headUnitAddress).putString("phoneAddress", config == null ? text(phoneAddress).trim() : config.phoneAddress)
                .putString("topic", config == null ? text(topic).trim() : config.fromHeadUnitTopic).putString("commandTopic", config == null ? text(commandTopic).trim() : config.toHeadUnitTopic)
                .putString("responseTopic", config == null ? text(responseTopic).trim() : config.responseTopic)
                .putString("username", config == null ? text(username) : config.username).putString("password", config == null ? text(password) : config.password).putInt("intervalMs", ms).apply();
    }
    private void startCollector() {
        try {
            PairingConfig mqtt = mqttEnabled.isChecked() ? validatedConfig() : null;
            CollectorService.RunSettings settings = new CollectorService.RunSettings(text(vehicleId), mqttEnabled.isChecked(), localEnabled.isChecked(), mqtt,
                    text(localPhoneHost), replyTcp.isChecked() ? "TCP" : "UDP");
            save(mqtt);
            prefs.edit().putBoolean("mqttEnabled", settings.mqttEnabled).putBoolean("localEnabled", settings.localEnabled)
                    .putString("localPhoneHost", settings.localEnabled ? settings.localConfig.phoneHost : text(localPhoneHost).trim())
                    .putString("localReplyTransport", replyTcp.isChecked() ? "TCP" : "UDP").apply();
            pairingError.setText("");
            Intent intent = new Intent(this, CollectorService.class);
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent); else startService(intent);
            Toast.makeText(this, "已保存；按所选链路启动只读采集", Toast.LENGTH_SHORT).show(); updateStatus();
        } catch (IllegalArgumentException e) { pairingError.setText(e.getMessage()); }
    }
    private void stopCollector() {
        stopService(new Intent(this, CollectorService.class));
        prefs.edit().putBoolean("collectorRunning", false).putString("status", "已停止；旧请求已取消")
                .putString("lastMqttStatus", "MQTT 已停止").putString("lastLocalStatus", "LOCAL_STOPPED")
                .putBoolean("localTcpConnected", false).putBoolean("localUdpListening", false).putLong("statusAt", System.currentTimeMillis()).apply(); updateStatus();
    }
    private void reconnectLocal() {
        if (!prefs.getBoolean("collectorRunning", false) || !prefs.getBoolean("activeLocalEnabled", false)) {
            Toast.makeText(this, "请先启用局域网并保存启动", Toast.LENGTH_SHORT).show(); return;
        }
        Intent intent = new Intent(this, CollectorService.class).setAction(CollectorService.ACTION_RECONNECT_LOCAL_TCP);
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent); else startService(intent);
        Toast.makeText(this, "已请求 TCP 重连；沿用当前运行地址与应答通道", Toast.LENGTH_SHORT).show();
    }
    private String pairingJson() throws org.json.JSONException {
        PairingConfig config = validatedConfig(); String json = config.toPairingJson(); save(config); pairingError.setText(""); return json;
    }
    private void showPairing() {
        try {
            final String json = pairingJson();
            int available = Math.min(getResources().getDisplayMetrics().widthPixels - dp(64), dp(560));
            BitMatrix matrix = PairingQr.encode(json, Math.max(256, available));
            Bitmap bitmap = Bitmap.createBitmap(matrix.getWidth(), matrix.getHeight(), Bitmap.Config.RGB_565);
            int[] pixels = new int[matrix.getWidth() * matrix.getHeight()];
            for (int y = 0; y < matrix.getHeight(); y++) for (int x = 0; x < matrix.getWidth(); x++) pixels[y * matrix.getWidth() + x] = matrix.get(x, y) ? 0xff000000 : 0xffffffff;
            bitmap.setPixels(pixels, 0, matrix.getWidth(), 0, 0, matrix.getWidth(), matrix.getHeight());
            LinearLayout content = new LinearLayout(this); content.setPadding(dp(12), dp(12), dp(12), dp(12)); content.setOrientation(LinearLayout.VERTICAL);
            TextView label = new TextView(this); label.setText("配对码包含连接凭据，仅在主动配对时展示。\n" + json.getBytes(StandardCharsets.UTF_8).length + " UTF-8 字节"); content.addView(label);
            ImageView image = new ImageView(this); image.setImageBitmap(bitmap); image.setAdjustViewBounds(true); image.setScaleType(ImageView.ScaleType.FIT_CENTER);
            content.addView(image, new LinearLayout.LayoutParams(-1, Math.max(256, available)));
            TextView preview = new TextView(this); preview.setText(json); preview.setTextIsSelectable(true); preview.setTextSize(11); content.addView(preview);
            ScrollView scroll = new ScrollView(this); scroll.addView(content);
            new AlertDialog.Builder(this).setTitle("iPhone 扫描车机配对码").setView(scroll)
                    .setPositiveButton("关闭", (dialog, which) -> bitmap.recycle()).setNeutralButton("复制同内容 JSON", (dialog, which) -> copy(json))
                    .setOnDismissListener(dialog -> { if (!bitmap.isRecycled()) bitmap.recycle(); }).show();
        } catch (Exception e) {
            pairingError.setText(e instanceof com.google.zxing.WriterException ? "配对内容超出二维码容量，请缩短参数；JSON 未截断" : e.getMessage());
        }
    }
    private void copyPairing() { try { copy(pairingJson()); } catch (Exception e) { pairingError.setText(e.getMessage()); } }
    private void copy(String json) {
        ((ClipboardManager) getSystemService(CLIPBOARD_SERVICE)).setPrimaryClip(ClipData.newPlainText("Vehicle Bridge 配对 JSON", json));
        Toast.makeText(this, "已复制配对 JSON（含连接凭据）", Toast.LENGTH_SHORT).show();
    }
    @Override protected void onResume() { super.onResume(); prefs.registerOnSharedPreferenceChangeListener(statusListener); updateStatus(); }
    @Override protected void onPause() { prefs.unregisterOnSharedPreferenceChangeListener(statusListener); super.onPause(); }
    private void updateStatus() {
        if (status == null) return;
        StringBuilder text = new StringBuilder("采集服务：").append(prefs.getBoolean("collectorRunning", false) ? "运行中" : "已停止 / 尚未启动");
        text.append("\n状态：").append(prefs.getString("status", "未启动")).append("\n状态时间：").append(formatTime(prefs.getLong("statusAt", 0L)));
        text.append("\n\n采样：seq=").append(prefs.getLong("lastSampleSequence", 0L)).append(" / ").append(prefs.getString("lastSampleSource", "尚未采样"));
        text.append("\n最近采样：").append(formatTime(prefs.getLong("lastSampleAt", 0L)));
        text.append("\n\nMQTT：").append(prefs.getString("lastMqttStatus", "尚未启动"));
        text.append("\n运行车机入口：").append(prefs.getString("activeBroker", "—"));
        text.append("\n车况 → ").append(prefs.getString("activeTopic", "—")).append("\n命令 ← ").append(prefs.getString("activeCommandTopic", "—"));
        text.append("\n回执 → ").append(prefs.getString("activeResponseTopic", "—"));
        text.append("\n最近 Broker PUBACK：").append(formatTime(prefs.getLong("lastPublishedAt", 0L))).append(" / seq=").append(prefs.getLong("lastPublishedSequence", 0L));
        text.append("\n最近 MQTT 查询：").append(prefs.getString("lastCommandStatus", "尚无记录"));
        text.append("\n\nLAN：").append(prefs.getString("lastLocalStatus", "尚未启动"));
        text.append("\n运行手机地址：").append(prefs.getString("activeLocalPhoneHost", "—")).append(" / 应答 ").append(prefs.getString("activeLocalReplyTransport", "UDP"));
        text.append("\nUDP 监听：").append(prefs.getBoolean("localUdpListening", false)).append(" / TCP 连接：").append(prefs.getBoolean("localTcpConnected", false));
        text.append("\n最近 LAN 传输：").append(formatTime(prefs.getLong("lastLocalAt", 0L))).append(" / seq=").append(prefs.getLong("lastLocalSequence", 0L));
        text.append("\n传输结果：").append(prefs.getString("lastLocalDelivery", "尚无记录")).append(" / ").append(prefs.getString("lastLocalTransport", "—"));
        text.append("\n字节 / 已确认分包：").append(prefs.getInt("lastLocalBytes", 0)).append(" / ").append(prefs.getInt("lastLocalAcknowledgedChunks", 0));
        String localError = prefs.getString("lastLocalError", ""); if (!localError.isEmpty()) text.append("\nLAN 最近错误：").append(localError);
        String error = prefs.getString("lastError", ""); if (!error.isEmpty()) text.append("\n最近错误（").append(formatTime(prefs.getLong("lastErrorAt", 0L))).append("）：").append(error);
        text.append("\n\n连接凭据已在普通摘要隐藏。历史采样、各链路提交与手机收包分别验证。"); status.setText(text.toString());
    }
    private static String formatTime(long at) { return at > 0 ? DateFormat.format("yyyy-MM-dd HH:mm:ss", at).toString() : "尚无记录"; }
}
