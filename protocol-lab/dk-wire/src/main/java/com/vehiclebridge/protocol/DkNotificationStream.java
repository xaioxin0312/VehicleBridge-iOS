package com.vehiclebridge.protocol;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

/** Per-session bounded reassembler: at most 19 unconsumed bytes between feeds. */
public final class DkNotificationStream {
    private final byte[] window = new byte[20];
    private int count;

    /** Call only on the owning BLE serial queue. A new BLE session needs reset/new instance. */
    public List<DkWireCodec.Notification> feed(byte[] chunk) {
        if (chunk == null || chunk.length > 4096) {
            throw new IllegalArgumentException("A notification chunk must contain at most 4096 bytes");
        }
        List<DkWireCodec.Notification> frames = new ArrayList<DkWireCodec.Notification>();
        for (byte next : chunk) {
            window[count++] = next;
            if (count == window.length) {
                DkWireCodec.Notification parsed = null;
                try {
                    parsed = DkWireCodec.parseNotification(window);
                } catch (IllegalArgumentException invalid) {
                    // Slide one byte to resynchronize without trusting lengths in received input.
                }
                if (parsed == null) {
                    System.arraycopy(window, 1, window, 0, window.length - 1);
                    count = window.length - 1;
                } else {
                    frames.add(parsed);
                    Arrays.fill(window, (byte) 0);
                    count = 0;
                }
            }
        }
        return Collections.unmodifiableList(frames);
    }

    public int bufferedBytes() { return count; }

    public void reset() {
        Arrays.fill(window, (byte) 0);
        count = 0;
    }
}
