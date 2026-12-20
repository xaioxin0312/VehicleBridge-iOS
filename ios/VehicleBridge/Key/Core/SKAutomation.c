#include "SKAutomation.h"

#include <math.h>
#include <string.h>

/* RSSI 127 and the weak/unavailable sentinel range are never observations. */
#define SK_AUTO_MIN_RSSI (-110)
#define SK_AUTO_MAX_RSSI (-1)
#define SK_RSSI_DEFAULT_ALPHA (0.2)

static bool valid_alpha(double alpha)
{
    return isfinite(alpha) && alpha >= 0.01 && alpha <= 1.0;
}

double sk_rssi_filter_default_alpha(void)
{
    return SK_RSSI_DEFAULT_ALPHA;
}

bool sk_rssi_filter_init(SKRSSIFilter *filter, double alpha)
{
    if (filter == NULL) return false;
    filter->alpha = valid_alpha(alpha) ? alpha : SK_RSSI_DEFAULT_ALPHA;
    filter->value = 0.0;
    filter->initialized = false;
    return valid_alpha(alpha);
}

void sk_rssi_filter_reset(SKRSSIFilter *filter)
{
    if (filter == NULL) return;
    filter->value = 0.0;
    filter->initialized = false;
}

bool sk_rssi_filter_sample(SKRSSIFilter *filter, int rawRSSI, int *filteredRSSI)
{
    if (filter == NULL || filteredRSSI == NULL) return false;
    if (!valid_alpha(filter->alpha)) {
        sk_rssi_filter_reset(filter);
        return false;
    }
    if (rawRSSI < SK_AUTO_MIN_RSSI || rawRSSI > SK_AUTO_MAX_RSSI) {
        sk_rssi_filter_reset(filter);
        return false;
    }
    if (!filter->initialized) {
        filter->value = (double)rawRSSI;
        filter->initialized = true;
    } else {
        filter->value += filter->alpha * ((double)rawRSSI - filter->value);
    }
    if (!isfinite(filter->value)) {
        sk_rssi_filter_reset(filter);
        return false;
    }
    *filteredRSSI = (int)lround(filter->value);
    return true;
}

void sk_motion_power_init(SKMotionPowerState *state)
{
    if (state == NULL) return;
    memset(state, 0, sizeof(*state));
    state->mode = SKMotionPowerNormal;
}

SKMotionPowerMode sk_motion_power_update(SKMotionPowerState *state, double now,
                                         bool observationValid, bool stationary,
                                         bool automaticEnabled)
{
    if (state == NULL) return SKMotionPowerNormal;
    if (!isfinite(now) || now < 0.0 || !observationValid) {
        sk_motion_power_init(state);
        return state->mode;
    }
    if (state->hasTime && now < state->lastNow) {
        sk_motion_power_init(state);
        return state->mode;
    }
    state->hasTime = true;
    state->lastNow = now;
    if (!stationary) {
        state->stationary = false;
        state->stationarySince = 0.0;
        state->mode = SKMotionPowerNormal;
        return state->mode;
    }
    if (!state->stationary) {
        state->stationary = true;
        state->stationarySince = now;
        state->mode = SKMotionPowerNormal;
    }
    double duration = now - state->stationarySince;
    if (duration >= 600.0 && !automaticEnabled) {
        state->mode = SKMotionPowerPaused;
    } else if (duration >= 120.0) {
        state->mode = SKMotionPowerLowRate;
    } else {
        state->mode = SKMotionPowerNormal;
    }
    return state->mode;
}

static bool known_command(uint8_t command)
{
    /* Proximity policy itself only emits unlock/lock. Other native actions are
       deliberately excluded from automation, even if transport supports them. */
    return command == SK_UNLOCK || command == SK_LOCK;
}

static void clear_holds(SKAutoState *s)
{
    s->nearTiming = false;
    s->farTiming = false;
    s->nearSince = 0.0;
    s->farSince = 0.0;
}

static void clear_samples(SKAutoState *s)
{
    clear_holds(s);
    s->hasSample = false;
    s->lastSample = 0.0;
    s->rawAwayFrames = 0;
    s->rawAwaySince = 0.0;
    s->lastRawFrameAt = 0.0;
}

/* Deliberately preserve the failure latch, clock, and cooldown history. */
static void clear_observations(SKAutoState *s)
{
    clear_samples(s);
    s->awayArmed = false;
    s->nearSeen = false;
    s->unlockedVisit = false;
    s->pending = false;
    s->pendingCommand = 0;
}

static void fail_closed(SKAutoState *s)
{
    clear_observations(s);
    s->blocked = true;
}

static bool valid_config_or_block(SKAutoState *s)
{
    if (sk_auto_config_valid(&s->config)) {
        return true;
    }
    fail_closed(s);
    return false;
}

/* Every API event uses the same monotonic, nonnegative seconds clock. */
static bool accept_time(SKAutoState *s, double now)
{
    if (!isfinite(now) || now < 0.0) {
        if (s->pending) {
            fail_closed(s);
        } else {
            clear_observations(s);
        }
        return false;
    }
    if (s->hasTime && now < s->lastNow) {
        if (s->pending) {
            fail_closed(s);
        } else {
            clear_observations(s);
        }
        /* Rebase observations, not the previous command's cooldown. */
        s->lastNow = now;
        return false;
    }
    s->hasTime = true;
    s->lastNow = now;
    return true;
}

static bool pending_expired(const SKAutoState *s, double now)
{
    /* No independent ACK-timeout field exists in the frozen public ABI. */
    return !s->hasCommand || !known_command(s->pendingCommand) ||
           now < s->lastCommand ||
           now - s->lastCommand > s->config.staleAfter;
}

static bool cooldown_done(const SKAutoState *s, double now)
{
    return !s->hasCommand ||
           (now >= s->lastCommand &&
            now - s->lastCommand >= s->config.cooldown);
}

static uint8_t emit_command(SKAutoState *s, uint8_t command, double now)
{
    clear_samples(s);
    s->awayArmed = false;
    s->pending = true;
    s->pendingCommand = command;
    s->hasCommand = true;
    s->lastCommand = now;
    return command;
}

SKAutoConfig sk_auto_defaults(void)
{
    SKAutoConfig c = { -60, -80, 2.0, 4.0, 30.0, 4.0, false, false };
    return c;
}

bool sk_auto_config_valid(const SKAutoConfig *c)
{
    if (c == NULL || c->nearRSSI < -110 || c->nearRSSI > -20 ||
        c->farRSSI < -110 || c->farRSSI > -20) {
        return false;
    }
    return c->nearRSSI - c->farRSSI >= 5 &&
           isfinite(c->nearHold) && c->nearHold >= 1.0 && c->nearHold <= 30.0 &&
           isfinite(c->farHold) && c->farHold >= 1.0 && c->farHold <= 30.0 &&
           isfinite(c->cooldown) && c->cooldown >= 10.0 && c->cooldown <= 300.0 &&
           isfinite(c->staleAfter) && c->staleAfter >= 1.0 && c->staleAfter <= 10.0;
}

void sk_auto_init(SKAutoState *s, const SKAutoConfig *c)
{
    SKAutoConfig chosen;
    bool invalid;
    if (s == NULL) {
        return;
    }
    /* Copy first: c is permitted to alias s->config. */
    invalid = c != NULL && !sk_auto_config_valid(c);
    chosen = c == NULL || invalid ? sk_auto_defaults() : *c;
    memset(s, 0, sizeof(*s));
    s->config = chosen;
    s->blocked = invalid;
}

void sk_auto_reset(SKAutoState *s)
{
    SKAutoConfig c;
    if (s == NULL) {
        return;
    }
    c = s->config;
    memset(s, 0, sizeof(*s));
    s->config = c;
    s->blocked = !sk_auto_config_valid(&c);
}

static uint8_t auto_sample(SKAutoState *s, double now, int rssi, int rawRSSI,
                           bool requireRawDepartureFrames,
                           bool authenticated, bool permitted)
{
    bool near;
    bool far;
    if (s == NULL || !valid_config_or_block(s) || !accept_time(s, now)) {
        return 0;
    }
    if (!authenticated || !permitted) {
        if (s->pending) {
            fail_closed(s);
        } else {
            clear_observations(s);
        }
        return 0;
    }
    if (s->blocked) {
        clear_observations(s);
        return 0;
    }
    if (requireRawDepartureFrames) {
        if (rawRSSI >= SK_AUTO_MIN_RSSI && rawRSSI <= s->config.farRSSI) {
            if (s->rawAwayFrames == 0 || now - s->rawAwaySince > 4.0) {
                s->rawAwaySince = now;
                s->rawAwayFrames = 1;
            } else if (now > s->lastRawFrameAt) {
                if (s->rawAwayFrames < UINT8_MAX) s->rawAwayFrames++;
            }
            s->lastRawFrameAt = now;
        } else {
            s->rawAwayFrames = 0;
            s->rawAwaySince = 0.0;
            s->lastRawFrameAt = 0.0;
        }
    }
    if (s->pending) {
        /* Samples, including valid ones, cannot extend the ACK deadline. */
        if (pending_expired(s, now)) {
            fail_closed(s);
        } else if (rssi < SK_AUTO_MIN_RSSI || rssi > SK_AUTO_MAX_RSSI) {
            clear_samples(s);
        } else {
            s->hasSample = true;
            s->lastSample = now;
        }
        return 0;
    }
    if (rssi < SK_AUTO_MIN_RSSI || rssi > SK_AUTO_MAX_RSSI) {
        clear_samples(s);
        return 0;
    }
    if (s->hasSample && now - s->lastSample > s->config.staleAfter) {
        clear_samples(s);
    }
    s->hasSample = true;
    s->lastSample = now;
    near = rssi >= s->config.nearRSSI;
    far = rssi <= s->config.farRSSI;
    if (near) {
        s->farTiming = false;
        s->farSince = 0.0;
        if (!s->nearTiming) {
            s->nearTiming = true;
            s->nearSince = now;
        }
        if (s->unlockedVisit) {
            /* A fresh post-confirmation near observation is mandatory. */
            s->nearSeen = true;
        }
        if (s->config.unlockEnabled && s->awayArmed && !s->unlockedVisit &&
            now - s->nearSince >= s->config.nearHold && cooldown_done(s, now)) {
            return emit_command(s, SK_UNLOCK, now);
        }
    } else if (far) {
        s->nearTiming = false;
        s->nearSince = 0.0;
        if (!s->farTiming) {
            s->farTiming = true;
            s->farSince = now;
        }
        if (now - s->farSince >= s->config.farHold) {
            if (!s->unlockedVisit) {
                s->awayArmed = true;
            } else if (s->config.lockEnabled && s->nearSeen && cooldown_done(s, now) &&
                       (!requireRawDepartureFrames || s->rawAwayFrames >= 4)) {
                return emit_command(s, SK_LOCK, now);
            }
        }
    } else {
        /* Hysteresis-band readings interrupt both continuous holds. */
        clear_holds(s);
    }
    return 0;
}

uint8_t sk_auto_sample(SKAutoState *s, double now, int rssi,
                       bool authenticated, bool permitted)
{
    return auto_sample(s, now, rssi, rssi, false, authenticated, permitted);
}

uint8_t sk_auto_sample_raw(SKAutoState *s, double now, int filteredRSSI, int rawRSSI,
                           bool authenticated, bool permitted)
{
    return auto_sample(s, now, filteredRSSI, rawRSSI, true, authenticated, permitted);
}

void sk_auto_result(SKAutoState *s, uint8_t command, bool confirmed, double now)
{
    /* Unsolicited/mismatched results must not touch even the event clock. */
    if (s == NULL || !s->pending || !known_command(command) ||
        command != s->pendingCommand) {
        return;
    }
    if (!valid_config_or_block(s) || !accept_time(s, now)) {
        return;
    }
    if (s->blocked || pending_expired(s, now) || !confirmed) {
        fail_closed(s);
        return;
    }
    clear_observations(s);
    s->hasCommand = true;
    s->lastCommand = now; /* Cooldown starts again at confirmed completion. */
    s->unlockedVisit = command == SK_UNLOCK;
}

void sk_auto_manual(SKAutoState *s, uint8_t command, bool confirmed, double now)
{
    if (s == NULL || !valid_config_or_block(s)) {
        return;
    }
    /* Manual intent consumes an in-flight request; late results are ignored. */
    clear_observations(s);
    if (!accept_time(s, now) || !known_command(command) || !confirmed) {
        fail_closed(s);
        return;
    }
    s->hasCommand = true;
    s->lastCommand = now;
    /* A manual command never clears an existing failure latch. */
    s->unlockedVisit = command == SK_UNLOCK && !s->blocked;
}
