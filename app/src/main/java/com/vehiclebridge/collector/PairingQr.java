package com.vehiclebridge.collector;

import com.google.zxing.BarcodeFormat;
import com.google.zxing.EncodeHintType;
import com.google.zxing.WriterException;
import com.google.zxing.common.BitMatrix;
import com.google.zxing.qrcode.QRCodeWriter;
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel;
import java.nio.charset.StandardCharsets;
import java.util.EnumMap;
import java.util.Map;

/** QR matrix is generated from the exact JSON that the copy action exports. No Android UI dependency. */
public final class PairingQr {
    private PairingQr() { }
    public static BitMatrix encode(String json, int pixels) throws WriterException {
        if (json == null || json.getBytes(StandardCharsets.UTF_8).length > PairingConfig.MAX_QR_BYTES)
            throw new IllegalArgumentException("配对内容超过 2900 UTF-8 字节");
        if (pixels < 256 || pixels > 2048) throw new IllegalArgumentException("二维码尺寸须为 256..2048");
        Map<EncodeHintType, Object> hints = new EnumMap<>(EncodeHintType.class);
        hints.put(EncodeHintType.CHARACTER_SET, "UTF-8");
        // L keeps the explicit 2900-byte contract scannable even at QR version 40 (M holds only 2331).
        hints.put(EncodeHintType.ERROR_CORRECTION, ErrorCorrectionLevel.L);
        hints.put(EncodeHintType.MARGIN, 4);
        return new QRCodeWriter().encode(json, BarcodeFormat.QR_CODE, pixels, pixels, hints);
    }
}
