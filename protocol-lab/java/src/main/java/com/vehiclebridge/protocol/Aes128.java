package com.vehiclebridge.protocol;

import java.security.GeneralSecurityException;
import javax.crypto.Cipher;
import javax.crypto.spec.SecretKeySpec;

/** Internal AES-128 single-block primitive shared with the offline self-test. */
final class Aes128 {
    private Aes128() {
    }

    static byte[] encryptBlock(byte[] key, byte[] block) throws GeneralSecurityException {
        DkAuthFrames.requireLength(key, 16, "AES key");
        DkAuthFrames.requireLength(block, 16, "AES block");
        byte[] keyCopy = key.clone();
        byte[] blockCopy = block.clone();
        try {
            return newEncryptCipher(keyCopy).doFinal(blockCopy);
        } finally {
            DkAuthFrames.wipe(keyCopy);
            DkAuthFrames.wipe(blockCopy);
        }
    }

    static Cipher newEncryptCipher(byte[] key) throws GeneralSecurityException {
        DkAuthFrames.requireLength(key, 16, "AES key");
        Cipher cipher = Cipher.getInstance("AES/ECB/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"));
        return cipher;
    }
}
