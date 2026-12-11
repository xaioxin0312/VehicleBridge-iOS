package com.vehiclebridge.collector;

import android.app.Activity;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.text.DateFormat;
import java.util.Date;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/** Read-only vehicle overview. MQTT collection remains owned by CollectorService. */
public final class DashboardActivity extends Activity {
    private static final String DIAGNOSTICS_PACKAGE = "com.vehiclebridge.diagnostics";

    private SharedPreferences prefs;
    private TextView mqttHeadline;
    private TextView mqttDetail;
    private TextView mqttSource;
    private TextView mqttLastUpdate;
    private TextView mqttSequence;
    private TextView sampleDetail;
    private TextView localDetail;
    private TextView localValue;
    private TextView diagnosticsText;
    private TextView digitalKeyStatus;
    private TextView brokerValue;
    private TextView vehicleValue;
    private TextView topicValue;
    private TextView intervalValue;
    private final Map<String, TextView> metricValues = new LinkedHashMap<>();

    private final SharedPreferences.OnSharedPreferenceChangeListener preferenceListener = (shared, key) -> {
        if (key == null || key.startsWith("status") || key.startsWith("last") || key.startsWith("active")
                || key.startsWith("local") || "collectorRunning".equals(key) || "mqttEnabled".equals(key)
                || "broker".equals(key) || "vehicleId".equals(key) || "topic".equals(key) || "intervalMs".equals(key)) {
            runOnUiThread(this::render);
        }
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        prefs = getSharedPreferences(CollectorService.PREFS, MODE_PRIVATE);
        Window window = getWindow();
        window.setStatusBarColor(Color.rgb(242, 246, 251));
        window.setNavigationBarColor(Color.rgb(242, 246, 251));
        if (Build.VERSION.SDK_INT >= 23) window.getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);
        buildUi();
        render();
    }

    @Override protected void onResume() {
        super.onResume();
        prefs.registerOnSharedPreferenceChangeListener(preferenceListener);
        render();
    }

    @Override protected void onPause() {
        prefs.unregisterOnSharedPreferenceChangeListener(preferenceListener);
        super.onPause();
    }

    private void buildUi() {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setBackgroundColor(Color.rgb(242, 246, 251));
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(dp(18), dp(18), dp(18), dp(24));
        scroll.addView(page, new ScrollView.LayoutParams(-1, -2));

        TextView eyebrow = text("VEHICLE BRIDGE  /  READ-ONLY", 11, Color.rgb(86, 105, 130), true);
        eyebrow.setLetterSpacing(0.08f);
        page.addView(eyebrow);
        TextView title = text("车辆概览", 28, Color.rgb(20, 37, 60), true);
        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(-1, -2);
        titleLp.topMargin = dp(4);
        page.addView(title, titleLp);
        TextView intro = text("车端采样、MQTT PUBACK 与局域网传输分别展示", 14, Color.rgb(101, 117, 139), false);
        LinearLayout.LayoutParams introLp = new LinearLayout.LayoutParams(-1, -2);
        introLp.topMargin = dp(4);
        introLp.bottomMargin = dp(16);
        page.addView(intro, introLp);

        LinearLayout mqttCard = card(page, "采集服务与 MQTT");
        mqttHeadline = text("未启动", 20, Color.rgb(20, 37, 60), true);
        mqttCard.addView(mqttHeadline);
        mqttDetail = text("等待采集服务状态", 13, Color.rgb(83, 101, 125), false);
        addTop(mqttCard, mqttDetail, 6);
        LinearLayout metadata = row(mqttCard);
        mqttSource = text("数据源：—", 12, Color.rgb(74, 92, 118), true);
        mqttSequence = text("序号：—", 12, Color.rgb(74, 92, 118), true);
        metadata.addView(mqttSource, new LinearLayout.LayoutParams(0, -2, 1));
        metadata.addView(mqttSequence, new LinearLayout.LayoutParams(0, -2, 1));
        mqttLastUpdate = text("最近成功发布：—", 12, Color.rgb(101, 117, 139), false);
        addTop(mqttCard, mqttLastUpdate, 8);

        LinearLayout actions = row(mqttCard);
        Button start = button("启动采集", true);
        Button stop = button("停止", false);
        Button settings = button("连接设置", false);
        actions.addView(start, actionLayout(1f, 5));
        actions.addView(stop, actionLayout(0.72f, 5));
        actions.addView(settings, actionLayout(1f, 0));
        start.setOnClickListener(v -> startCollector());
        stop.setOnClickListener(v -> stopCollector());
        settings.setOnClickListener(v -> openSettings());

        LinearLayout localCard = card(page, "局域网传输");
        localDetail = text("LAN 尚未启动", 13, Color.rgb(74, 92, 118), false);
        localCard.addView(localDetail);
        Button reconnect = button("手动重连手机 TCP", false);
        addTop(localCard, reconnect, 8);
        reconnect.setOnClickListener(v -> reconnectLocal());

        LinearLayout vehicleCard = card(page, "车辆状态指标");
        TextView vehicleNote = text("最近一次只读采样；每条链路的提交状态在上方单独展示。", 12, Color.rgb(101, 117, 139), false);
        vehicleCard.addView(vehicleNote);
        sampleDetail = text("尚未采样", 12, Color.rgb(74, 92, 118), true); addTop(vehicleCard, sampleDetail, 6);
        addMetricPair(vehicleCard, "speedKph", "车速", " km/h", "socPct", "动力电池", "%");
        addMetricPair(vehicleCard, "batteryRangeKm", "纯电续航", " km", "fuelPct", "燃油余量", "%");
        addMetricPair(vehicleCard, "fuelRangeKm", "燃油续航", " km", "totalMileageKmRaw", "总里程（原始值）", "");
        addMetricPair(vehicleCard, "evMileageRaw", "EV 里程（原始值）", "", "hevMileageRaw", "HEV 里程（原始值）", "");
        addMetricPair(vehicleCard, "acTempC", "空调设定温度", " °C", "insideTempC", "车内温度", " °C");
        addMetricPair(vehicleCard, "outsideTempC", "车外温度", " °C", "batteryHighTempC", "电池高温", " °C");
        addMetricPair(vehicleCard, "batteryLowTempC", "电池低温", " °C", "chargeVoltageV", "充电电压", " V");
        addMetricPair(vehicleCard, "batteryCapacityAh", "电池容量字段", " Ah", "chargeCurrentA", "充电电流", " A");
        addMetricPair(vehicleCard, "epbState", "EPB 状态码", "", "chargerConnected", "充电连接字段", "");
        addMetricPair(vehicleCard, "doorLockFrontLeft", "左前门锁字段", "", "acPowerState", "空调电源字段", "");

        LinearLayout configCard = card(page, "连接配置");
        brokerValue = settingValue(configCard, "Broker");
        vehicleValue = settingValue(configCard, "车辆 ID");
        topicValue = settingValue(configCard, "发布 Topic");
        intervalValue = settingValue(configCard, "MQTT 采样间隔");
        localValue = settingValue(configCard, "手机局域网 / 应答");
        TextView configHint = text("修改连接参数请进入设置页；本页不会覆盖已保存配置。", 12, Color.rgb(101, 117, 139), false);
        addTop(configCard, configHint, 8);
        Button editConfig = button("打开采集设置", true);
        addTop(configCard, editConfig, 10);
        editConfig.setOnClickListener(v -> openSettings());

        LinearLayout diagnosticCard = card(page, "诊断信息");
        diagnosticsText = text("暂无诊断记录。", 13, Color.rgb(74, 92, 118), false);
        diagnosticsText.setTextIsSelectable(true);
        diagnosticCard.addView(diagnosticsText);

        LinearLayout keyCard = card(page, "BLE 数字钥匙");
        TextView keyStatus = text("入口状态：检查独立蓝牙诊断模块…", 15, Color.rgb(20, 37, 60), true);
        digitalKeyStatus = keyStatus;
        keyCard.addView(keyStatus);
        TextView keyNote = text("操作状态以数字钥匙页面现场显示为准；认证与车控流程尚未在此看板验证。", 12, Color.rgb(101, 117, 139), false);
        addTop(keyCard, keyNote, 6);
        Button keyButton = button("打开数字钥匙页面", true);
        addTop(keyCard, keyButton, 10);
        keyButton.setOnClickListener(v -> openDigitalKey());

        TextView footer = text("数据只读展示 · 演示源与 BYD 数据源按快照 source 字段区分", 11, Color.rgb(120, 135, 154), false);
        footer.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams footerLp = new LinearLayout.LayoutParams(-1, -2);
        footerLp.topMargin = dp(2);
        page.addView(footer, footerLp);
        setContentView(scroll);
    }

    private LinearLayout card(LinearLayout parent, String heading) {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(dp(16), dp(15), dp(16), dp(16));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(18));
        bg.setStroke(dp(1), Color.rgb(229, 235, 243));
        box.setBackground(bg);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.bottomMargin = dp(12);
        parent.addView(box, lp);
        TextView headingView = text(heading, 16, Color.rgb(35, 55, 81), true);
        headingView.setPadding(0, 0, 0, dp(11));
        box.addView(headingView);
        return box;
    }

    private void addMetricPair(LinearLayout parent, String keyA, String labelA, String suffixA,
                               String keyB, String labelB, String suffixB) {
        LinearLayout pair = row(parent);
        pair.setGravity(Gravity.TOP);
        pair.addView(metricTile(keyA, labelA, suffixA), new LinearLayout.LayoutParams(0, dp(72), 1));
        View gap = new View(this);
        pair.addView(gap, new LinearLayout.LayoutParams(dp(9), 1));
        pair.addView(metricTile(keyB, labelB, suffixB), new LinearLayout.LayoutParams(0, dp(72), 1));
    }

    private View metricTile(String key, String label, String suffix) {
        LinearLayout tile = new LinearLayout(this);
        tile.setOrientation(LinearLayout.VERTICAL);
        tile.setGravity(Gravity.CENTER_VERTICAL);
        tile.setPadding(dp(11), dp(7), dp(8), dp(7));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.rgb(244, 247, 251));
        bg.setCornerRadius(dp(12));
        tile.setBackground(bg);
        TextView labelView = text(label, 11, Color.rgb(101, 117, 139), false);
        TextView valueView = text("—", 17, Color.rgb(25, 46, 73), true);
        tile.addView(labelView);
        LinearLayout.LayoutParams valueLp = new LinearLayout.LayoutParams(-1, -2);
        valueLp.topMargin = dp(3);
        tile.addView(valueView, valueLp);
        metricValues.put(key, valueView);
        valueView.setTag(suffix);
        return tile;
    }

    private TextView settingValue(LinearLayout parent, String label) {
        LinearLayout line = row(parent);
        line.setPadding(0, dp(5), 0, dp(5));
        TextView key = text(label, 12, Color.rgb(101, 117, 139), false);
        TextView value = text("—", 12, Color.rgb(42, 62, 88), true);
        value.setGravity(Gravity.RIGHT);
        line.addView(key, new LinearLayout.LayoutParams(0, -2, 0.8f));
        line.addView(value, new LinearLayout.LayoutParams(0, -2, 1.2f));
        return value;
    }

    private LinearLayout row(LinearLayout parent) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = dp(3);
        parent.addView(row, lp);
        return row;
    }

    private Button button(String label, boolean primary) {
        Button button = new Button(this);
        button.setText(label);
        button.setAllCaps(false);
        button.setTextSize(12);
        button.setMinHeight(dp(44));
        button.setPadding(dp(5), 0, dp(5), 0);
        if (primary) {
            button.setTextColor(Color.WHITE);
            button.setBackgroundTintList(android.content.res.ColorStateList.valueOf(Color.rgb(31, 105, 204)));
        }
        return button;
    }

    private LinearLayout.LayoutParams actionLayout(float weight, int rightGapDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, dp(46), weight);
        if (rightGapDp > 0) lp.rightMargin = dp(rightGapDp);
        lp.topMargin = dp(13);
        return lp;
    }

    private TextView text(String value, float size, int color, boolean bold) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextSize(size);
        view.setTextColor(color);
        if (bold) view.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        view.setIncludeFontPadding(true);
        return view;
    }

    private void addTop(LinearLayout parent, View child, int marginDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = dp(marginDp);
        parent.addView(child, lp);
    }

    private int dp(float value) { return (int)(getResources().getDisplayMetrics().density * value + 0.5f); }

    private void render() {
        if (prefs == null || mqttHeadline == null) return;
        renderDigitalKeyStatus();
        boolean running = prefs.getBoolean("collectorRunning", false);
        boolean useMqtt = prefs.getBoolean(running ? "activeMqttEnabled" : "mqttEnabled", true);
        boolean useLocal = prefs.getBoolean(running ? "activeLocalEnabled" : "localEnabled", false);
        String status = prefs.getString("status", "未启动"), error = prefs.getString("lastError", "");
        mqttHeadline.setText(running ? "采集服务运行中" : "已停止 / 尚未启动");
        mqttHeadline.setTextColor(running ? Color.rgb(27, 139, 96) : Color.rgb(84, 101, 124));
        String detail = status + "\nMQTT " + (useMqtt ? "启用" : "关闭") + " / LAN " + (useLocal ? "启用" : "关闭")
                + "\n" + prefs.getString("lastMqttStatus", "MQTT 尚未启动");
        if (!error.isEmpty()) detail += "\n最近错误：" + error;
        mqttDetail.setText(detail);
        String configuredId = prefs.getString("activeVehicleId", prefs.getString("vehicleId", "VEHICLE_ID"));
        mqttSource.setText("车辆：" + nonEmpty(configuredId, "VEHICLE_ID"));
        mqttSequence.setText("MQTT PUBACK seq=" + prefs.getLong("lastPublishedSequence", 0L));
        mqttLastUpdate.setText("最近 Broker PUBACK：" + formatTime(prefs.getLong("lastPublishedAt", 0L)));
        String localError = prefs.getString("lastLocalError", "");
        String delivery = prefs.getString("lastLocalDelivery", "");
        String deliveryText = "UDP_SUBMITTED".equals(delivery) ? "UDP 数据报已提交"
                : "TCP_CHUNKS_ACKNOWLEDGED_END_WRITTEN".equals(delivery) ? "TCP 分包已 ACK，END 已写入" : "尚无提交记录";
        localDetail.setText(prefs.getString("lastLocalStatus", "LAN 尚未启动")
                + "\nUDP 监听：" + prefs.getBoolean("localUdpListening", false) + " / TCP 连接：" + prefs.getBoolean("localTcpConnected", false)
                + "\n当前应答：" + prefs.getString("activeLocalReplyTransport", "UDP")
                + "\n历史传输：" + deliveryText + " / " + prefs.getString("lastLocalTransport", "—")
                + "\nseq=" + prefs.getLong("lastLocalSequence", 0L) + " / " + formatTime(prefs.getLong("lastLocalAt", 0L))
                + "\n字节=" + prefs.getInt("lastLocalBytes", 0) + " / 已确认分包=" + prefs.getInt("lastLocalAcknowledgedChunks", 0)
                + (localError.isEmpty() ? "" : "\n最近 LAN 错误：" + localError) + "\n手机业务收包需单独验证。");
        long seq = prefs.getLong("lastSampleSequence", 0L);
        sampleDetail.setText("采样 seq=" + seq + " / " + prefs.getString("lastSampleSource", "尚无来源")
                + "\n最近采样：" + formatTime(prefs.getLong("lastSampleAt", 0L)));
        String broker = prefs.getString(running ? "activeBroker" : "broker", "");
        String topic = prefs.getString(running ? "activeTopic" : "topic", "");
        if (brokerValue != null) brokerValue.setText(useMqtt ? nonEmpty(broker, "未配置") : "MQTT 已关闭");
        if (vehicleValue != null) vehicleValue.setText(nonEmpty(configuredId, "VEHICLE_ID"));
        if (topicValue != null) topicValue.setText(useMqtt ? nonEmpty(topic, "未配置") : "MQTT 已关闭");
        if (intervalValue != null) intervalValue.setText(Math.max(1000, prefs.getInt("intervalMs", 2000)) + " ms");
        if (localValue != null) localValue.setText(useLocal ? nonEmpty(prefs.getString(running ? "activeLocalPhoneHost" : "localPhoneHost", ""), "未配置")
                + " / " + prefs.getString(running ? "activeLocalReplyTransport" : "localReplyTransport", "UDP") : "LAN 已关闭");
        String serialized = prefs.getString("lastSampleEnvelope", "");
        if (serialized.isEmpty()) {
            resetMetrics(); diagnosticsText.setText(error.isEmpty() ? "暂无采样快照或诊断记录。" : "最近错误：" + error); return;
        }
        try {
            JSONObject envelope = new JSONObject(serialized);
            JSONObject metrics = envelope.optJSONObject("metrics");
            if (metrics == null) metrics = new JSONObject();
            for (Map.Entry<String, TextView> entry : metricValues.entrySet()) {
                TextView value = entry.getValue(); String key = entry.getKey();
                value.setText(metrics.has(key) && !metrics.isNull(key) ? formatMetric(metrics.get(key)) + String.valueOf(value.getTag()) : "—");
            }
            String source = envelope.optString("source", "unknown");
            sampleDetail.setText("采样 seq=" + envelope.optLong("sequence", seq) + " / source=" + source
                    + "\n最近采样：" + formatTime(prefs.getLong("lastSampleAt", 0L)));
            JSONArray diagnostics = envelope.optJSONArray("diagnostics");
            StringBuilder diag = new StringBuilder("schema: ").append(envelope.optString("schema", "—"))
                    .append("\nsource: ").append(source).append("\nvehicleId: ").append(envelope.optString("vehicleId", configuredId));
            if (diagnostics != null && diagnostics.length() > 0) {
                diag.append("\n\n采集诊断："); int limit = Math.min(diagnostics.length(), 12);
                for (int i = 0; i < limit; i++) diag.append("\n• ").append(diagnostics.optString(i, ""));
                if (diagnostics.length() > limit) diag.append("\n…另有 ").append(diagnostics.length() - limit).append(" 条");
            } else diag.append("\n\n采集诊断：无");
            String lastTopic = prefs.getString("lastPublishedTopic", "");
            if (!lastTopic.isEmpty()) diag.append("\n历史 MQTT PUBACK Topic：").append(lastTopic);
            diagnosticsText.setText(diag.toString());
        } catch (JSONException e) { resetMetrics(); diagnosticsText.setText("快照解析错误：" + e.getMessage()); }
    }
    private static String formatTime(long at) {
        return at > 0 ? DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.MEDIUM).format(new Date(at)) : "尚无记录";
    }

    private void renderDigitalKeyStatus() {
        if (digitalKeyStatus == null) return;
        PackageManager packageManager = getPackageManager();
        boolean installed;
        try {
            packageManager.getApplicationInfo(DIAGNOSTICS_PACKAGE, 0);
            installed = true;
        } catch (PackageManager.NameNotFoundException e) {
            installed = false;
        }
        if (!installed) {
            digitalKeyStatus.setText("入口状态：独立蓝牙诊断模块未安装");
        } else if (packageManager.getLaunchIntentForPackage(DIAGNOSTICS_PACKAGE) == null) {
            digitalKeyStatus.setText("入口状态：独立蓝牙诊断模块已安装，但未发现可启动页面");
        } else {
            digitalKeyStatus.setText("入口状态：独立蓝牙诊断模块已安装（状态以独立数字钥匙页面为准）");
        }
    }

    private String formatMetric(Object value) {
        if (value instanceof Number) {
            double number = ((Number)value).doubleValue();
            if (Math.rint(number) == number) return String.format(Locale.getDefault(), "%.0f", number);
            return String.format(Locale.getDefault(), "%.1f", number);
        }
        return String.valueOf(value);
    }

    private void resetMetrics() {
        for (TextView view : metricValues.values()) view.setText("—");
    }

    private String nonEmpty(String value, String fallback) {
        return value == null || value.trim().length() == 0 ? fallback : value;
    }

    private void startCollector() {
        try { CollectorService.readRunSettings(prefs); }
        catch (IllegalArgumentException e) { Toast.makeText(this, e.getMessage(), Toast.LENGTH_LONG).show(); openSettings(); return; }
        Intent intent = new Intent(this, CollectorService.class);
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent); else startService(intent);
        Toast.makeText(this, "已按 MQTT / LAN 开关请求启动", Toast.LENGTH_SHORT).show();
    }

    private void stopCollector() {
        stopService(new Intent(this, CollectorService.class));
        prefs.edit().putBoolean("collectorRunning", false).putString("status", "已停止；旧请求已取消")
                .putString("lastMqttStatus", "MQTT 已停止").putString("lastLocalStatus", "LOCAL_STOPPED")
                .putBoolean("localTcpConnected", false).putBoolean("localUdpListening", false).apply();
        Toast.makeText(this, "已请求停止采集服务", Toast.LENGTH_SHORT).show();
    }

    private void reconnectLocal() {
        if (!prefs.getBoolean("collectorRunning", false) || !prefs.getBoolean("activeLocalEnabled", false)) {
            Toast.makeText(this, "请先在设置页启用局域网并保存启动", Toast.LENGTH_SHORT).show(); return;
        }
        Intent intent = new Intent(this, CollectorService.class).setAction(CollectorService.ACTION_RECONNECT_LOCAL_TCP);
        if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent); else startService(intent);
        Toast.makeText(this, "已请求 TCP 重连，沿用当前运行配置", Toast.LENGTH_SHORT).show();
    }

    private void openSettings() {
        startActivity(new Intent(this, MainActivity.class));
    }

    private void openDigitalKey() {
        Intent launcher = getPackageManager().getLaunchIntentForPackage(DIAGNOSTICS_PACKAGE);
        if (launcher == null) {
            if (digitalKeyStatus != null) digitalKeyStatus.setText("入口状态：独立蓝牙诊断模块未安装");
            Toast.makeText(this, "数字钥匙诊断模块尚未安装。", Toast.LENGTH_LONG).show();
            return;
        }
        launcher.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        try {
            startActivity(launcher);
        } catch (ActivityNotFoundException e) {
            if (digitalKeyStatus != null) digitalKeyStatus.setText("入口状态：诊断模块启动失败");
            Toast.makeText(this, "当前安装包中未找到蓝牙诊断入口。", Toast.LENGTH_LONG).show();
        }
    }
}
