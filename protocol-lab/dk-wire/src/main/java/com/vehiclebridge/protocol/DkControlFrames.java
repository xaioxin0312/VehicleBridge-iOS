package com.vehiclebridge.protocol;

import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;

/** Offline DK lock/unlock frame construction, sharing the reviewed auth AES/CMAC primitives. */
public final class DkControlFrames {
    public enum Command {
        UNLOCK(0x05), LOCK(0x07);
        public final int wireCode;
        Command(int value) { wireCode = value; }
    }

    private DkControlFrames() { }

    /**
     * Caller owns the session, authentication, counter and fresh random lifecycle.
     * Counter must be 0..65535; no silent wrap, retries, counter allocation or transmission occurs.
     * extra8 is null for FF*8 or exactly eight bytes. The original accepts/truncates other lengths.
     */
    public static byte[] build(byte[] dk, byte[] carRandom, byte[] appRandom,
            Command command, int counter, byte[] extra8) {
        DkAuthFrames.requireLength(dk, 16, "dk");
        DkAuthFrames.requireLength(carRandom, 8, "carRandom");
        DkAuthFrames.requireLength(appRandom, 8, "appRandom");
        if (command == null || counter < 0 || counter > 65535) {
            throw new IllegalArgumentException("Command and unsigned 16-bit counter are required");
        }
        if (extra8 != null) {
            DkAuthFrames.requireLength(extra8, 8, "extra8");
        }
        byte[] dkCopy = dk.clone();
        byte[] carCopy = carRandom.clone();
        byte[] appCopy = appRandom.clone();
        byte[] data = new byte[12];
        byte[] hash = null;
        byte[] ek = null;
        byte[] ck = null;
        byte[] mac = null;
        byte[] mixed = new byte[16];
        byte[] encrypted = null;
        MessageDigest digest = null;
        try {
            Arrays.fill(data, (byte) 0xFF);
            data[0] = (byte) 0xE5;
            data[1] = (byte) command.wireCode;
            data[2] = (byte) (counter >>> 8);
            data[3] = (byte) counter;
            if (extra8 != null) {
                System.arraycopy(extra8, 0, data, 4, 8);
            }
            digest = MessageDigest.getInstance("SHA-256");
            digest.update(dkCopy);
            digest.update(carCopy);
            digest.update(appCopy);
            hash = digest.digest();
            ek = Arrays.copyOfRange(hash, 0, 16);
            ck = Arrays.copyOfRange(hash, 16, 32);
            mac = AesCmac.compute(ck, data);
            System.arraycopy(data, 0, mixed, 0, 12);
            System.arraycopy(mac, 0, mixed, 12, 4);
            for (int i = 0; i < 8; i++) {
                mixed[i] ^= carCopy[i];
                mixed[i + 8] ^= appCopy[i];
            }
            encrypted = Aes128.encryptBlock(ek, mixed);
            byte[] frame = new byte[20];
            frame[0] = 0x5B;
            frame[1] = (byte) 0xB5;
            System.arraycopy(encrypted, 0, frame, 2, 16);
            frame[18] = (byte) 0xF5;
            frame[19] = (byte) 0xFA;
            return frame;
        } catch (GeneralSecurityException problem) {
            throw new IllegalStateException("Required JCE algorithms are unavailable", problem);
        } finally {
            if (digest != null) { digest.reset(); }
            DkAuthFrames.wipe(dkCopy);
            DkAuthFrames.wipe(carCopy);
            DkAuthFrames.wipe(appCopy);
            DkAuthFrames.wipe(data);
            DkAuthFrames.wipe(hash);
            DkAuthFrames.wipe(ek);
            DkAuthFrames.wipe(ck);
            DkAuthFrames.wipe(mac);
            DkAuthFrames.wipe(mixed);
            DkAuthFrames.wipe(encrypted);
        }
    }
}
