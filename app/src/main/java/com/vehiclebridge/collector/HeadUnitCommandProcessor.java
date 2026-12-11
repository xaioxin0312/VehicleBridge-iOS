package com.vehiclebridge.collector;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.Map;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Runs only on the collector worker. Owns read-only dispatch, durable UUID dedupe and business receipts. */
public final class HeadUnitCommandProcessor {
    private static final int CACHE_LIMIT = 128;
    public interface Actions {
        boolean active();
        long now();
        /** Return only after freshly collected vehiclebridge/1 state receives its matching PUBACK. */
        long collectAndPublish() throws Exception;
        void publishReply(String json) throws Exception;
    }
    public interface CacheStore { String load(); void save(String json); }
    private static final class Entry {
        final String requestId, action;
        final long issuedAt, expiresAt;
        final String result;
        Entry(HeadUnitCommand command, String result) {
            requestId = command.requestId; action = command.action; issuedAt = command.issuedAt;
            expiresAt = command.expiresAt; this.result = result;
        }
        Entry(JSONObject json) throws JSONException {
            requestId = json.getString("requestId"); action = json.getString("action");
            issuedAt = json.getLong("issuedAt"); expiresAt = json.getLong("expiresAt"); result = json.getString("result");
        }
        boolean matches(HeadUnitCommand command) { return action.equals(command.action) && issuedAt == command.issuedAt && expiresAt == command.expiresAt; }
    }
    private final String vehicleId, commandTopic;
    private final Actions actions;
    private final CacheStore store;
    private final LinkedHashMap<String, Entry> cache = new LinkedHashMap<>();
    private String restoreDiagnostic = "";

    public HeadUnitCommandProcessor(String vehicleId, String commandTopic, Actions actions, CacheStore store) {
        PairingConfig.validateVehicleId(vehicleId); PairingConfig.validateTopic(commandTopic);
        this.vehicleId = vehicleId; this.commandTopic = commandTopic; this.actions = actions; this.store = store;
        restore();
    }
    public String restoreDiagnostic() { return restoreDiagnostic; }
    /** Invalid/retained/other-target input is recorded without any vehicle read or forged business receipt. */
    public String handle(String topic, byte[] payload, int qos, boolean retained) throws Exception {
        ensureActive();
        if (!commandTopic.equals(topic)) return "忽略非实际命令主题";
        if (retained) return "忽略 retained 命令";
        final HeadUnitCommand command;
        try { command = HeadUnitCommand.parse(payload, vehicleId); }
        catch (JSONException | IllegalArgumentException e) { return "忽略无效命令：" + e.getMessage(); }
        if (!command.legacy && qos != 1) return "忽略新合同非 QoS 1 命令";
        if (command.legacy) {
            actions.collectAndPublish(); ensureActive();
            return "旧文本只读查询已发布；无 requestId 业务回执";
        }
        Entry previous = cache.get(command.cacheKey());
        if (previous != null) {
            if (!previous.matches(command)) return "忽略 requestId 重用且内容不同的命令";
            actions.publishReply(previous.result); ensureActive();
            return "重复 requestId 返回既有最终回执；未重复采样";
        }
        String timeError = command.timeFailure(actions.now());
        if (!timeError.isEmpty()) { finish(command, "expired", null, timeError); return timeError; }
        if (!"snapshot".equals(command.action)) {
            finish(command, "unsupported", null, "当前仅实现只读 snapshot；该动作未实现");
            return "未知动作已回 unsupported";
        }
        // Reserve before any publish/read. A process death or generation cancellation never re-executes this UUID.
        remember(command, result(command, "failed", null, "断线、停止或重启前结果待核验；请使用新 UUID 查询"));
        try {
            ensureActive(); actions.publishReply(result(command, "received", null, "车机已验证并接收只读查询"));
            ensureActive();
            timeError = command.timeFailure(actions.now());
            if (!timeError.isEmpty()) { finish(command, "expired", null, timeError); return timeError; }
            long sequence = actions.collectAndPublish();
            ensureActive();
            if (sequence <= 0) throw new IOException("采样 sequence 无效");
            finish(command, "succeeded", sequence, "车况已采样并获 Broker 确认");
            return "snapshot 成功 seq=" + sequence + "；OEM 数据来源见状态 source/diagnostics";
        } catch (Exception e) {
            if (!actions.active()) throw new IOException("旧 generation 的命令已取消");
            // Leave an exact succeeded receipt intact if its delivery was interrupted after the state PUBACK.
            Entry finalEntry = cache.get(command.cacheKey());
            if (finalEntry != null && "succeeded".equals(new JSONObject(finalEntry.result).optString("status"))) throw e;
            String failure = result(command, "failed", null, "采样或 MQTT 传输失败；" + e.getClass().getSimpleName());
            remember(command, failure);
            try { ensureActive(); actions.publishReply(failure); } catch (Exception delivery) { e.addSuppressed(delivery); }
            throw e;
        }
    }
    private void finish(HeadUnitCommand command, String status, Long sequence, String message) throws Exception {
        ensureActive(); String json = result(command, status, sequence, message);
        remember(command, json); ensureActive(); actions.publishReply(json); ensureActive();
    }
    private String result(HeadUnitCommand command, String status, Long sequence, String message) throws JSONException {
        JSONObject json = new JSONObject();
        json.put("schema", "vehiclebridge/command-result/1"); json.put("vehicleId", vehicleId);
        json.put("requestId", command.requestId); json.put("action", command.action); json.put("timestamp", actions.now());
        json.put("status", status); json.put("message", message);
        if (sequence != null) json.put("snapshotSequence", sequence.longValue());
        return json.toString();
    }
    private void ensureActive() throws IOException { if (!actions.active()) throw new IOException("旧 generation 的命令已取消"); }
    private void remember(HeadUnitCommand command, String result) throws JSONException {
        cache.put(command.cacheKey(), new Entry(command, result));
        while (cache.size() > CACHE_LIMIT) { Iterator<String> oldest = cache.keySet().iterator(); oldest.next(); oldest.remove(); }
        JSONArray entries = new JSONArray();
        for (Entry entry : cache.values()) {
            JSONObject value = new JSONObject(); value.put("requestId", entry.requestId); value.put("action", entry.action);
            value.put("issuedAt", entry.issuedAt); value.put("expiresAt", entry.expiresAt); value.put("result", entry.result); entries.put(value);
        }
        JSONObject root = new JSONObject(); root.put("vehicleId", vehicleId); root.put("entries", entries);
        if (store != null) store.save(root.toString());
    }
    private void restore() {
        if (store == null) return;
        try {
            String text = store.load(); if (text == null || text.isEmpty()) return;
            if (text.getBytes(StandardCharsets.UTF_8).length > 512 * 1024) throw new IllegalArgumentException("命令缓存过大");
            JSONObject root = HeadUnitJson.object(text);
            if (!vehicleId.equals(root.optString("vehicleId"))) return;
            JSONArray entries = root.getJSONArray("entries");
            for (int i = Math.max(0, entries.length() - CACHE_LIMIT); i < entries.length(); i++) {
                Entry entry = new Entry(entries.getJSONObject(i));
                JSONObject result = HeadUnitJson.object(entry.result);
                String status = result.optString("status");
                if (HeadUnitCommand.isUuid(entry.requestId) && entry.requestId.equals(result.optString("requestId"))
                        && vehicleId.equals(result.optString("vehicleId")) && "vehiclebridge/command-result/1".equals(result.optString("schema"))
                        && ("succeeded".equals(status) || "failed".equals(status) || "expired".equals(status) || "unsupported".equals(status)))
                    cache.put(entry.requestId.toLowerCase(java.util.Locale.ROOT), entry);
            }
            restoreDiagnostic = "已恢复最近 " + cache.size() + " 个 UUID 最终回执；重启前未完成请求不重放";
        } catch (JSONException | IllegalArgumentException e) { cache.clear(); restoreDiagnostic = "命令去重缓存损坏，已记录诊断：" + e.getClass().getSimpleName(); }
    }
}
