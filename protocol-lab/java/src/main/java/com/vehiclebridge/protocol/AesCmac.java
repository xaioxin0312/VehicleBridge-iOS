package com.vehiclebridge.protocol;

import java.security.GeneralSecurityException;
import javax.crypto.Cipher;

/** RFC 4493 AES-128-CMAC; package-private to keep the protocol API narrow. */
final class AesCmac {
    private AesCmac() {
    }

    static byte[] compute(byte[] key, byte[] message) throws GeneralSecurityException {
        DkAuthFrames.requireLength(key, 16, "CMAC key");
        if (message == null) {
            throw new IllegalArgumentException("CMAC message must not be null");
        }
        byte[] keyCopy = key.clone();
        byte[] messageCopy = message.clone();
        byte[] zero = new byte[16];
        byte[] l = null;
        byte[] k1 = null;
        byte[] k2 = null;
        byte[] chain = new byte[16];
        byte[] work = new byte[16];
        try {
            Cipher cipher = Aes128.newEncryptCipher(keyCopy);
            l = cipher.doFinal(zero);
            k1 = doubleBlock(l);
            k2 = doubleBlock(k1);

            int blockCount = messageCopy.length / 16;
            boolean complete = messageCopy.length != 0 && messageCopy.length % 16 == 0;
            if (!complete) {
                blockCount++;
            }
            for (int blockIndex = 0; blockIndex < blockCount - 1; blockIndex++) {
                for (int i = 0; i < 16; i++) {
                    work[i] = (byte) (chain[i] ^ messageCopy[blockIndex * 16 + i]);
                }
                byte[] next = cipher.doFinal(work);
                DkAuthFrames.wipe(chain);
                chain = next;
            }

            int finalOffset = (blockCount - 1) * 16;
            int remaining = messageCopy.length - finalOffset;
            for (int i = 0; i < 16; i++) {
                work[i] = 0;
            }
            System.arraycopy(messageCopy, finalOffset, work, 0, remaining);
            if (!complete) {
                work[remaining] = (byte) 0x80;
            }
            byte[] subkey = complete ? k1 : k2;
            for (int i = 0; i < 16; i++) {
                work[i] ^= subkey[i] ^ chain[i];
            }
            return cipher.doFinal(work);
        } finally {
            DkAuthFrames.wipe(keyCopy);
            DkAuthFrames.wipe(messageCopy);
            DkAuthFrames.wipe(zero);
            DkAuthFrames.wipe(l);
            DkAuthFrames.wipe(k1);
            DkAuthFrames.wipe(k2);
            DkAuthFrames.wipe(chain);
            DkAuthFrames.wipe(work);
        }
    }

    /** Multiplies a big-endian block by x in GF(2^128), using Rb = 0x87. */
    private static byte[] doubleBlock(byte[] input) {
        byte[] output = new byte[16];
        int carry = 0;
        for (int i = 15; i >= 0; i--) {
            int value = input[i] & 0xFF;
            output[i] = (byte) ((value << 1) | carry);
            carry = value >>> 7;
        }
        if (carry != 0) {
            output[15] ^= (byte) 0x87;
        }
        return output;
    }
}
