import com.vehiclebridge.collector.HeadUnitCommand;
import com.vehiclebridge.collector.HeadUnitCommandProcessor;
import com.vehiclebridge.collector.HeadUnitSnapshot;
import com.vehiclebridge.collector.PairingConfig;
import com.vehiclebridge.collector.PairingQr;
import com.vehiclebridge.collector.SimpleMqttClient;
import com.google.zxing.BinaryBitmap;
import com.google.zxing.DecodeHintType;
import com.google.zxing.RGBLuminanceSource;
import com.google.zxing.common.BitMatrix;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.EnumMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.json.JSONArray;
import org.json.JSONObject;

/** Executes production pairing/QR/command/envelope classes, plus production MQTT wired to its worker. */
public final class HeadUnitPairingContractTest {
    private static int checks;
    private static final long NOW = 1800000000000L;
    private static final String VEHICLE = "BYD-001", TOPIC = "vehiclebridge/BYD-001/command";
    private interface Checked { void run() throws Exception; }
    private static void check(boolean condition, String message) { checks++; if (!condition) throw new AssertionError(message); }
    private static void invalid(Checked action, String expected) throws Exception {
        try { action.run(); throw new AssertionError("expected invalid: " + expected); }
        catch (IllegalArgumentException | org.json.JSONException e) { check(e.getMessage().contains(expected), "validation context: " + e.getMessage()); }
    }
    private static PairingConfig config(String head, String phone, String name, String state, String command, String reply) {
        return new PairingConfig(VEHICLE, name, head, phone, state, command, reply, "broker-user", "Secret-密码");
    }
    private static PairingConfig config() { return config("mqtts://broker.example:8883", "", "宋 PLUS", "vb/state", "vb/command", "vb/reply"); }
    private static byte[] bytes(String value) { return value.getBytes(StandardCharsets.UTF_8); }
    private static JSONObject command(String id, String action, long issued, long expires) throws Exception {
        return new JSONObject().put("schema", HeadUnitCommand.SCHEMA).put("vehicleId", VEHICLE)
                .put("requestId", id).put("action", action).put("issuedAt", issued).put("expiresAt", expires);
    }
    private static JSONObject command(String action) throws Exception { return command(UUID.randomUUID().toString(), action, NOW, NOW + 30000); }
    private static final class Memory implements HeadUnitCommandProcessor.CacheStore {
        String text = "";
        @Override public String load() { return text; }
        @Override public void save(String json) { text = json; }
    }
    private static final class Actions implements HeadUnitCommandProcessor.Actions {
        long now = NOW, sequence = 40;
        int reads; boolean active = true, failRead, cancelRead;
        final List<JSONObject> replies = new ArrayList<>();
        @Override public boolean active() { return active; }
        @Override public long now() { return now; }
        @Override public long collectAndPublish() throws Exception {
            reads++; if (cancelRead) active = false; if (failRead) throw new IOException("fixture collection failure"); return ++sequence;
        }
        @Override public void publishReply(String json) throws Exception { replies.add(new JSONObject(json)); }
        JSONObject last() { return replies.get(replies.size() - 1); }
    }
    private static String handle(HeadUnitCommandProcessor processor, JSONObject command) throws Exception { return processor.handle(TOPIC, bytes(command.toString()), 1, false); }
    private static void pairing() throws Exception {
        PairingConfig config = config(); String json = config.toPairingJson(); PairingConfig imported = PairingConfig.parse(json);
        check(imported.vehicleId.equals(VEHICLE) && imported.displayName.equals("宋 PLUS"), "stable identity and Unicode display roundtrip");
        check(imported.phoneAddress.equals(config.headUnitAddress), "mqtts head address can default to phone");
        check(imported.fromHeadUnitTopic.equals("vb/state") && imported.toHeadUnitTopic.equals("vb/command") && imported.responseTopic.equals("vb/reply"), "three directions roundtrip");
        check(imported.password.equals("Secret-密码"), "explicit pairing contains password");
        check(!config.publicSummary().contains(config.password) && !config.toString().contains(config.username), "ordinary summary hides all credentials");
        check(config("mqtt://broker:1883", "wss://broker:443/mqtt?route=vehicle", "", "s", "c", "r").displayName.equals(VEHICLE), "empty name defaults to identity");
        check(config("mqtt://broker:1883", "mqtts://broker:8883", "", "s", "c", "r").headUnitAddress.equals("mqtt://broker:1883"), "explicit phone TLS endpoint is separate");
        invalid(() -> config("mqtt://broker:1883", "", "", "s", "c", "r"), "明确填写");
        String[] badHead = {"https://broker", "wss://broker/mqtt", "mqtt://u:p@broker", "mqtts://broker#secret", "mqtt://broker/path", "mqtts://broker?x=1", "mqtt://broker:0", "mqtt://broker:65536", "mqtt://:1883"};
        for (String address : badHead) invalid(() -> config(address, "mqtts://phone", "", "s", "c", "r"), address.startsWith("https") || address.startsWith("wss") ? "入口" : "Broker");
        String[] badPhone = {"mqtt://broker", "ws://broker/mqtt", "wss://u:p@broker/mqtt", "wss://broker/mqtt#secret", "mqtts://broker/path", "mqtts://broker?query=1", "wss://broker:0/mqtt"};
        for (String address : badPhone) invalid(() -> config("mqtt://head", address, "", "s", "c", "r"), address.startsWith("mqtt://") || address.startsWith("ws://") ? "入口" : "Broker");
        invalid(() -> config("mqtts://b", "", "", "s", "s", "r"), "各不相同");
        invalid(() -> config("mqtts://b", "", "", "", "c", "r"), "主题");
        invalid(() -> config("mqtts://b", "", "", "s", "c/+", "r"), "主题");
        invalid(() -> PairingConfig.validateVehicleId("car/two"), "单一");
        invalid(() -> PairingConfig.validateVehicleId("car#"), "单一");
        invalid(() -> PairingConfig.validateVehicleId("car\0"), "NUL");
        invalid(() -> PairingConfig.validateVehicleId("\ud800"), "Unicode");
        String maxTopic = String.join("", Collections.nCopies(65535, "a")); PairingConfig.validateTopic(maxTopic); check(true, "65535 byte topic accepted");
        invalid(() -> PairingConfig.validateTopic(maxTopic + "a"), "上限");
        invalid(() -> PairingConfig.parse(json + " {}"), "尾随");
        invalid(() -> PairingConfig.parse(json.replace("\"schema\":", "\"schema\":\"decoy\",\"schema\":")), "重复");
        invalid(() -> PairingConfig.parse(json.replace(PairingConfig.SCHEMA, "difzm")), "schema");
        invalid(() -> PairingConfig.parse(json.replace("\"vehicleId\":\"BYD-001\"", "\"vehicleId\":123")), "字符串");
        PairingConfig parsedWithOmittedPhone = PairingConfig.parse(json.replace("\"phoneAddress\":\"mqtts://broker.example:8883\",", ""));
        check(parsedWithOmittedPhone.phoneAddress.equals(config.headUnitAddress), "omitted phone allowed only with mqtts head");
        // Build exact UTF-8 edge cases and roundtrip ZXing's production matrix back to the byte-identical JSON.
        int baseLength = config("mqtts://b", "", "X", "s", "c", "r").toPairingJson().getBytes(StandardCharsets.UTF_8).length;
        String atLimit = config("mqtts://b", "", String.join("", Collections.nCopies(2900 - baseLength + 1, "X")), "s", "c", "r").toPairingJson();
        check(bytes(atLimit).length == 2900, "exact 2900 UTF8 bytes accepted");
        qrRoundtrip(json); qrRoundtrip(atLimit);
        invalid(() -> config("mqtts://b", "", String.join("", Collections.nCopies(2901 - baseLength + 1, "X")), "s", "c", "r").toPairingJson(), "2900");
        invalid(() -> PairingQr.encode(atLimit + "x", 800), "2900");
        invalid(() -> PairingConfig.parse(atLimit + "x"), "2900");
    }
    private static void credentials() throws Exception {
        JSONObject root = new JSONObject(config().toPairingJson()); JSONObject mqtt = root.getJSONObject("mqtt");
        mqtt.remove("username"); mqtt.remove("password");
        PairingConfig omitted = PairingConfig.parse(root.toString());
        check(omitted.username.isEmpty() && omitted.password.isEmpty(), "omitted credentials default to empty strings");
        mqtt.put("username", "  broker-user  "); mqtt.put("password", "  pass\0word\uffff  ");
        PairingConfig exact = PairingConfig.parse(root.toString());
        check(exact.username.equals("  broker-user  ") && exact.password.equals("  pass\0word\uffff  "), "credentials never trim; binary password preserves NUL and noncharacter");
        check(PairingConfig.parse(exact.toPairingJson()).password.equals(exact.password), "binary password JSON roundtrip exact");
        for (Object value : new Object[]{123, Boolean.TRUE, JSONObject.NULL}) {
            mqtt.put("username", value); invalid(() -> PairingConfig.parse(root.toString()), "username");
            mqtt.put("username", ""); mqtt.put("password", value); invalid(() -> PairingConfig.parse(root.toString()), "password");
            mqtt.put("password", "");
        }
        for (String value : new String[]{"name\0", "name\ufdd0", "name\uffff", "name\ud83f\udffe", "name\ud800"}) {
            mqtt.put("username", value); invalid(() -> PairingConfig.parse(root.toString()), value.contains("\0") ? "NUL" : value.endsWith("\ud800") ? "Unicode" : "noncharacter");
        }
        mqtt.put("username", ""); mqtt.put("password", "\ud800"); invalid(() -> PairingConfig.parse(root.toString()), "Unicode");
        PairingConfig routed = config("mqtt://head", "wss://phone/mqtt?token=HiddenQuery", "name", "s", "c", "r");
        check(!routed.publicSummary().contains("HiddenQuery") && routed.toPairingJson().contains("HiddenQuery"), "ordinary summary hides WSS query while explicit pairing preserves it");
        invalid(() -> PairingConfig.validateTopic("topic/\ufdd0"), "noncharacter");
    }
    private static void qrRoundtrip(String json) throws Exception {
        BitMatrix matrix = PairingQr.encode(json, 1000); int width = matrix.getWidth(), height = matrix.getHeight(); int[] pixels = new int[width * height];
        for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) pixels[y * width + x] = matrix.get(x, y) ? 0xff000000 : 0xffffffff;
        BinaryBitmap bitmap = new BinaryBitmap(new HybridBinarizer(new RGBLuminanceSource(width, height, pixels)));
        Map<DecodeHintType, Object> hints = new EnumMap<>(DecodeHintType.class); hints.put(DecodeHintType.CHARACTER_SET, "UTF-8");
        check(new QRCodeReader().decode(bitmap, hints).getText().equals(json), "production QR decodes to byte-identical JSON at " + bytes(json).length + " bytes");
    }
    private static void parsing() throws Exception {
        JSONObject request = command("snapshot"); String json = request.toString(); HeadUnitCommand parsed = HeadUnitCommand.parse(bytes(json), VEHICLE);
        check(parsed.action.equals("snapshot") && !parsed.legacy, "production snapshot parser"); check(parsed.timeFailure(NOW).isEmpty(), "valid command clock");
        check(HeadUnitCommand.parse(bytes(VEHICLE + "联动=车辆状态"), VEHICLE).legacy, "only exact old query recognized");
        invalid(() -> HeadUnitCommand.parse(bytes(VEHICLE + "联动=车辆状态 "), VEHICLE), "JSON");
        invalid(() -> HeadUnitCommand.parse(bytes("OTHER联动=车辆状态"), VEHICLE), "JSON");
        invalid(() -> HeadUnitCommand.parse(bytes(VEHICLE + "联动=开启空调"), VEHICLE), "JSON");
        invalid(() -> HeadUnitCommand.parse(bytes(new JSONObject(json).put("vehicleId", "OTHER").toString()), VEHICLE), "目标车辆");
        invalid(() -> HeadUnitCommand.parse(bytes(new JSONObject(json).put("schema", "other").toString()), VEHICLE), "schema");
        invalid(() -> HeadUnitCommand.parse(bytes(new JSONObject(json).put("requestId", "1-1-1-1-1").toString()), VEHICLE), "UUID");
        invalid(() -> HeadUnitCommand.parse(bytes(new JSONObject(json).put("requestId", 42).toString()), VEHICLE), "字符串");
        invalid(() -> HeadUnitCommand.parse(bytes(new JSONObject(json).put("action", "").toString()), VEHICLE), "action");
        invalid(() -> HeadUnitCommand.parse(bytes(new JSONObject(json).put("issuedAt", "1800000000000").toString()), VEHICLE), "整数");
        invalid(() -> HeadUnitCommand.parse(bytes(json.replace("1800000000000", "1800000000000.0")), VEHICLE), "整数");
        invalid(() -> HeadUnitCommand.parse(bytes(json.replace("1800000000000", "1.8e12")), VEHICLE), "整数");
        invalid(() -> HeadUnitCommand.parse(bytes(json.replace("1800000000000", "01800000000000")), VEHICLE), "结构");
        invalid(() -> HeadUnitCommand.parse(bytes(json + " false"), VEHICLE), "尾随");
        invalid(() -> HeadUnitCommand.parse(bytes(json.replace("\"action\":", "\"action\":\"unlock\",\"action\":")), VEHICLE), "重复");
        invalid(() -> HeadUnitCommand.parse(new byte[]{(byte)0xc3, (byte)0x28}, VEHICLE), "UTF-8");
        invalid(() -> HeadUnitCommand.parse(new byte[4097], VEHICLE), "4096");
        invalid(() -> HeadUnitCommand.parse(bytes(command(UUID.randomUUID().toString(), "snapshot", NOW, NOW).toString()), VEHICLE), "有效期");
        invalid(() -> HeadUnitCommand.parse(bytes(command(UUID.randomUUID().toString(), "snapshot", NOW, NOW + 30001).toString()), VEHICLE), "有效期");
        invalid(() -> HeadUnitCommand.parse(bytes(command(UUID.randomUUID().toString(), "snapshot", -1, 1).toString()), VEHICLE), "有效期");
        check(HeadUnitCommand.parse(bytes(command(UUID.randomUUID().toString(), "snapshot", NOW + 5000, NOW + 10000).toString()), VEHICLE).timeFailure(NOW).isEmpty(), "5000ms future boundary accepted");
        check(HeadUnitCommand.parse(bytes(command(UUID.randomUUID().toString(), "snapshot", NOW + 5001, NOW + 10000).toString()), VEHICLE).timeFailure(NOW).contains("时钟偏差"), "5001ms future rejected");
        check(parsed.timeFailure(NOW + 30000).isEmpty() && parsed.timeFailure(NOW + 30001).contains("expiresAt"), "expiresAt inclusive boundary");
        JSONObject edge = new JSONObject(json); int edgeSize = bytes(edge.toString()).length;
        edge.put("padding", String.join("", Collections.nCopies(4096 - edgeSize - 13, "x")));
        // An unknown extension is accepted only within the payload budget, without changing action semantics.
        while (bytes(edge.toString()).length < 4096) edge.put("padding", edge.getString("padding") + "x");
        check(bytes(edge.toString()).length == 4096 && HeadUnitCommand.parse(bytes(edge.toString()), VEHICLE).action.equals("snapshot"), "4096 byte command boundary");
        invalid(() -> HeadUnitCommand.parse(bytes(edge.toString() + " "), VEHICLE), "4096");
    }
    private static void dispatch() throws Exception {
        Actions actions = new Actions(); Memory store = new Memory(); HeadUnitCommandProcessor processor = new HeadUnitCommandProcessor(VEHICLE, TOPIC, actions, store);
        JSONObject request = command("snapshot"); String status = handle(processor, request);
        check(status.contains("seq=41") && actions.reads == 1, "snapshot performs one real Actions sampling call");
        check(actions.replies.size() == 2 && actions.replies.get(0).getString("status").equals("received"), "received precedes terminal");
        JSONObject success = actions.last(); check(success.getString("status").equals("succeeded") && success.getLong("snapshotSequence") == 41, "success carries exact broker-confirmed snapshot sequence");
        check(!actions.replies.get(0).has("snapshotSequence"), "received never pretends state confirmed");
        String firstResult = success.toString(); handle(processor, request);
        check(actions.reads == 1 && actions.last().toString().equals(firstResult), "duplicate UUID returns exact cached final receipt");
        actions.now += 60000; handle(processor, request); check(actions.reads == 1 && actions.last().toString().equals(firstResult), "late redelivery never replays expired query");
        int replies = actions.replies.size(); handle(processor, new JSONObject(request.toString()).put("action", "unlock"));
        check(actions.replies.size() == replies && actions.reads == 1, "UUID collision with different intent ignored");
        Actions restoredActions = new Actions(); HeadUnitCommandProcessor restored = new HeadUnitCommandProcessor(VEHICLE, TOPIC, restoredActions, store); handle(restored, request);
        check(restoredActions.reads == 0 && restoredActions.last().toString().equals(firstResult), "restart restores dedupe and exact final receipt");
        check(restored.restoreDiagnostic().contains("恢复"), "restart is recorded separately");
        Actions uuidActions = new Actions(); Memory uuidStore = new Memory();
        HeadUnitCommandProcessor uuidProcessor = new HeadUnitCommandProcessor(VEHICLE, TOPIC, uuidActions, uuidStore);
        JSONObject uppercase = command("ABCDEF00-1234-5678-9ABC-DEF012345678", "snapshot", NOW, NOW + 30000);
        handle(uuidProcessor, uppercase); String uppercaseResult = uuidActions.last().toString();
        check(uuidActions.last().getString("requestId").equals(uppercase.getString("requestId")), "requestId spelling echoes original UUID");
        JSONObject lowerCase = new JSONObject(uppercase.toString()).put("requestId", uppercase.getString("requestId").toLowerCase(java.util.Locale.ROOT));
        handle(uuidProcessor, lowerCase);
        check(uuidActions.reads == 1 && uuidActions.last().toString().equals(uppercaseResult), "case variant UUID returns exact original cached result without sampling");
        Actions uuidAfterRestart = new Actions(); HeadUnitCommandProcessor uuidRestored = new HeadUnitCommandProcessor(VEHICLE, TOPIC, uuidAfterRestart, uuidStore);
        handle(uuidRestored, lowerCase);
        check(uuidAfterRestart.reads == 0 && uuidAfterRestart.last().toString().equals(uppercaseResult), "case variant durable UUID cache restores");
        for (boolean retained : new boolean[]{true, false}) {
            String ignored = restored.handle(retained ? TOPIC : "other/command", bytes(command("snapshot").toString()), 1, retained);
            check(ignored.contains(retained ? "retained" : "主题") && restoredActions.reads == 0, "retained/wrong-topic skip dispatch");
        }
        int before = restoredActions.replies.size(); restored.handle(TOPIC, bytes(command("snapshot").toString()), 0, false);
        check(restoredActions.reads == 0 && restoredActions.replies.size() == before, "new command requires QoS1");
        handle(restored, command("unlock")); check(restoredActions.last().getString("status").equals("unsupported") && !restoredActions.last().has("snapshotSequence"), "unknown action accurate unsupported");
        check(restoredActions.reads == 0, "unsupported never calls vehicle interface");
        handle(restored, command(UUID.randomUUID().toString(), "snapshot", NOW - 30001, NOW - 1));
        check(restoredActions.last().getString("status").equals("expired") && restoredActions.reads == 0, "expired does not sample");
        handle(restored, command(UUID.randomUUID().toString(), "snapshot", NOW + 5001, NOW + 10000));
        check(restoredActions.last().getString("status").equals("expired") && restoredActions.last().getString("message").contains("时钟偏差"), "clock error explicitly recorded");
        before = restoredActions.replies.size(); restored.handle(TOPIC, bytes(VEHICLE + "联动=车辆状态"), 0, false);
        check(restoredActions.reads == 1 && restoredActions.replies.size() == before, "legacy read-only query has no invented UUID receipt");
        Actions failing = new Actions(); failing.failRead = true; Memory failedStore = new Memory(); HeadUnitCommandProcessor fail = new HeadUnitCommandProcessor(VEHICLE, TOPIC, failing, failedStore);
        JSONObject failRequest = command("snapshot");
        try { handle(fail, failRequest); throw new AssertionError("read failure expected"); } catch (IOException expected) { check(true, "production failure surfaces"); }
        check(failing.last().getString("status").equals("failed") && !failing.last().has("snapshotSequence"), "failed sampling never has snapshot sequence");
        failing.failRead = false; handle(fail, failRequest); check(failing.reads == 1 && failing.last().getString("status").equals("failed"), "failed UUID stays terminal");
        Actions cancelled = new Actions(); cancelled.cancelRead = true; Memory cancelledStore = new Memory(); HeadUnitCommandProcessor cancel = new HeadUnitCommandProcessor(VEHICLE, TOPIC, cancelled, cancelledStore);
        JSONObject cancelledRequest = command("snapshot");
        try { handle(cancel, cancelledRequest); throw new AssertionError("cancel expected"); } catch (IOException expected) { check(expected.getMessage().contains("取消"), "generation cancellation surfaces"); }
        check(cancelled.replies.size() == 1, "cancelled generation never publishes terminal after stop");
        Actions afterRestart = new Actions(); HeadUnitCommandProcessor restart = new HeadUnitCommandProcessor(VEHICLE, TOPIC, afterRestart, cancelledStore); handle(restart, cancelledRequest);
        check(afterRestart.reads == 0 && afterRestart.last().getString("status").equals("failed"), "reserved interrupted UUID never repeats after restart");
        // Cache is bounded; entries are final results, not an offline command replay queue.
        Actions many = new Actions(); Memory bounded = new Memory(); HeadUnitCommandProcessor limit = new HeadUnitCommandProcessor(VEHICLE, TOPIC, many, bounded);
        for (int i = 0; i < 140; i++) handle(limit, command("unknown"));
        check(new JSONObject(bounded.text).getJSONArray("entries").length() == 128 && many.reads == 0, "durable final receipt cache bounded to 128 UUIDs");
        JSONObject sample = new JSONObject().put("source", "demo").put("metrics", new JSONObject()).put("raw", new JSONObject())
                .put("diagnostics", new JSONArray().put("OEM auto service missing"));
        JSONObject envelope = HeadUnitSnapshot.envelope(VEHICLE, 43, NOW, sample);
        check(envelope.getString("source").equals("demo") && envelope.getJSONObject("metrics").length() == 0, "query envelope preserves demo and empty metrics");
        check(envelope.getJSONArray("diagnostics").getString(0).equals("OEM auto service missing"), "OEM absence diagnosis preserved");
        invalid(() -> HeadUnitSnapshot.envelope(VEHICLE, 0, NOW, sample), "无效");
    }
    private static final class Packet { final int header; final byte[] body; Packet(int h, byte[] b) { header = h; body = b; } }
    private static Packet packet(Socket socket) throws IOException {
        InputStream input = socket.getInputStream(); int header = input.read(), length = 0, multiplier = 1;
        if (header < 0) throw new IOException("test broker EOF");
        for (int i = 0; i < 4; i++) {
            int digit = input.read(); if (digit < 0) throw new IOException("EOF in length"); length += (digit & 127) * multiplier;
            if ((digit & 128) == 0) { byte[] body = new byte[length]; int at = 0; while (at < length) { int n = input.read(body, at, length - at); if (n < 0) throw new IOException("EOF in body"); at += n; } return new Packet(header, body); }
            multiplier *= 128;
        }
        throw new IOException("test broker bad length");
    }
    private static int id(Packet packet) { int offset = packet.header == 0x82 ? 0 : 2 + ((packet.body[0] & 255) << 8) + (packet.body[1] & 255); return ((packet.body[offset] & 255) << 8) | (packet.body[offset + 1] & 255); }
    private static String topic(Packet packet) { int length = ((packet.body[0] & 255) << 8) | (packet.body[1] & 255); return new String(packet.body, 2, length, StandardCharsets.UTF_8); }
    private static JSONObject payload(Packet packet) throws Exception { int length = ((packet.body[0] & 255) << 8) | (packet.body[1] & 255); return new JSONObject(new String(packet.body, length + 4, packet.body.length - length - 4, StandardCharsets.UTF_8)); }
    private static void send(Socket socket, int... values) throws IOException { for (int v : values) socket.getOutputStream().write(v); socket.getOutputStream().flush(); }
    private static void ack(Socket socket, Packet packet) throws IOException { send(socket, 0x40, 2, id(packet) >>> 8, id(packet) & 255); }
    private static void incoming(Socket socket, JSONObject command, int id, boolean retained) throws IOException {
        ByteArrayOutputStream body = new ByteArrayOutputStream(); byte[] topic = bytes(TOPIC); body.write(topic.length >>> 8); body.write(topic.length & 255); body.write(topic);
        body.write(id >>> 8); body.write(id & 255); body.write(bytes(command.toString())); int n = body.size(); socket.getOutputStream().write(retained ? 0x33 : 0x32);
        do { int digit = n % 128; n /= 128; socket.getOutputStream().write(digit | (n > 0 ? 128 : 0)); } while (n > 0);
        socket.getOutputStream().write(body.toByteArray()); socket.getOutputStream().flush();
    }
    private static Packet nextPublish(Socket socket) throws Exception {
        while (true) { Packet packet = packet(socket); if (packet.header == 0x40) continue; check(packet.header == 0x32, "worker publishes QoS1 retain=false"); return packet; }
    }
    private static void integratedLoopback() throws Exception {
        AtomicReference<Throwable> failure = new AtomicReference<>(); AtomicInteger samples = new AtomicInteger();
        CountDownLatch handled = new CountDownLatch(4); ExecutorService worker = Executors.newSingleThreadExecutor(); Memory memory = new Memory();
        final JSONObject request = command("snapshot"), retained = command("snapshot"), wrongVehicle = command("snapshot").put("vehicleId", "OTHER");
        try (ServerSocket listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress()); SimpleMqttClient mqtt = new SimpleMqttClient(3000, 30)) {
            HeadUnitCommandProcessor processor = new HeadUnitCommandProcessor(VEHICLE, TOPIC, new HeadUnitCommandProcessor.Actions() {
                @Override public boolean active() { return !worker.isShutdown(); }
                @Override public long now() { return NOW; }
                @Override public long collectAndPublish() throws Exception {
                    samples.incrementAndGet(); JSONObject sample = new JSONObject().put("source", "demo").put("metrics", new JSONObject()).put("diagnostics", new JSONArray().put("OEM fixture absent"));
                    mqtt.publish("vehiclebridge/BYD-001/state", HeadUnitSnapshot.envelope(VEHICLE, 42, NOW, sample).toString()); return 42;
                }
                @Override public void publishReply(String json) throws Exception { mqtt.publish("vehiclebridge/BYD-001/reply", json); }
            }, memory);
            mqtt.setListener(new SimpleMqttClient.Listener() {
                @Override public void onMessage(SimpleMqttClient.Message message) { worker.execute(() -> { try { processor.handle(message.topic, message.payload, message.qos, message.retained); } catch (Throwable e) { failure.set(e); } finally { handled.countDown(); } }); }
                @Override public void onDisconnected(IOException cause) { }
            });
            Thread broker = new Thread(() -> {
                try (Socket socket = listener.accept()) {
                    socket.setSoTimeout(6000); check(packet(socket).header == 0x10, "integrated CONNECT"); send(socket, 0x20, 2, 0, 0);
                    Packet sub = packet(socket); check(sub.header == 0x82, "integrated actual command subscription"); send(socket, 0x90, 3, id(sub) >>> 8, id(sub) & 255, 1);
                    incoming(socket, retained, 90, true); incoming(socket, wrongVehicle, 91, false); incoming(socket, request, 92, false);
                    Packet received = nextPublish(socket); JSONObject receivedJson = payload(received);
                    check(topic(received).endsWith("/reply") && receivedJson.getString("status").equals("received"), "received is distinct business receipt"); ack(socket, received);
                    Packet state = nextPublish(socket); JSONObject stateJson = payload(state);
                    check(topic(state).endsWith("/state") && stateJson.getLong("sequence") == 42, "fresh state publication precedes final");
                    check(stateJson.getString("source").equals("demo") && stateJson.getJSONObject("metrics").length() == 0, "real MQTT demo preserved");
                    // Inject QoS1 duplicate while collector waits for state PUBACK; reader must ACK and enqueue, never block itself.
                    incoming(socket, request, 93, false); Packet duplicateAck = packet(socket);
                    check(duplicateAck.header == 0x40 && (((duplicateAck.body[0] & 255) << 8) | (duplicateAck.body[1] & 255)) == 93, "reader ACKs incoming while worker awaits outgoing PUBACK");
                    ack(socket, state);
                    Packet terminal = nextPublish(socket); JSONObject terminalJson = payload(terminal);
                    check(terminalJson.getString("status").equals("succeeded") && terminalJson.getLong("snapshotSequence") == 42, "final receipt references matching state PUBACK");
                    check(terminalJson.getString("requestId").equals(request.getString("requestId")), "request correlation exact"); ack(socket, terminal);
                    Packet duplicate = nextPublish(socket); check(payload(duplicate).toString().equals(terminalJson.toString()), "actual socket duplicate receives cached exact terminal"); ack(socket, duplicate);
                    check(handled.await(2, TimeUnit.SECONDS), "worker handled all messages");
                } catch (Throwable e) { failure.set(e); }
            }, "headunit-contract-broker"); broker.start();
            String host = listener.getInetAddress().getHostAddress(); mqtt.connect("mqtt://" + (host.contains(":") ? "[" + host + "]" : host) + ":" + listener.getLocalPort(), "contract", "", ""); mqtt.subscribe(TOPIC);
            broker.join(7000); check(!broker.isAlive(), "integrated broker completes"); check(handled.await(1, TimeUnit.SECONDS), "collector worker no reader deadlock");
            if (failure.get() != null) throw new AssertionError("integrated production contract", failure.get()); check(samples.get() == 1, "retained/other-vehicle/duplicate never execute extra snapshot");
        } finally { worker.shutdownNow(); check(worker.awaitTermination(2, TimeUnit.SECONDS), "worker stops"); }
    }
    public static void main(String[] args) throws Exception {
        pairing(); credentials(); parsing(); dispatch(); integratedLoopback();
        System.out.println("headunit pairing: PASS (" + checks + " assertions; production pairing/QR exact 2900-byte decode, strict command/time/identity, durable UUID dedupe/cancel, demo snapshot, real MQTT + worker + business sequence)");
    }
}
