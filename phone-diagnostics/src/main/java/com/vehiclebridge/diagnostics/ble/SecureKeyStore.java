package com.vehiclebridge.diagnostics.ble;

import android.app.KeyguardManager;
import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import org.json.JSONObject;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** AES-GCM envelope in noBackupFilesDir, with its AES key held by AndroidKeyStore. */
public final class SecureKeyStore {
    private static final String ALIAS = "vehiclebridge.local.dk.v1";
    private static final byte[] AAD = "vehiclebridge/dk-local-store/1".getBytes(StandardCharsets.US_ASCII);
    private final Context context;
    private final AtomicFile file;
    private JSONObject document;

    public SecureKeyStore(Context context) throws Exception {
        this.context = context.getApplicationContext();
        file = new AtomicFile(new File(this.context.getNoBackupFilesDir(), "digital-key-v1.enc"));
        if (file.getBaseFile().exists() || new File(file.getBaseFile() + ".bak").exists()) {
            byte[] envelope = file.readFully();
            byte[] clear = null;
            try {
                if (envelope.length < 33 || envelope.length > 32768 || envelope[0] != 1) {
                    throw new IllegalStateException("Invalid local storage envelope");
                }
                byte[] iv = Arrays.copyOfRange(envelope, 1, 13);
                Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
                cipher.init(Cipher.DECRYPT_MODE, key(false), new GCMParameterSpec(128, iv));
                cipher.updateAAD(AAD);
                clear = cipher.doFinal(envelope, 13, envelope.length - 13);
                String json = new String(clear, StandardCharsets.UTF_8);
                StrictBindingJson.validate(json);
                document = new JSONObject(json);
                validateDocument();
            } finally {
                Arrays.fill(envelope, (byte) 0);
                if (clear != null) Arrays.fill(clear, (byte) 0);
            }
        } else {
            document = new JSONObject();
            document.put("version", 1);
            document.put("unresolved", false);
            document.put("nextCounter", -1);
        }
    }

    private void validateDocument() throws Exception { CounterHighWater.validateAndMigrate(document); }

    public synchronized KeyBinding binding() throws Exception {
        return document.has("binding") ? KeyBinding.fromJson(document.getJSONObject("binding").toString()) : null;
    }
    public synchronized boolean unresolved() { return document.optBoolean("unresolved", true); }
    public synchronized int nextCounter() { return document.optInt("nextCounter", -1); }

    public synchronized void replaceBinding(KeyBinding binding) throws Exception {
        JSONObject changed = copy();
        CounterHighWater.replaceBinding(changed, binding);
        persist(changed);
    }

    public synchronized void deleteBinding() throws Exception {
        JSONObject changed = copy();
        CounterHighWater.deleteBinding(changed);
        persist(changed);
    }

    /** Durable unresolved journal and counter reservation must precede the BLE write. */
    public synchronized int reserveControl(int command) throws Exception {
        JSONObject changed = copy();
        int counter = CounterHighWater.reserveControl(changed, command, System.currentTimeMillis());
        persist(changed);
        return counter;
    }

    /** Positive matching ACK after successful response write, or a synchronous not-queued result only. */
    public synchronized void resolveAcknowledged() throws Exception { resolve(); }
    /** Separate explicit UI confirmation after inspecting the actual vehicle. Does not reset counter. */
    public synchronized void recoverAfterPhysicalCheck() throws Exception { resolve(); }
    private void resolve() throws Exception {
        JSONObject changed = copy();
        changed.put("unresolved", false);
        changed.remove("pendingCommand");
        changed.remove("pendingCounter");
        changed.remove("pendingAtUnixMs");
        persist(changed);
    }
    private JSONObject copy() throws Exception { return new JSONObject(document.toString()); }

    private SecretKey key(boolean create) throws Exception {
        KeyguardManager lock = (KeyguardManager) context.getSystemService(Context.KEYGUARD_SERVICE);
        if (lock == null || !lock.isDeviceSecure()) throw new IllegalStateException("A device screen lock is required");
        if (lock.isDeviceLocked()) throw new IllegalStateException("Unlock the device first");
        KeyStore keystore = KeyStore.getInstance("AndroidKeyStore");
        keystore.load(null);
        if (keystore.containsAlias(ALIAS)) return (SecretKey) keystore.getKey(ALIAS, null);
        if (!create) throw new IllegalStateException("Local encryption key is missing");
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).build());
        return generator.generateKey();
    }

    private void persist(JSONObject changed) throws Exception {
        CounterHighWater.validateAndMigrate(changed);
        byte[] clear = changed.toString().getBytes(StandardCharsets.UTF_8);
        if (clear.length > 32739) {
            Arrays.fill(clear, (byte) 0);
            throw new IllegalStateException("Local storage size exceeded");
        }
        byte[] encrypted = null;
        FileOutputStream output = null;
        try {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, key(true));
            cipher.updateAAD(AAD);
            encrypted = cipher.doFinal(clear);
            byte[] iv = cipher.getIV();
            if (iv.length != 12) throw new IllegalStateException("Unexpected GCM IV length");
            byte[] envelope = ByteBuffer.allocate(1 + iv.length + encrypted.length)
                    .put((byte) 1).put(iv).put(encrypted).array();
            try {
                output = file.startWrite();
                output.write(envelope);
                output.getFD().sync();
                file.finishWrite(output);
                output = null;
                document = changed;
            } finally { Arrays.fill(envelope, (byte) 0); }
        } catch (Exception problem) {
            if (output != null) file.failWrite(output);
            throw problem;
        } finally {
            Arrays.fill(clear, (byte) 0);
            if (encrypted != null) Arrays.fill(encrypted, (byte) 0);
        }
    }
}
