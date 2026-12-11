package com.vehiclebridge.protocol;

import java.io.FileInputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Properties;
import javax.crypto.Cipher;
import javax.crypto.spec.SecretKeySpec;

/** Deterministic byte-contract tests using fixed independently generated synthetic fixtures. */
public final class WireSelfTest {
    private static int checks;
    private static final Properties FIX = new Properties();
    private WireSelfTest() { }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) { throw new IllegalArgumentException("Expected synthetic fixture path"); }
        try (InputStream input = new FileInputStream(args[0])) { FIX.load(input); }
        byte[] dk = value("dk");
        byte[] car = value("car");
        byte[] app = value("app");
        same("wake", value("wake"), DkWireCodec.wakeFrame());
        check("CRC-8 check value", DkWireCodec.crc8("123456789".getBytes(StandardCharsets.US_ASCII), 0, 9) == 0xF4);
        check("empty CRC", DkWireCodec.crc8(new byte[0], 0, 0) == 0);
        for (int key : new int[] {0, 1, 255}) {
            byte[] frame = DkWireCodec.appRandomFrame(app, key);
            same("AppRnd " + key, value("app" + key), frame);
            check("CRC17 " + key, DkWireCodec.crc8(frame, 0, 17) == Integer.parseInt(FIX.getProperty("app" + key + ".crc17")));
            check("CRC16 " + key, DkWireCodec.crc8(frame, 0, 16) == Integer.parseInt(FIX.getProperty("app" + key + ".crc16")));
            check("off-by-one divergence " + key, DkWireCodec.crc8(frame, 0, 16) != DkWireCodec.crc8(frame, 0, 17));
        }
        byte[] appBefore = app.clone();
        byte[] f = DkWireCodec.appRandomFrame(app, 1);
        app[0] ^= 1;
        same("AppRnd output independent of later input", value("app1"), f);
        app = appBefore;
        final byte[] fixedApp = app;
        reject("null random", () -> DkWireCodec.appRandomFrame(null, 1));
        reject("short random", () -> DkWireCodec.appRandomFrame(new byte[7], 1));
        reject("negative key", () -> DkWireCodec.appRandomFrame(fixedApp, -1));
        reject("large key", () -> DkWireCodec.appRandomFrame(fixedApp, 256));
        reject("null CRC", () -> DkWireCodec.crc8(null, 0, 0));
        reject("negative CRC", () -> DkWireCodec.crc8(new byte[2], -1, 1));
        reject("past end CRC", () -> DkWireCodec.crc8(new byte[2], 1, 2));
        reject("overflow CRC", () -> DkWireCodec.crc8(new byte[2], 1, Integer.MAX_VALUE));

        DkWireCodec.Notification randomFrame = DkWireCodec.parseNotification(value("random"));
        DkWireCodec.VehicleRandom random = DkWireCodec.parseVehicleRandom(randomFrame);
        same("vehicle random", car, random.random());
        check("reported flags", random.keyState == 1 && random.reportedCrcFlag == 1 && random.permitsAuthAttempt());
        check("original dataInfo includes outer CRC", randomFrame.dataInfo().length == 16
                && randomFrame.dataInfo()[15] == randomFrame.raw()[17]);
        check("payload excludes outer CRC", randomFrame.payload().length == 15);
        byte[] copy = randomFrame.raw();
        copy[2] = 0;
        check("immutable notification", randomFrame.responseType() == 0x2A);
        copy = random.random(); copy[0] ^= 1;
        same("immutable random", car, random.random());
        for (int code : new int[] {1, 96, 97, 255}) {
            check("auth result " + code, DkWireCodec.parseAuthResult(DkWireCodec.parseNotification(value("auth" + code))) == code);
        }
        DkWireCodec.ControlReply ack = DkWireCodec.parseControlReply(DkWireCodec.parseNotification(value("lockack")));
        check("matching lock ACK", ack.reportsSuccessFor(7));
        check("mismatched ACK", !ack.reportsSuccessFor(5));
        check("negative result", !DkWireCodec.parseControlReply(DkWireCodec.parseNotification(value("badack"))).reportsSuccessFor(7));
        reject("strict E5 prefix", () -> DkWireCodec.parseControlReply(DkWireCodec.parseNotification(value("wrongsecond"))));
        reject("wrong auth prefix", () -> DkWireCodec.parseAuthResult(randomFrame));
        reject("null parsed prefix", () -> DkWireCodec.parseVehicleRandom(null));
        reject("null notification", () -> DkWireCodec.parseNotification(null));
        DkWireCodec.VehicleStatus locked = status(value("statuslocked"));
        DkWireCodec.VehicleStatus unlocked = status(value("statusunlocked"));
        DkWireCodec.VehicleStatus mixed = status(value("statusmixed"));
        DkWireCodec.VehicleStatus unknown = status(value("statusunknown"));
        check("status offset is dataInfo not raw", locked.powerGearRaw == 0xFA
                && locked.frontLeftDoor == 1 && locked.frontRightDoor == 1
                && locked.rearLeftDoor == 1 && locked.rearRightDoor == 1
                && locked.tailgate == 1 && locked.hood == 1 && locked.tailgateLock == 2);
        check("all known locked", locked.allClosuresClosed() && locked.allDoorLocksLocked()
                && !locked.allDoorLocksUnlocked() && locked.reportsLockedWithClosedClosures());
        check("all known unlocked", unlocked.allClosuresClosed() && !unlocked.allDoorLocksLocked()
                && unlocked.allDoorLocksUnlocked() && !unlocked.reportsLockedWithClosedClosures());
        check("asymmetric Python status fixture", mixed.frontLeftDoor == 1 && mixed.frontRightDoor == 2
                && mixed.rearLeftDoor == 3 && mixed.rearRightDoor == 0 && mixed.tailgate == 1
                && mixed.hood == 2 && mixed.frontLeftLock == 2 && mixed.frontRightLock == 3
                && mixed.rearLeftLock == 2 && mixed.rearRightLock == 1 && mixed.tailgateLock == 3);
        check("mixed states stay mixed", !mixed.allClosuresClosed() && !mixed.allDoorLocksLocked()
                && !mixed.allDoorLocksUnlocked() && !mixed.reportsLockedWithClosedClosures());
        check("unknown is not a known state", !unknown.allClosuresClosed() && !unknown.allDoorLocksLocked()
                && !unknown.allDoorLocksUnlocked() && !unknown.reportsLockedWithClosedClosures());
        int[][] closures = {{4, 0}, {4, 2}, {4, 4}, {4, 6}, {5, 0}, {5, 2}};
        for (int i = 0; i < closures.length; i++) {
            for (int code = 0; code < 4; code++) {
                DkWireCodec.VehicleStatus s = status(withStatusField("statuslocked", closures[i][0], closures[i][1], code));
                check("closure code " + i + "/" + code, s.allClosuresClosed() == (code == 1));
                check("composite locked requires closure " + i + "/" + code,
                        s.reportsLockedWithClosedClosures() == (code == 1));
                check("closure is independent from locks " + i + "/" + code, s.allDoorLocksLocked());
            }
        }
        int[][] locks = {{5, 4}, {5, 6}, {6, 0}, {6, 2}};
        for (int i = 0; i < locks.length; i++) {
            for (int code = 0; code < 4; code++) {
                DkWireCodec.VehicleStatus s = status(withStatusField("statuslocked", locks[i][0], locks[i][1], code));
                check("locked code " + i + "/" + code, s.allDoorLocksLocked() == (code == 2));
                check("composite locked requires lock " + i + "/" + code,
                        s.reportsLockedWithClosedClosures() == (code == 2));
                check("lock is independent from closures " + i + "/" + code, s.allClosuresClosed());
                s = status(withStatusField("statusunlocked", locks[i][0], locks[i][1], code));
                check("unlocked code " + i + "/" + code, s.allDoorLocksUnlocked() == (code == 1));
            }
        }
        for (int code = 0; code < 4; code++) {
            DkWireCodec.VehicleStatus s = status(withStatusField("statuslocked", 6, 4, code));
            check("tailgate lock preserved " + code, s.tailgateLock == code);
            check("original locked predicate does not include tailgate lock " + code,
                    s.reportsLockedWithClosedClosures());
        }
        for (int offset : new int[] {1, 2, 3, 7, 8, 9, 10, 11, 12, 13, 14}) {
            byte[] reserved = value("statuslocked"); reserved[offset + 2] ^= (byte) 0xFF;
            reserved[17] = (byte) DkWireCodec.crc8(reserved, 0, 17);
            check("unmodelled fields do not alter locked predicate " + offset,
                    status(reserved).reportsLockedWithClosedClosures());
        }
        reject("null status", () -> DkWireCodec.parseVehicleStatus(null));
        reject("wrong status type", () -> DkWireCodec.parseVehicleStatus(randomFrame));
        reject("short notification", () -> DkWireCodec.parseNotification(new byte[19]));
        reject("long notification", () -> DkWireCodec.parseNotification(new byte[21]));
        for (int i = 0; i < 20; i++) {
            final byte[] damaged = value("random");
            damaged[i] ^= 1;
            reject("single-byte transport corruption " + i, () -> DkWireCodec.parseNotification(damaged));
        }
        for (int split = 0; split <= 20; split++) {
            DkNotificationStream stream = new DkNotificationStream();
            byte[] raw = value("random");
            List<DkWireCodec.Notification> out = new ArrayList<DkWireCodec.Notification>();
            out.addAll(stream.feed(Arrays.copyOfRange(raw, 0, split)));
            out.addAll(stream.feed(Arrays.copyOfRange(raw, split, raw.length)));
            check("fragment split " + split, out.size() == 1 && stream.bufferedBytes() == 0);
            same("fragment result " + split, raw, out.get(0).raw());
        }
        DkNotificationStream stream = new DkNotificationStream();
        byte[] noisy = new byte[67];
        Arrays.fill(noisy, (byte) 0x42);
        System.arraycopy(value("random"), 0, noisy, 7, 20);
        System.arraycopy(value("lockack"), 0, noisy, 27, 20);
        check("noise and coalesced frames", stream.feed(noisy).size() == 2 && stream.bufferedBytes() == 19);
        stream.reset();
        check("reset clears pending bytes", stream.bufferedBytes() == 0);
        byte[] broken = value("random"); broken[17] ^= 1;
        byte[] combined = new byte[40];
        System.arraycopy(broken, 0, combined, 0, 20);
        System.arraycopy(value("unlockack"), 0, combined, 20, 20);
        check("recover after invalid CRC", stream.feed(combined).size() == 1);
        stream.reset();
        check("bounded junk", stream.feed(new byte[4096]).isEmpty() && stream.bufferedBytes() == 19);
        reject("oversize chunk", () -> new DkNotificationStream().feed(new byte[4097]));
        reject("null chunk", () -> new DkNotificationStream().feed(null));
        check("empty chunk", new DkNotificationStream().feed(new byte[0]).isEmpty());

        String[] names = {"unlock0", "lock1", "unlock65535", "lockextra"};
        int[] counters = {0, 1, 65535, 0x1234};
        DkControlFrames.Command[] commands = {DkControlFrames.Command.UNLOCK, DkControlFrames.Command.LOCK,
                DkControlFrames.Command.UNLOCK, DkControlFrames.Command.LOCK};
        for (int i = 0; i < names.length; i++) {
            byte[] extra = i == 3 ? hex("0001020304050607") : null;
            byte[] frame = DkControlFrames.build(dk, car, app, commands[i], counters[i], extra);
            same("Python crypto control golden " + names[i], value(names[i] + ".frame"), frame);
            check("control framing " + names[i], frame.length == 20 && frame[0] == 0x5B
                    && (frame[1] & 255) == 0xB5 && (frame[18] & 255) == 0xF5 && (frame[19] & 255) == 0xFA);
            byte[] derived = MessageDigest.getInstance("SHA-256").digest(join(dk, car, app));
            Cipher cipher = Cipher.getInstance("AES/ECB/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(Arrays.copyOfRange(derived, 0, 16), "AES"));
            byte[] decoded = cipher.doFinal(Arrays.copyOfRange(frame, 2, 18));
            byte[] mask = join(car, app);
            for (int j = 0; j < 16; j++) { decoded[j] ^= mask[j]; }
            same("control data round trip " + names[i], value(names[i] + ".data"), Arrays.copyOfRange(decoded, 0, 12));
        }
        byte[] dkBefore = dk.clone(); byte[] carBefore = car.clone();
        DkControlFrames.build(dk, car, app, DkControlFrames.Command.LOCK, 1, null);
        same("control preserves DK", dkBefore, dk); same("control preserves car random", carBefore, car);
        reject("control null DK", () -> DkControlFrames.build(null, car, fixedApp, DkControlFrames.Command.LOCK, 1, null));
        reject("control ASCII DK", () -> DkControlFrames.build(new byte[32], car, fixedApp, DkControlFrames.Command.LOCK, 1, null));
        reject("control short car random", () -> DkControlFrames.build(dk, new byte[7], fixedApp, DkControlFrames.Command.LOCK, 1, null));
        reject("control negative counter", () -> DkControlFrames.build(dk, car, fixedApp, DkControlFrames.Command.LOCK, -1, null));
        reject("control counter exhaustion", () -> DkControlFrames.build(dk, car, fixedApp, DkControlFrames.Command.LOCK, 65536, null));
        reject("control null command", () -> DkControlFrames.build(dk, car, fixedApp, null, 1, null));
        reject("control short extra", () -> DkControlFrames.build(dk, car, fixedApp, DkControlFrames.Command.LOCK, 1, new byte[7]));
        reject("control long extra", () -> DkControlFrames.build(dk, car, fixedApp, DkControlFrames.Command.LOCK, 1, new byte[9]));
        System.out.println("DK wire offline checks: PASS (" + checks + ")");
        System.out.println("Synthetic bytes only. No BLE/JNI/cloud/vehicle execution performed.");
    }

    private static DkWireCodec.VehicleStatus status(byte[] raw) {
        return DkWireCodec.parseVehicleStatus(DkWireCodec.parseNotification(raw));
    }
    private static byte[] withStatusField(String name, int dataInfoOffset, int shift, int code) {
        byte[] raw = value(name);
        int offset = dataInfoOffset + 2;
        raw[offset] = (byte) (((raw[offset] & 0xFF) & ~(3 << shift)) | (code << shift));
        raw[17] = (byte) DkWireCodec.crc8(raw, 0, 17);
        return raw;
    }
    private static byte[] value(String name) { return hex(FIX.getProperty(name)); }
    private static byte[] hex(String text) {
        if (text == null || (text.length() & 1) != 0) { throw new IllegalArgumentException("Invalid test fixture"); }
        byte[] bytes = new byte[text.length() / 2];
        for (int i = 0; i < bytes.length; i++) { bytes[i] = (byte) Integer.parseInt(text.substring(i * 2, i * 2 + 2), 16); }
        return bytes;
    }
    private static byte[] join(byte[]... parts) {
        int size = 0; for (byte[] part : parts) { size += part.length; }
        byte[] result = new byte[size]; int offset = 0;
        for (byte[] part : parts) { System.arraycopy(part, 0, result, offset, part.length); offset += part.length; }
        return result;
    }
    private static void same(String name, byte[] expected, byte[] actual) { check(name, Arrays.equals(expected, actual)); }
    private static void check(String name, boolean result) {
        if (!result) { throw new AssertionError(name); }
        checks++;
    }
    private static void reject(String name, Runnable action) {
        try { action.run(); } catch (IllegalArgumentException expected) { checks++; return; }
        throw new AssertionError("Expected parameter rejection: " + name);
    }
}
