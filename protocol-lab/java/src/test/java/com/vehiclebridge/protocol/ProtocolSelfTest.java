package com.vehiclebridge.protocol;

import java.io.IOException;
import java.io.InputStream;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Properties;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import javax.crypto.Cipher;
import javax.crypto.spec.SecretKeySpec;

/** Self-contained offline test executable; uses public synthetic material only. */
public final class ProtocolSelfTest {
    private static int checks;

    private ProtocolSelfTest() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            throw new IllegalArgumentException("Expected the synthetic golden properties file path");
        }
        Properties vectors = load(Paths.get(args[0]));
        testAesKnownAnswer();
        testRfc4493();
        testGoldenFrames(vectors);
        testFrameMeaning(vectors);
        testParameters();
        testIsolation(vectors);
        System.out.println("PASS: " + checks + " offline checks; no BLE, network, or credential import");
    }

    private static void testAesKnownAnswer() throws Exception {
        // FIPS 197, Appendix C.1: AES-128 cipher example.
        byte[] key = hex("000102030405060708090A0B0C0D0E0F");
        byte[] plain = hex("00112233445566778899AABBCCDDEEFF");
        byte[] keyBefore = key.clone();
        byte[] plainBefore = plain.clone();
        equal("AES-128 FIPS 197 C.1", hex("69C4E0D86A7B0430D8CDB78070B4C55A"),
                Aes128.encryptBlock(key, plain));
        equal("AES key unchanged", keyBefore, key);
        equal("AES block unchanged", plainBefore, plain);
        System.out.println("PASS: AES-128 known answer");
    }

    private static void testRfc4493() throws Exception {
        byte[] key = hex("2B7E151628AED2A6ABF7158809CF4F3C");
        byte[] all = hex("6BC1BEE22E409F96E93D7E117393172A"
                + "AE2D8A571E03AC9C9EB76FAC45AF8E51"
                + "30C81C46A35CE411E5FBC1191A0A52EF"
                + "F69F2445DF4F9B17AD2B417BE66C3710");
        int[] lengths = {0, 16, 40, 64};
        String[] expected = {
            "BB1D6929E95937287FA37D129B756746",
            "070A16B46B4D4144F79BDD9DD04A287C",
            "DFA66747DE9AE63030CA32611497C827",
            "51F0BEBF7E3B9D92FC49741779363CFE"
        };
        byte[] keyBefore = key.clone();
        for (int i = 0; i < lengths.length; i++) {
            byte[] message = Arrays.copyOf(all, lengths[i]);
            byte[] before = message.clone();
            equal("RFC 4493 example " + (i + 1), hex(expected[i]), AesCmac.compute(key, message));
            equal("CMAC message unchanged " + lengths[i], before, message);
            equal("CMAC key unchanged " + lengths[i], keyBefore, key);
        }
        System.out.println("PASS: RFC 4493 all 4 full CMAC tags (0/16/40/64 bytes)");
    }

    private static void testGoldenFrames(Properties vectors) throws Exception {
        truth("golden format", "vehiclebridge-dk-auth-golden-v1".equals(vectors.getProperty("format")));
        String[] names = vectors.getProperty("cases").split(",");
        truth("four independent goldens", names.length == 4);
        for (String name : names) {
            byte[] dk = DkAuthFrames.decodeDkHex(vectors.getProperty(name + ".dk"));
            byte[] car = hex(vectors.getProperty(name + ".car"));
            byte[] app = hex(vectors.getProperty(name + ".app"));
            byte[] dkBefore = dk.clone();
            byte[] carBefore = car.clone();
            byte[] appBefore = app.clone();
            byte[] expected = hex(vectors.getProperty(name + ".frame"));
            byte[] actual = DkAuthFrames.build(dk, car, app);
            equal(name + " independent golden frame", expected, actual);
            truth(name + " golden SHA-256", vectors.getProperty(name + ".frameSha256")
                    .equals(hexText(MessageDigest.getInstance("SHA-256").digest(actual))
                            .toLowerCase(Locale.ROOT)));
            truth(name + " 20-byte frame", actual.length == 20);
            truth(name + " byte framing", (actual[0] & 0xFF) == 0x5B
                    && (actual[1] & 0xFF) == 0xB5 && (actual[18] & 0xFF) == 0xF5
                    && (actual[19] & 0xFF) == 0xFA);
            equal(name + " DK unchanged", dkBefore, dk);
            equal(name + " car unchanged", carBefore, car);
            equal(name + " app unchanged", appBefore, app);
            byte[] second = DkAuthFrames.build(dk, car, app);
            equal(name + " deterministic", expected, second);
            truth(name + " fresh output", actual != second && actual != dk
                    && actual != car && actual != app);
            Arrays.fill(actual, (byte) 0);
            equal(name + " output mutation isolation", expected, second);
            Arrays.fill(dk, (byte) 0);
            Arrays.fill(car, (byte) 0);
            Arrays.fill(app, (byte) 0);
            equal(name + " input mutation after return", expected, second);
            System.out.println("GOLDEN " + name + " frame=" + hexText(second)
                    + " sha256=" + vectors.getProperty(name + ".frameSha256"));
        }
        System.out.println("PASS: 4 independently generated offline synthetic frames");
    }

    private static void testFrameMeaning(Properties vectors) throws Exception {
        // A separate JCE decrypt path checks DATA, MAC truncation and mask order.
        byte[] dk = DkAuthFrames.decodeDkHex(vectors.getProperty("dex_selftest_inputs.dk"));
        byte[] car = hex(vectors.getProperty("dex_selftest_inputs.car"));
        byte[] app = hex(vectors.getProperty("dex_selftest_inputs.app"));
        byte[] frame = DkAuthFrames.build(dk, car, app);
        MessageDigest hash = MessageDigest.getInstance("SHA-256");
        hash.update(dk);
        hash.update(car);
        byte[] derived = hash.digest(app);
        byte[] ek = Arrays.copyOfRange(derived, 0, 16);
        byte[] ck = Arrays.copyOfRange(derived, 16, 32);
        Cipher cipher = Cipher.getInstance("AES/ECB/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(ek, "AES"));
        byte[] mixed = cipher.doFinal(Arrays.copyOfRange(frame, 2, 18));
        byte[] message = new byte[16];
        for (int i = 0; i < 8; i++) {
            message[i] = (byte) (mixed[i] ^ car[i]);
            message[i + 8] = (byte) (mixed[i + 8] ^ app[i]);
        }
        byte[] data12 = hex("D8FFFFFFFFFFFFFFFFFFFFFF");
        equal("DATA12 D8 plus 11 FF", data12, Arrays.copyOf(message, 12));
        equal("CMAC first 4 bytes", Arrays.copyOf(AesCmac.compute(ck, data12), 4),
                Arrays.copyOfRange(message, 12, 16));
        different("car/app order matters", frame, DkAuthFrames.build(dk, app, car));
        byte[] changedDk = dk.clone();
        changedDk[0] ^= 1;
        different("DK participates", frame, DkAuthFrames.build(changedDk, car, app));
        byte[] changedCar = car.clone();
        changedCar[0] ^= 1;
        different("car participates", frame, DkAuthFrames.build(dk, changedCar, app));
        byte[] changedApp = app.clone();
        changedApp[0] ^= 1;
        different("app participates", frame, DkAuthFrames.build(dk, car, changedApp));
        System.out.println("PASS: frame byte layout, DATA12, MAC prefix, XOR and ordering");
    }

    private static void testParameters() throws Exception {
        final byte[] dk = new byte[16];
        final byte[] random = new byte[8];
        expectInvalid("null DK", new CheckedAction() {
            public void run() { DkAuthFrames.build(null, random, random); }
        });
        int[] badDkLengths = {0, 1, 8, 15, 17, 24, 32, 64};
        for (final int length : badDkLengths) {
            expectInvalid("DK length " + length, new CheckedAction() {
                public void run() { DkAuthFrames.build(new byte[length], random, random); }
            });
        }
        expectInvalid("null car", new CheckedAction() {
            public void run() { DkAuthFrames.build(dk, null, random); }
        });
        expectInvalid("null app", new CheckedAction() {
            public void run() { DkAuthFrames.build(dk, random, null); }
        });
        int[] badRandomLengths = {0, 1, 7, 9, 16};
        for (final int length : badRandomLengths) {
            expectInvalid("car length " + length, new CheckedAction() {
                public void run() { DkAuthFrames.build(dk, new byte[length], random); }
            });
            expectInvalid("app length " + length, new CheckedAction() {
                public void run() { DkAuthFrames.build(dk, random, new byte[length]); }
            });
        }
        String valid = "0123456789ABCDEF0123456789ABCDEF";
        final String[] badText = {null, "", " ", valid.substring(1), valid + "0",
            valid + valid, " " + valid, valid + " ", "0x" + valid,
            "G" + valid.substring(1), valid.substring(0, 31) + "g",
            valid.substring(0, 15) + ":" + valid.substring(16),
            valid.substring(0, 15) + " " + valid.substring(16),
            "\uFF10" + valid.substring(1), "\u0660" + valid.substring(1),
            valid.substring(0, 15) + "\n" + valid.substring(16)};
        for (final String value : badText) {
            expectInvalid("strict hex parameter", new CheckedAction() {
                public void run() { DkAuthFrames.decodeDkHex(value); }
            });
        }
        equal("mixed-case hex", hex(valid),
                DkAuthFrames.decodeDkHex("0123456789aBcDeF0123456789AbCdEf"));
        expectInvalid("CMAC null key", new CheckedAction() {
            public void run() throws GeneralSecurityException { AesCmac.compute(null, random); }
        });
        expectInvalid("CMAC 15-byte key", new CheckedAction() {
            public void run() throws GeneralSecurityException { AesCmac.compute(new byte[15], random); }
        });
        expectInvalid("CMAC 24-byte key", new CheckedAction() {
            public void run() throws GeneralSecurityException { AesCmac.compute(new byte[24], random); }
        });
        expectInvalid("CMAC null message", new CheckedAction() {
            public void run() throws GeneralSecurityException { AesCmac.compute(dk, null); }
        });
        expectInvalid("AES null block", new CheckedAction() {
            public void run() throws GeneralSecurityException { Aes128.encryptBlock(dk, null); }
        });
        expectInvalid("AES wrong block length", new CheckedAction() {
            public void run() throws GeneralSecurityException { Aes128.encryptBlock(dk, random); }
        });
        System.out.println("PASS: strict raw DK/random lengths, ASCII hex and parameter errors");
    }

    private static void testIsolation(final Properties vectors) throws Exception {
        Class<?>[] libraryClasses = {DkAuthFrames.class, Aes128.class, AesCmac.class};
        for (Class<?> libraryClass : libraryClasses) {
            for (Field field : libraryClass.getDeclaredFields()) {
                truth("library field stores only primitive constant", Modifier.isStatic(field.getModifiers())
                        && Modifier.isFinal(field.getModifiers()) && field.getType().isPrimitive());
            }
        }
        final byte[] dk = DkAuthFrames.decodeDkHex(vectors.getProperty("asymmetric.dk"));
        final byte[] car = hex(vectors.getProperty("asymmetric.car"));
        final byte[] app = hex(vectors.getProperty("asymmetric.app"));
        final byte[] expected = hex(vectors.getProperty("asymmetric.frame"));
        ExecutorService executor = Executors.newFixedThreadPool(4);
        try {
            List<Callable<Boolean>> tasks = new ArrayList<Callable<Boolean>>();
            for (int worker = 0; worker < 4; worker++) {
                tasks.add(new Callable<Boolean>() {
                    public Boolean call() {
                        for (int round = 0; round < 16; round++) {
                            if (!Arrays.equals(expected, DkAuthFrames.build(dk, car, app))) {
                                return Boolean.FALSE;
                            }
                        }
                        return Boolean.TRUE;
                    }
                });
            }
            for (Future<Boolean> future : executor.invokeAll(tasks)) {
                truth("parallel independent calls", future.get().booleanValue());
            }
        } finally {
            executor.shutdownNow();
        }
        byte[] aliasRandom = car.clone();
        equal("aliased random inputs", DkAuthFrames.build(dk, car, car),
                DkAuthFrames.build(dk, aliasRandom, aliasRandom));
        System.out.println("PASS: stateless API, fresh arrays and parallel calls (4 x 16)");
    }

    private static Properties load(Path path) throws IOException {
        Properties properties = new Properties();
        try (InputStream input = Files.newInputStream(path)) {
            properties.load(input);
        }
        return properties;
    }

    private interface CheckedAction {
        void run() throws Exception;
    }

    private static void expectInvalid(String name, CheckedAction action) throws Exception {
        checks++;
        try {
            action.run();
        } catch (IllegalArgumentException expected) {
            String message = expected.getMessage();
            if (message == null || message.length() == 0) {
                throw new AssertionError(name + ": missing parameter diagnostic");
            }
            if (message.contains("0123456789") || message.contains("ABCDEF")) {
                throw new AssertionError(name + ": diagnostic contains input material");
            }
            return;
        }
        throw new AssertionError(name + ": expected IllegalArgumentException");
    }

    private static void equal(String name, byte[] expected, byte[] actual) {
        checks++;
        if (!Arrays.equals(expected, actual)) {
            // Deliberately do not print inputs or derived material on failure.
            throw new AssertionError(name + ": byte mismatch");
        }
    }

    private static void different(String name, byte[] first, byte[] second) {
        checks++;
        if (Arrays.equals(first, second)) {
            throw new AssertionError(name + ": unexpectedly identical output");
        }
    }

    private static void truth(String name, boolean value) {
        checks++;
        if (!value) {
            throw new AssertionError(name);
        }
    }

    private static byte[] hex(String value) {
        if (value == null || value.length() % 2 != 0) {
            throw new IllegalArgumentException("Invalid synthetic hex fixture");
        }
        byte[] output = new byte[value.length() / 2];
        for (int i = 0; i < output.length; i++) {
            int high = Character.digit(value.charAt(i * 2), 16);
            int low = Character.digit(value.charAt(i * 2 + 1), 16);
            if (high < 0 || low < 0) {
                throw new IllegalArgumentException("Invalid synthetic hex fixture");
            }
            output[i] = (byte) ((high << 4) | low);
        }
        return output;
    }

    private static String hexText(byte[] value) {
        char[] digits = "0123456789ABCDEF".toCharArray();
        char[] output = new char[value.length * 2];
        for (int i = 0; i < value.length; i++) {
            output[i * 2] = digits[(value[i] & 0xFF) >>> 4];
            output[i * 2 + 1] = digits[value[i] & 0x0F];
        }
        return new String(output);
    }
}
