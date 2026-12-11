#ifndef SK_PREVIEW_POLICY_H
#define SK_PREVIEW_POLICY_H
#include <stdbool.h>
#include <math.h>
#include <string.h>
/* Observation-only policy. Results are UI labels, never BLE commands. */
typedef enum { SKPreviewNone, SKPreviewNear, SKPreviewFar } SKPreviewLabel;
typedef struct {
    int nearRSSI, farRSSI;
    double lastSample, nearSince, farSince;
    bool hasSample, nearTiming, farTiming;
} SKPreviewState;
static inline void sk_preview_init(SKPreviewState *s, int nearRSSI, int farRSSI) {
    if (!s) return;
    memset(s, 0, sizeof *s); s->nearRSSI = nearRSSI; s->farRSSI = farRSSI;
}
static inline bool sk_preview_fresh(const SKPreviewState *s, double now) {
    return s && s->hasSample && isfinite(now) && now >= s->lastSample && now - s->lastSample <= 4.0;
}
static inline SKPreviewLabel sk_preview_sample(SKPreviewState *s, double now, int rssi, bool gate) {
    if (!s) return SKPreviewNone;
    if (!isfinite(now) || now < 0 || rssi < -110 || rssi > -1 || !gate ||
        s->nearRSSI < -110 || s->nearRSSI > -20 || s->farRSSI < -110 ||
        s->farRSSI > -20 || s->nearRSSI - s->farRSSI < 5) {
        sk_preview_init(s, s->nearRSSI, s->farRSSI); return SKPreviewNone;
    }
    if (!sk_preview_fresh(s, now)) s->nearTiming = s->farTiming = false;
    s->lastSample = now; s->hasSample = true;
    if (rssi >= s->nearRSSI) {
        s->farTiming = false;
        if (!s->nearTiming) { s->nearTiming = true; s->nearSince = now; }
        return now - s->nearSince >= 1.0 ? SKPreviewNear : SKPreviewNone;
    }
    if (rssi <= s->farRSSI) {
        s->nearTiming = false;
        if (!s->farTiming) { s->farTiming = true; s->farSince = now; }
        return now - s->farSince >= 5.0 ? SKPreviewFar : SKPreviewNone;
    }
    s->nearTiming = s->farTiming = false; return SKPreviewNone;
}
#endif
