package com.vehiclebridge.protocol;

import java.util.Arrays;

/** Offline byte contracts recovered from the phone's actual notification path. */
public final class DkWireCodec {
    private DkWireCodec() { }

    public static byte[] wakeFrame() {
        return new byte[] {0x5A, (byte) 0xA5, (byte) 0xD5, 0, 0, (byte) 0xF5, (byte) 0xFA};
    }

    /** The caller supplies eight fresh random bytes; this method generates no entropy. */
    public static byte[] appRandomFrame(byte[] appRandom, int keyNumber) {
        DkAuthFrames.requireLength(appRandom, 8, "appRandom");
        requireByte(keyNumber, "keyNumber");
        byte[] frame = new byte[20];
        Arrays.fill(frame, (byte) 0xFF);
        frame[0] = 0x5A;
        frame[1] = (byte) 0xA5;
        frame[2] = (byte) 0xD6;
        System.arraycopy(appRandom, 0, frame, 3, 8);
        frame[11] = (byte) keyNumber;
        frame[17] = (byte) crc8(frame, 0, 17);
        frame[18] = (byte) 0xF5;
        frame[19] = (byte) 0xFA;
        return frame;
    }

    /** CRC-8, poly=0x07, init=0, non-reflected, xorout=0; third arg is LENGTH. */
    public static int crc8(byte[] input, int offset, int length) {
        if (input == null || offset < 0 || length < 0 || offset > input.length
                || length > input.length - offset) {
            throw new IllegalArgumentException("Invalid CRC byte range");
        }
        int crc = 0;
        for (int i = offset; i < offset + length; i++) {
            crc ^= input[i] & 0xFF;
            for (int bit = 0; bit < 8; bit++) {
                crc = ((crc & 0x80) != 0 ? (crc << 1) ^ 0x07 : crc << 1) & 0xFF;
            }
        }
        return crc;
    }

    /** Validates exactly one received 20-byte frame. This is CRC, not message authentication. */
    public static Notification parseNotification(byte[] raw) {
        DkAuthFrames.requireLength(raw, 20, "notification");
        byte[] copy = raw.clone();
        int head = ((copy[0] & 0xFF) << 8) | (copy[1] & 0xFF);
        if ((head != 0xA55A && head != 0xB55B) || (copy[18] & 0xFF) != 0xF5
                || (copy[19] & 0xFF) != 0xFA || crc8(copy, 0, 17) != (copy[17] & 0xFF)) {
            throw new IllegalArgumentException("Invalid notification header, tail or CRC");
        }
        return new Notification(copy);
    }

    public static VehicleRandom parseVehicleRandom(Notification frame) {
        requirePrefix(frame, 0x2A, 0xD6);
        byte[] data = frame.raw;
        return new VehicleRandom(data[4] & 0xFF, Arrays.copyOfRange(data, 5, 13), data[13] & 0xFF);
    }

    public static int parseAuthResult(Notification frame) {
        requirePrefix(frame, 0x2B, 0xD8);
        return frame.raw[4] & 0xFF;
    }

    /** Deliberately stricter than the original JNI's unchecked dataInfo[2]/[3] access. */
    public static ControlReply parseControlReply(Notification frame) {
        requirePrefix(frame, 0x24, 0xE5);
        return new ControlReply(frame.raw[4] & 0xFF, frame.raw[5] & 0xFF);
    }

    /** Only dataInfo[0] is a status type marker; [1]/[2] have no verified prefix rule. */
    public static VehicleStatus parseVehicleStatus(Notification frame) {
        if (frame == null || frame.responseType() != 0x3D) {
            throw new IllegalArgumentException("Unexpected vehicle status response type");
        }
        // Native accepts dataInfo length >=15. Validated notifications always expose 16.
        return new VehicleStatus(frame.raw[5] & 0xFF, frame.raw[6] & 0xFF,
                frame.raw[7] & 0xFF, frame.raw[8] & 0xFF);
    }

    private static void requirePrefix(Notification frame, int first, int second) {
        if (frame == null || (frame.raw[2] & 0xFF) != first || (frame.raw[3] & 0xFF) != second) {
            throw new IllegalArgumentException("Unexpected notification dataInfo prefix");
        }
    }

    private static void requireByte(int value, String name) {
        if (value < 0 || value > 255) {
            throw new IllegalArgumentException(name + " must be an unsigned byte");
        }
    }

    public static final class Notification {
        private final byte[] raw;
        private Notification(byte[] validatedCopy) { raw = validatedCopy; }
        public byte[] raw() { return raw.clone(); }
        /** Original assembler slice raw[2:18]: 15 payload bytes PLUS the outer CRC. */
        public byte[] dataInfo() { return Arrays.copyOfRange(raw, 2, 18); }
        public byte[] payload() { return Arrays.copyOfRange(raw, 2, 17); }
        public int responseType() { return raw[2] & 0xFF; }
    }

    public static final class VehicleRandom {
        public final int keyState;
        public final int reportedCrcFlag;
        private final byte[] random;
        private VehicleRandom(int state, byte[] value, int flag) {
            keyState = state;
            random = value;
            reportedCrcFlag = flag;
        }
        public byte[] random() { return random.clone(); }
        /** Matches the DEX gate; outer transport CRC was checked independently. */
        public boolean permitsAuthAttempt() { return keyState == 1 && reportedCrcFlag == 1; }
    }

    /** Two-bit wire codes are preserved; codes 0/3 are not promoted to known states. */
    public static final class VehicleStatus {
        public final int powerGearRaw;
        public final int frontLeftDoor;
        public final int frontRightDoor;
        public final int rearLeftDoor;
        public final int rearRightDoor;
        public final int tailgate;
        public final int hood;
        public final int frontLeftLock;
        public final int frontRightLock;
        public final int rearLeftLock;
        public final int rearRightLock;
        public final int tailgateLock;
        private VehicleStatus(int power, int doors, int front, int rear) {
            powerGearRaw = power;
            frontLeftDoor = doors & 3;
            frontRightDoor = (doors >>> 2) & 3;
            rearLeftDoor = (doors >>> 4) & 3;
            rearRightDoor = (doors >>> 6) & 3;
            tailgate = front & 3;
            hood = (front >>> 2) & 3;
            frontLeftLock = (front >>> 4) & 3;
            frontRightLock = (front >>> 6) & 3;
            rearLeftLock = rear & 3;
            rearRightLock = (rear >>> 2) & 3;
            tailgateLock = (rear >>> 4) & 3;
        }
        public boolean allClosuresClosed() {
            return frontLeftDoor == 1 && frontRightDoor == 1 && rearLeftDoor == 1
                    && rearRightDoor == 1 && tailgate == 1 && hood == 1;
        }
        /** Four door locks only; this does not imply that any door or cover is closed. */
        public boolean allDoorLocksLocked() {
            return frontLeftLock == 2 && frontRightLock == 2 && rearLeftLock == 2 && rearRightLock == 2;
        }
        public boolean allDoorLocksUnlocked() {
            return frontLeftLock == 1 && frontRightLock == 1 && rearLeftLock == 1 && rearRightLock == 1;
        }
        /** Matches the original JNI isDoorLockLocked composite predicate. */
        public boolean reportsLockedWithClosedClosures() {
            return allClosuresClosed() && allDoorLocksLocked();
        }
    }

    public static final class ControlReply {
        public final int echoedCommand;
        public final int result;
        private ControlReply(int command, int code) { echoedCommand = command; result = code; }
        public boolean reportsSuccessFor(int expectedCommand) {
            requireByte(expectedCommand, "expectedCommand");
            return result == 1 && echoedCommand == expectedCommand;
        }
    }
}
