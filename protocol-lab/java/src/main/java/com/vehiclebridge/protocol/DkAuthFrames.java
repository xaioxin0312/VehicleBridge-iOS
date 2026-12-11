package com.vehiclebridge.protocol;

import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;

/**
 * Offline translation of the recovered phone DEX DK authentication-frame path.
 * This class performs no I/O and retains no input or derived-key references.
 */
public final class DkAuthFrames {
    private static final int DK_BYTES = 16;
    private static final int RANDOM_BYTES = 8;

    private DkAuthFrames() {
    }

    /**
     * Builds a fresh 20-byte 5BB5 authentication frame from raw (decoded) DK bytes.
     *
     * @param dk exactly 16 raw bytes, corresponding to 32 hexadecimal characters
     * @param carRandom exactly 8 bytes, first in both the hash and XOR mask
     * @param appRandom exactly 8 bytes, second in both the hash and XOR mask
     * @return a new array containing 5B B5, 16 encrypted bytes, and F5 FA
     * @throws IllegalArgumentException for a null input or an incorrect byte count
     * @throws IllegalStateException if the required JCE algorithms are unavailable
     */
    public static byte[] build(byte[] dk, byte[] carRandom, byte[] appRandom) {
        requireLength(dk, DK_BYTES, "dk");
        requireLength(carRandom, RANDOM_BYTES, "carRandom");
        requireLength(appRandom, RANDOM_BYTES, "appRandom");

        byte[] dkCopy = dk.clone();
        byte[] carCopy = carRandom.clone();
        byte[] appCopy = appRandom.clone();
        byte[] hash = null;
        byte[] ek = null;
        byte[] ck = null;
        byte[] data12 = new byte[12];
        byte[] mac = null;
        byte[] mixedBlock = new byte[16];
        byte[] encryptedBlock = null;
        MessageDigest digest = null;
        try {
            digest = MessageDigest.getInstance("SHA-256");
            digest.update(dkCopy);
            digest.update(carCopy);
            digest.update(appCopy);
            hash = digest.digest();
            ek = Arrays.copyOfRange(hash, 0, 16);
            ck = Arrays.copyOfRange(hash, 16, 32);

            Arrays.fill(data12, (byte) 0xFF);
            data12[0] = (byte) 0xD8;
            mac = AesCmac.compute(ck, data12);
            System.arraycopy(data12, 0, mixedBlock, 0, data12.length);
            System.arraycopy(mac, 0, mixedBlock, data12.length, 4);
            for (int i = 0; i < RANDOM_BYTES; i++) {
                mixedBlock[i] ^= carCopy[i];
                mixedBlock[RANDOM_BYTES + i] ^= appCopy[i];
            }

            encryptedBlock = Aes128.encryptBlock(ek, mixedBlock);
            byte[] frame = new byte[20];
            frame[0] = (byte) 0x5B;
            frame[1] = (byte) 0xB5;
            System.arraycopy(encryptedBlock, 0, frame, 2, 16);
            frame[18] = (byte) 0xF5;
            frame[19] = (byte) 0xFA;
            return frame;
        } catch (GeneralSecurityException exception) {
            throw new IllegalStateException("Required JCE algorithms are unavailable", exception);
        } finally {
            if (digest != null) {
                digest.reset();
            }
            wipe(dkCopy);
            wipe(carCopy);
            wipe(appCopy);
            wipe(hash);
            wipe(ek);
            wipe(ck);
            wipe(data12);
            wipe(mac);
            wipe(mixedBlock);
            wipe(encryptedBlock);
        }
    }

    /**
     * Strict optional text adapter: exactly 32 ASCII hexadecimal characters.
     * No trimming, prefixes, separators, Unicode digits, or silent truncation.
     * The returned array belongs to the caller; no text or byte reference is kept.
     *
     * @throws IllegalArgumentException for null, wrong length, or a non-hex character
     */
    public static byte[] decodeDkHex(String dkHex) {
        if (dkHex == null || dkHex.length() != DK_BYTES * 2) {
            throw new IllegalArgumentException("dkHex must contain exactly 32 ASCII hex characters");
        }
        // Validate before allocating decoded secret material.
        for (int i = 0; i < dkHex.length(); i++) {
            if (hexNibble(dkHex.charAt(i)) < 0) {
                throw new IllegalArgumentException("dkHex must contain exactly 32 ASCII hex characters");
            }
        }
        byte[] result = new byte[DK_BYTES];
        for (int i = 0; i < result.length; i++) {
            result[i] = (byte) ((hexNibble(dkHex.charAt(2 * i)) << 4)
                    | hexNibble(dkHex.charAt(2 * i + 1)));
        }
        return result;
    }

    private static int hexNibble(char value) {
        if (value >= '0' && value <= '9') {
            return value - '0';
        }
        if (value >= 'A' && value <= 'F') {
            return value - 'A' + 10;
        }
        if (value >= 'a' && value <= 'f') {
            return value - 'a' + 10;
        }
        return -1;
    }

    static void requireLength(byte[] value, int length, String name) {
        if (value == null || value.length != length) {
            throw new IllegalArgumentException(name + " must contain exactly " + length + " bytes");
        }
    }

    static void wipe(byte[] value) {
        if (value != null) {
            Arrays.fill(value, (byte) 0);
        }
    }
}
