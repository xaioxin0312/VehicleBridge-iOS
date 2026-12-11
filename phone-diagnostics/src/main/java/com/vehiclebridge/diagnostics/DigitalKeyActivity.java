package com.vehiclebridge.diagnostics;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.location.LocationManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.text.InputFilter;
import android.text.InputType;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Switch;
import com.vehiclebridge.diagnostics.ble.DigitalKeyController;
import com.vehiclebridge.diagnostics.ble.ProximityPreview;
import com.vehiclebridge.proximity.ProximityPolicy;
import com.vehiclebridge.protocol.DkControlFrames;
import java.util.ArrayList;
import java.util.List;

/** Separate foreground page. External Intents supply neither credentials nor control commands. */
public final class DigitalKeyActivity extends Activity {
    private static final int PERMISSIONS = 31;
    private final Handler main = new Handler(Looper.getMainLooper());
    private DigitalKeyController controller;
    private LinearLayout devices;
    private TextView binding, status, selection, state, profile, events;
    private EditText json;
    private EditText nearDbm, farDbm, nearDwell, farDwell;
    private Switch previewEnabled;
    private TextView previewOutput;
    private Button authenticate, wake, random, lock, unlock, recover, scan;
    private boolean visible;
    private boolean renderPosted;
    private AlertDialog currentDialog;

    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        buildUi();
        controller = new DigitalKeyController(this, this::scheduleRender);
        render();
    }
    private void buildUi() {
        int padding = (int) (16 * getResources().getDisplayMetrics().density);
        ScrollView scroll = new ScrollView(this);
        LinearLayout page = new LinearLayout(this); page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(padding, padding, padding, padding); scroll.addView(page); setContentView(scroll);
        scroll.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                android.graphics.Insets bars = insets.getInsets(android.view.WindowInsets.Type.systemBars()
                        | android.view.WindowInsets.Type.displayCutout());
                page.setPadding(padding + bars.left, padding + bars.top, padding + bars.right, padding + bars.bottom);
            } else page.setPadding(padding + insets.getSystemWindowInsetLeft(), padding + insets.getSystemWindowInsetTop(),
                    padding + insets.getSystemWindowInsetRight(), padding + insets.getSystemWindowInsetBottom());
            return insets;
        }); scroll.requestApplyInsets();
        text(page, "VehicleBridge 前台数字钥匙", 23);
        text(page, "手动车控只在此页面前台执行。凭据、设备地址、精确 GATT UUID 和计数均须本机显式配置；实车互通待验证。靠近/离开仅有默认关闭的离线策略预览。", 15);
        button(page, "返回只读诊断 / 导出 GATT JSON", view -> startActivity(new Intent(this, MainActivity.class)));
        button(page, "临时下车：暂停扫描、连接与预览", view -> {
            previewEnabled.setChecked(false); controller.pauseTemporarily(); render();
        });
        button(page, "显式恢复（仍需手动扫描 / 认证）", view -> { controller.resumeExplicitly(); render(); });
        text(page, "1. 本机绑定", 19);
        binding = text(page, "", 14);
        text(page, "粘贴绑定 JSON：dkey 为 32 位 ASCII hex，keyNumber 为 0–255 整数。认证另需 deviceAddress 和 gatt.serviceUuid/writeUuid/notifyUuid；控制另需已核对的 initialCounter（0–65535）。UUID、地址和计数无车型默认值。dkey 不进入诊断导出或日志。", 14);
        json = new EditText(this);
        json.setHint("{\"dkey\":\"[32_HEX]\",\"keyNumber\":0,\"deviceAddress\":\"[MAC]\",\"initialCounter\":0,\"gatt\":{\"serviceUuid\":\"[UUID]\",\"writeUuid\":\"[UUID]\",\"notifyUuid\":\"[UUID]\"}}");
        json.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD
                | InputType.TYPE_TEXT_FLAG_MULTI_LINE | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        json.setSingleLine(false); json.setMinLines(3); json.setMaxLines(7);
        json.setFilters(new InputFilter[] {new InputFilter.LengthFilter(16384)});
        json.setSaveEnabled(false);
        if (Build.VERSION.SDK_INT >= 26) json.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        page.addView(json);
        button(page, "校验并加密保存 JSON", view -> {
            String input = json.getText().toString(); json.getText().clear(); controller.importBinding(input);
        });
        button(page, "删除本机绑定", view -> dialog("删除绑定", "删除当前手机的加密绑定；车辆侧钥匙保持原状。结果未知时先完成实车核实。",
                "删除", () -> controller.deleteBinding()));
        text(page, "2. 扫描与只读发现", 19);
        scan = button(page, "扫描附近设备（15 秒）", view -> { if (permissionsReady()) controller.startScan(); });
        button(page, "停止扫描 / 断开会话", view -> controller.stop("手动停止；已发送控制若未取得匹配 ACK，将保持结果未知闭锁"));
        selection = text(page, "", 14);
        devices = new LinearLayout(this); devices.setOrientation(LinearLayout.VERTICAL); page.addView(devices);
        text(page, "3. 显式认证", 19);
        authenticate = button(page, "按绑定配置连接并订阅通知", view -> {
            if (!permissionsReady()) return;
            dialog("连接配置通道", "仅使用绑定内设备地址及精确 GATT 配置。本步骤将订阅通知，不发送开关锁命令。",
                    "连接", () -> controller.connectAuthentication());
        });
        wake = button(page, "发送 DK 唤醒", view -> controller.wake());
        random = button(page, "发送新随机数并进行 DK 认证", view -> controller.randomAndAuthenticate());
        text(page, "4. 手动控制", 19);
        text(page, "每个认证连接最多一条控制，无自动重发。ACK 仅代表匹配的协议回执，实际锁态需核实。控制前请确认车辆停稳及人员、门盖状态。", 14);
        unlock = button(page, "手动解锁", view -> confirmControl(DkControlFrames.Command.UNLOCK));
        lock = button(page, "手动锁车", view -> confirmControl(DkControlFrames.Command.LOCK));
        recover = button(page, "实车核实后解除结果未知闭锁", view -> dialog("实车核实与显式恢复",
                "确认你已在车辆旁核实本次实际锁态并处理门盖/人员状态。恢复只清除本机闭锁；不会发车控命令或回退计数，下一次必须重新认证。",
                "已核实，恢复", () -> controller.recoverAfterPhysicalCheck()));
        status = text(page, "", 16); state = text(page, "", 14);
        profile = text(page, "", 12); profile.setTextIsSelectable(true);
        events = text(page, "", 12);
        text(page, "5. 靠近 / 离开策略离线预览", 19);
        text(page, "自动发送：关闭。当前缺少可信驻车证据及命令关联实际锁态；0x3D 电源字段和控制 ACK 均不替代这些证据。此处全部输入为离线样例，不读取扫描 RSSI、不连接 BLE、不消费控制计数。", 14);
        previewEnabled = new Switch(this); previewEnabled.setText("启用离线样例预览（默认关闭）");
        previewEnabled.setChecked(false); previewEnabled.setSaveEnabled(false); page.addView(previewEnabled);
        nearDbm = parameter(page, "靠近阈值 dBm（far < near，范围 -127..0）", "-70", true);
        farDbm = parameter(page, "离开阈值 dBm", "-82", true);
        nearDwell = parameter(page, "靠近持续时间 ms（100..60000）", "1000", false);
        farDwell = parameter(page, "离开持续时间 ms（100..60000）", "5000", false);
        button(page, "预览靠近：样例车锁已锁", view -> preview(false, false));
        button(page, "预览离开：驻车证据未知", view -> preview(true, false));
        button(page, "预览离开：仅样例含驻车和门盖关闭", view -> preview(true, true));
        previewOutput = text(page, "预览关闭；未生成候选。实际自动发送保持关闭。", 14);
        previewEnabled.setOnCheckedChangeListener((view, enabled) -> previewOutput.setText(enabled
                ? "离线预览已启用；设置阈值后选择样例。实际自动发送保持关闭。"
                : "预览关闭；未生成候选。实际自动发送保持关闭。"));
    }
    private EditText parameter(LinearLayout page, String label, String value, boolean signed) {
        text(page, label, 14); EditText field = new EditText(this);
        field.setInputType(InputType.TYPE_CLASS_NUMBER | (signed ? InputType.TYPE_NUMBER_FLAG_SIGNED
                | InputType.TYPE_NUMBER_FLAG_DECIMAL : 0));
        field.setSingleLine(true); field.setText(value); field.setSaveEnabled(false);
        field.setFilters(new InputFilter[] {new InputFilter.LengthFilter(12)}); page.addView(field); return field;
    }
    private void preview(boolean far, boolean stationary) {
        if (controller.temporarilyPaused()) { previewOutput.setText("临时下车暂停中；先显式恢复。未连接、未发送。"); return; }
        if (!previewEnabled.isChecked()) { previewOutput.setText("请先显式启用离线样例预览；实际自动发送保持关闭。"); return; }
        try {
            ProximityPolicy.Config config = ProximityPreview.config(Double.parseDouble(nearDbm.getText().toString()),
                    Double.parseDouble(farDbm.getText().toString()), Long.parseLong(nearDwell.getText().toString()),
                    Long.parseLong(farDwell.getText().toString()));
            ProximityPreview.Result result = ProximityPreview.run(config, true, far, stationary);
            previewOutput.setText(result.candidate == null
                    ? "离线样例：没有候选。离开锁车要求驻车、已解锁和门盖关闭证据。实际发送=0。"
                    : "离线候选：" + result.candidate.action + "；EMA 及停留门槛已满足。\n仅为策略提案；实际发送=0，实际车锁状态未确认。参数只在本页面有效。");
        } catch (IllegalArgumentException problem) {
            previewOutput.setText("参数未通过校验：-127 ≤ far < near ≤ 0；停留时间 100..60000 ms。实际发送=0。");
        }
    }
    private TextView text(LinearLayout page, String value, int size) {
        TextView view = new TextView(this); view.setText(value); view.setTextSize(size);
        int margin = (int) (6 * getResources().getDisplayMetrics().density);
        view.setPadding(0, margin, 0, margin); page.addView(view); return view;
    }
    private Button button(LinearLayout page, String title, View.OnClickListener action) {
        Button view = new Button(this); view.setText(title); view.setOnClickListener(action); page.addView(view); return view;
    }
    private void dialog(String title, String description, String action, Runnable accepted) {
        if (!visible) return;
        if (currentDialog != null) currentDialog.dismiss();
        currentDialog = new AlertDialog.Builder(this).setTitle(title).setMessage(description)
                .setNegativeButton("返回", null).setPositiveButton(action, (dialog, which) -> {
                    if (visible) accepted.run();
                }).create();
        currentDialog.show();
    }
    private void confirmControl(DkControlFrames.Command command) {
        if (!controller.canControl()) return;
        dialog(command == DkControlFrames.Command.LOCK ? "手动锁车" : "手动解锁",
                "确认车辆停稳，并在车辆旁观察执行结果。命令只发送一次；8 秒未收到匹配 ACK 会进入持久结果未知闭锁。",
                "确认发送一次", () -> { if (permissionsReady()) controller.control(command); });
    }
    @Override protected void onStart() {
        super.onStart(); visible = true; controller.setForeground(true); render();
    }
    @Override protected void onStop() {
        visible = false;
        if (currentDialog != null) { currentDialog.dismiss(); currentDialog = null; }
        json.getText().clear(); previewEnabled.setChecked(false); controller.setForeground(false);
        main.removeCallbacksAndMessages(null); renderPosted = false; super.onStop();
    }
    private void scheduleRender() {
        if (!visible || renderPosted) return;
        renderPosted = true; main.postDelayed(() -> { renderPosted = false; if (visible) render(); }, 300);
    }
    private void render() {
        if (controller == null) return;
        binding.setText(controller.bindingSummary());
        status.setText("阶段：" + controller.phase() + "\n" + controller.message()
                + (controller.unknownResult() ? "\n结果未知闭锁已生效：先核实实车并显式恢复。" : ""));
        state.setText("实际锁态：\n" + controller.vehicleState()); profile.setText(controller.profile()); events.setText(controller.events());
        DigitalKeyController.DeviceRow selected = controller.selected();
        selection.setText(selected == null ? "尚未选择设备；点下面设备仅进行只读 GATT 发现" :
                "所选：" + selected.name + "\n" + selected.address + "；RSSI=" + selected.rssi);
        devices.removeAllViews();
        for (DigitalKeyController.DeviceRow row : controller.devices()) {
            button(devices, row.name + "  " + row.rssi + " dBm\n" + row.address, view -> {
                if (permissionsReady()) controller.inspect(row.address);
            });
        }
        scan.setEnabled(controller.hasAdapter() && !controller.scanning() && !controller.temporarilyPaused());
        previewEnabled.setEnabled(!controller.temporarilyPaused());
        authenticate.setEnabled(controller.canConnectAuthentication()); wake.setEnabled(controller.canWake());
        random.setEnabled(controller.canRandom()); lock.setEnabled(controller.canControl()); unlock.setEnabled(controller.canControl());
        recover.setEnabled(controller.unknownResult());
    }
    private boolean permissionsReady() {
        List<String> missing = new ArrayList<>();
        if (Build.VERSION.SDK_INT >= 31) {
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) != PackageManager.PERMISSION_GRANTED) missing.add(Manifest.permission.BLUETOOTH_SCAN);
            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) missing.add(Manifest.permission.BLUETOOTH_CONNECT);
        }
        if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) missing.add(Manifest.permission.ACCESS_COARSE_LOCATION);
        if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) missing.add(Manifest.permission.ACCESS_FINE_LOCATION);
        if (!missing.isEmpty()) { requestPermissions(missing.toArray(new String[0]), PERMISSIONS); return false; }
        try {
            android.bluetooth.BluetoothManager manager = (android.bluetooth.BluetoothManager) getSystemService(BLUETOOTH_SERVICE);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            if (adapter == null) return false;
            if (!adapter.isEnabled()) { startActivity(new Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)); return false; }
            LocationManager location = (LocationManager) getSystemService(LOCATION_SERVICE);
            if (location == null || (!location.isProviderEnabled(LocationManager.GPS_PROVIDER)
                    && !location.isProviderEnabled(LocationManager.NETWORK_PROVIDER))) {
                startActivity(new Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)); return false;
            }
            return true;
        } catch (SecurityException | android.content.ActivityNotFoundException problem) {
            controller.stop("请在系统设置核对蓝牙、位置服务与附近设备权限"); return false;
        }
    }
    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == PERMISSIONS) controller.stop("权限选择已完成；点击扫描继续。精确位置用于系统 BLE 扫描，本模块不读取位置坐标");
    }
}
