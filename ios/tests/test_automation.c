#include "SKAutomation.h"

#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static unsigned long checks;
static unsigned tests;

#define CHECK(expr) do { \
    ++checks; \
    if (!(expr)) { \
        fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #expr); \
        exit(EXIT_FAILURE); \
    } \
} while (0)
#define RUN(test) do { test(); ++tests; } while (0)
#define SAMPLE(s, t, r, expected) \
    CHECK(sk_auto_sample((s), (t), (r), true, true) == (expected))

static SKAutoConfig enabled(void)
{
    SKAutoConfig c = sk_auto_defaults();
    c.unlockEnabled = true;
    c.lockEnabled = true;
    c.cooldown = 10.0;
    return c;
}

static void fresh(SKAutoState *s)
{
    SKAutoConfig c = enabled();
    sk_auto_init(s, &c);
}

static void far_arm(SKAutoState *s, double t)
{
    for (int i = 0; i <= 4; ++i) {
        SAMPLE(s, t + (double)i, -80, 0);
    }
    CHECK(s->awayArmed);
}

static void unlock_pending(SKAutoState *s, double t)
{
    far_arm(s, t);
    SAMPLE(s, t + 5.0, -60, 0);
    SAMPLE(s, t + 6.0, -60, 0);
    SAMPLE(s, t + 7.0, -60, SK_UNLOCK);
    CHECK(s->pending && s->pendingCommand == SK_UNLOCK);
    CHECK(!s->unlockedVisit);
}

static void check_cold(const SKAutoState *s)
{
    CHECK(!s->awayArmed && !s->nearSeen && !s->unlockedVisit);
    CHECK(!s->pending && s->pendingCommand == 0);
    CHECK(!s->hasSample && !s->nearTiming && !s->farTiming);
}

static void test_defaults_and_disabled(void)
{
    SKAutoConfig c = sk_auto_defaults();
    SKAutoState s;
    CHECK(c.nearRSSI == -60 && c.farRSSI == -80);
    CHECK(c.nearHold == 2.0 && c.farHold == 4.0);
    CHECK(c.cooldown == 30.0 && c.staleAfter == 4.0);
    CHECK(!c.unlockEnabled && !c.lockEnabled);
    CHECK(sk_auto_config_valid(&c));
    sk_auto_init(&s, NULL);
    check_cold(&s);
    CHECK(!s.hasTime && !s.hasCommand && !s.blocked);
    for (int i = 0; i < 200; ++i) {
        SAMPLE(&s, (double)i, i % 20 < 10 ? -90 : -50, 0);
    }
    sk_auto_manual(&s, SK_UNLOCK, true, 200.0);
    SAMPLE(&s, 201.0, -50, 0);
    for (int i = 202; i < 260; ++i) {
        SAMPLE(&s, (double)i, -90, 0);
    }
}

static void test_config_thresholds(void)
{
    SKAutoConfig c = enabled();
    const int pairs[][2] = {
        {-105, -110}, {-20, -25}, {-20, -110}, {-60, -80}
    };
    const int bad[][2] = {
        {-111, -110}, {-19, -80}, {-60, -111}, {-20, -19},
        {-80, -80}, {-81, -80}, {-76, -80}, {INT_MIN, INT_MAX},
        {INT_MAX, INT_MIN}, {-110, -110}, {0, -80}
    };
    CHECK(!sk_auto_config_valid(NULL));
    for (size_t i = 0; i < sizeof(pairs) / sizeof(pairs[0]); ++i) {
        c.nearRSSI = pairs[i][0];
        c.farRSSI = pairs[i][1];
        CHECK(sk_auto_config_valid(&c));
    }
    for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); ++i) {
        c.nearRSSI = bad[i][0];
        c.farRSSI = bad[i][1];
        CHECK(!sk_auto_config_valid(&c));
    }
}

static void test_config_times(void)
{
    SKAutoConfig c;
    const double badHold[] = {NAN, INFINITY, -INFINITY, -1.0, 0.0, 0.999, 30.001, DBL_MAX};
    const double badCooldown[] = {NAN, INFINITY, -INFINITY, -1.0, 0.0, 9.999, 300.001, DBL_MAX};
    const double badStale[] = {NAN, INFINITY, -INFINITY, -1.0, 0.0, 0.999, 10.001, DBL_MAX};
    for (size_t i = 0; i < sizeof(badHold) / sizeof(badHold[0]); ++i) {
        c = enabled(); c.nearHold = badHold[i];
        CHECK(!sk_auto_config_valid(&c));
        c = enabled(); c.farHold = badHold[i];
        CHECK(!sk_auto_config_valid(&c));
        c = enabled(); c.cooldown = badCooldown[i];
        CHECK(!sk_auto_config_valid(&c));
        c = enabled(); c.staleAfter = badStale[i];
        CHECK(!sk_auto_config_valid(&c));
    }
    c = enabled();
    c.nearHold = 1.0; c.farHold = 1.0; c.cooldown = 10.0; c.staleAfter = 1.0;
    CHECK(sk_auto_config_valid(&c));
    c.nearHold = 30.0; c.farHold = 30.0; c.cooldown = 300.0; c.staleAfter = 10.0;
    CHECK(sk_auto_config_valid(&c));
}

static void test_invalid_config_init_and_runtime(void)
{
    SKAutoConfig c = enabled();
    SKAutoState s;
    c.farRSSI = c.nearRSSI;
    sk_auto_init(&s, &c);
    CHECK(s.blocked && !s.config.unlockEnabled && !s.config.lockEnabled);
    check_cold(&s);
    SAMPLE(&s, 0.0, -90, 0);
    sk_auto_reset(&s);
    CHECK(!s.blocked && !s.config.unlockEnabled);
    fresh(&s);
    s.config.nearHold = NAN; /* Deliberate misuse: defensive validation. */
    SAMPLE(&s, 0.0, -90, 0);
    CHECK(s.blocked);
    sk_auto_reset(&s);
    CHECK(s.blocked && isnan(s.config.nearHold));
    c = enabled(); sk_auto_init(&s, &c);
    CHECK(!s.blocked);
    unlock_pending(&s, 0.0);
    s.config.farHold = INFINITY;
    sk_auto_result(&s, SK_UNLOCK, true, 7.5);
    CHECK(s.blocked && !s.pending && !s.unlockedVisit);
    fresh(&s);
    s.config.cooldown = -1.0;
    sk_auto_manual(&s, SK_UNLOCK, true, 0.0);
    CHECK(s.blocked && !s.unlockedVisit);
}

static void test_alias_init_reset_and_null(void)
{
    SKAutoState s;
    fresh(&s);
    far_arm(&s, 0.0);
    sk_auto_init(&s, &s.config);
    CHECK(s.config.unlockEnabled && s.config.lockEnabled && s.config.cooldown == 10.0);
    check_cold(&s);
    sk_auto_reset(&s);
    CHECK(s.config.nearRSSI == -60 && s.config.unlockEnabled && !s.blocked);
    sk_auto_init(NULL, NULL);
    sk_auto_reset(NULL);
    CHECK(sk_auto_sample(NULL, NAN, 127, false, false) == 0);
    sk_auto_result(NULL, SK_UNLOCK, true, 0.0);
    sk_auto_manual(NULL, SK_UNLOCK, true, 0.0);
}

static void test_cold_near_and_far_never_command(void)
{
    SKAutoState s;
    fresh(&s);
    for (int i = 0; i < 30; ++i) {
        SAMPLE(&s, (double)i, -40, 0);
    }
    CHECK(!s.awayArmed && !s.unlockedVisit);
    for (int i = 30; i < 60; ++i) {
        SAMPLE(&s, (double)i, -90, 0);
    }
    CHECK(s.awayArmed && !s.unlockedVisit && !s.nearSeen);
}

static void test_exact_holds_and_duplicate_time(void)
{
    SKAutoState s;
    fresh(&s);
    SAMPLE(&s, 0.0, -80, 0);
    SAMPLE(&s, 3.999, -80, 0);
    CHECK(!s.awayArmed);
    SAMPLE(&s, 4.0, -80, 0);
    CHECK(s.awayArmed);
    SAMPLE(&s, 5.0, -60, 0);
    for (int i = 0; i < 20; ++i) {
        SAMPLE(&s, 5.0, -60, 0);
    }
    SAMPLE(&s, 6.999, -60, 0);
    SAMPLE(&s, 7.0, -60, SK_UNLOCK);
    CHECK(s.lastCommand == 7.0 && s.pending && !s.awayArmed);
}

static void test_hysteresis_band_resets_holds(void)
{
    SKAutoState s;
    fresh(&s);
    for (int i = 0; i <= 3; ++i) SAMPLE(&s, (double)i, -80, 0);
    SAMPLE(&s, 3.5, -79, 0);
    CHECK(!s.farTiming && !s.nearTiming);
    for (int i = 4; i <= 7; ++i) SAMPLE(&s, (double)i, -80, 0);
    CHECK(!s.awayArmed);
    SAMPLE(&s, 8.0, -80, 0);
    CHECK(s.awayArmed);
    SAMPLE(&s, 9.0, -60, 0);
    SAMPLE(&s, 10.0, -61, 0);
    CHECK(s.awayArmed && !s.nearTiming);
    SAMPLE(&s, 11.0, -60, 0);
    SAMPLE(&s, 12.999, -60, 0);
    SAMPLE(&s, 13.0, -60, SK_UNLOCK);
}

static void test_opposite_zone_resets_hold(void)
{
    SKAutoState s;
    fresh(&s);
    SAMPLE(&s, 0.0, -90, 0);
    SAMPLE(&s, 2.0, -90, 0);
    SAMPLE(&s, 3.0, -50, 0);
    CHECK(!s.farTiming && s.nearTiming);
    for (int i = 4; i <= 8; ++i) SAMPLE(&s, (double)i, -90, 0);
    CHECK(s.awayArmed);
    SAMPLE(&s, 9.0, -50, 0);
    SAMPLE(&s, 10.0, -90, 0);
    CHECK(!s.nearTiming && s.farTiming);
    SAMPLE(&s, 11.0, -50, 0);
    SAMPLE(&s, 12.0, -50, 0);
    SAMPLE(&s, 13.0, -50, SK_UNLOCK);
}

static void test_invalid_rssi_breaks_near_hold(void)
{
    const int invalid[] = {-128, -127, -126, -111, 0, 127, 1, 128, INT_MIN, INT_MAX};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
        SKAutoState s;
        fresh(&s); far_arm(&s, 0.0);
        SAMPLE(&s, 5.0, -50, 0);
        SAMPLE(&s, 6.0, invalid[i], 0);
        CHECK(!s.hasSample && !s.nearTiming && !s.farTiming && s.awayArmed);
        SAMPLE(&s, 7.0, -50, 0);
        SAMPLE(&s, 8.999, -50, 0);
        SAMPLE(&s, 9.0, -50, SK_UNLOCK);
    }
}

static void test_invalid_rssi_breaks_far_hold_and_bounds(void)
{
    SKAutoState s;
    fresh(&s);
    SAMPLE(&s, 0.0, -110, 0);
    SAMPLE(&s, 3.0, -110, 0);
    SAMPLE(&s, 3.5, 127, 0);
    SAMPLE(&s, 4.0, -110, 0);
    SAMPLE(&s, 7.999, -110, 0);
    CHECK(!s.awayArmed);
    SAMPLE(&s, 8.0, -110, 0);
    CHECK(s.awayArmed);
    SAMPLE(&s, 9.0, -1, 0);
    SAMPLE(&s, 11.0, -1, SK_UNLOCK);
}

static void test_stale_gap_resets_dwell(void)
{
    SKAutoState s;
    fresh(&s);
    SAMPLE(&s, 0.0, -90, 0);
    SAMPLE(&s, 3.0, -90, 0);
    SAMPLE(&s, 8.0, -90, 0);
    CHECK(!s.awayArmed && s.farSince == 8.0);
    SAMPLE(&s, 12.0, -90, 0); /* Gap == staleAfter remains fresh. */
    CHECK(s.awayArmed);
    SAMPLE(&s, 13.0, -50, 0);
    SAMPLE(&s, 18.0, -50, 0);
    CHECK(s.nearSince == 18.0 && s.awayArmed);
    SAMPLE(&s, 20.0, -50, SK_UNLOCK);
}

static void test_exact_stale_gap_allows_hold(void)
{
    SKAutoState s;
    fresh(&s);
    SAMPLE(&s, 0.0, -90, 0);
    SAMPLE(&s, 4.0, -90, 0);
    SAMPLE(&s, 5.0, -50, 0);
    SAMPLE(&s, 9.0, -50, SK_UNLOCK);
}

static void test_pending_never_repeats_and_expires(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    for (int i = 8; i <= 11; ++i) {
        SAMPLE(&s, (double)i, i % 2 == 0 ? -50 : -90, 0);
        CHECK(s.pending && !s.blocked);
    }
    SAMPLE(&s, 11.001, -50, 0);
    CHECK(s.blocked);
    check_cold(&s);
    sk_auto_result(&s, SK_UNLOCK, true, 11.1);
    CHECK(s.blocked && !s.unlockedVisit);
}

static void test_pending_invalid_rssi_does_not_cancel(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    SAMPLE(&s, 8.0, 127, 0);
    CHECK(s.pending && s.pendingCommand == SK_UNLOCK && !s.hasSample);
    SAMPLE(&s, 9.0, -50, 0);
    CHECK(s.pending && !s.nearTiming && !s.farTiming);
    sk_auto_result(&s, SK_UNLOCK, true, 9.5);
    CHECK(!s.pending && s.unlockedVisit && !s.nearSeen && !s.blocked);
}

static void test_ack_deadline_boundaries(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_result(&s, SK_UNLOCK, true, 11.0);
    CHECK(!s.blocked && s.unlockedVisit && s.lastCommand == 11.0);
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_result(&s, SK_UNLOCK, true, 11.001);
    CHECK(s.blocked && !s.pending && !s.unlockedVisit);
    fresh(&s); unlock_pending(&s, 0.0);
    for (int i = 8; i <= 11; ++i) SAMPLE(&s, (double)i, -50, 0);
    sk_auto_result(&s, SK_UNLOCK, true, 11.001);
    CHECK(s.blocked && !s.unlockedVisit);
}

static void test_wrong_or_unsolicited_result_is_exact_noop(void)
{
    SKAutoState s;
    unsigned char before[sizeof(s)];
    fresh(&s);
    memcpy(before, &s, sizeof(s));
    sk_auto_result(&s, SK_UNLOCK, true, NAN);
    CHECK(memcmp(before, &s, sizeof(s)) == 0);
    unlock_pending(&s, 0.0);
    memcpy(before, &s, sizeof(s));
    sk_auto_result(&s, SK_LOCK, true, 1000.0);
    CHECK(memcmp(before, &s, sizeof(s)) == 0);
    sk_auto_result(&s, 0, false, INFINITY);
    CHECK(memcmp(before, &s, sizeof(s)) == 0);
    sk_auto_result(&s, 0xff, true, -1.0);
    CHECK(memcmp(before, &s, sizeof(s)) == 0);
    sk_auto_result(&s, SK_UNLOCK, true, 7.5);
    CHECK(s.unlockedVisit && !s.blocked);
    memcpy(before, &s, sizeof(s));
    sk_auto_result(&s, SK_UNLOCK, false, 1000.0);
    CHECK(memcmp(before, &s, sizeof(s)) == 0);
}

static void test_failure_latch_survives_all_ordinary_resets(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_result(&s, SK_UNLOCK, false, 7.5);
    CHECK(s.blocked);
    SAMPLE(&s, 100.0, -90, 0);
    SAMPLE(&s, 101.0, 127, 0);
    CHECK(sk_auto_sample(&s, 102.0, -90, false, true) == 0);
    CHECK(sk_auto_sample(&s, 103.0, -90, true, false) == 0);
    SAMPLE(&s, NAN, -90, 0);
    SAMPLE(&s, 50.0, -90, 0);
    CHECK(s.blocked);
    sk_auto_manual(&s, SK_UNLOCK, true, 104.0);
    CHECK(s.blocked && !s.unlockedVisit);
    for (int i = 105; i < 160; ++i) {
        SAMPLE(&s, (double)i, i % 20 < 10 ? -90 : -50, 0);
        CHECK(s.blocked);
    }
    sk_auto_reset(&s);
    CHECK(!s.blocked);
    unlock_pending(&s, 200.0);
}

static void test_pending_timeout_latch_survives_stale(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    SAMPLE(&s, 100.0, 127, 0);
    CHECK(s.blocked && !s.pending);
    for (int i = 101; i <= 160; ++i) {
        SAMPLE(&s, (double)i, i % 20 < 10 ? -90 : -50, 0);
        CHECK(s.blocked);
    }
}

static void test_auth_or_permission_loss_clears_pending(void)
{
    for (int flag = 0; flag < 2; ++flag) {
        SKAutoState s;
        fresh(&s); unlock_pending(&s, 0.0);
        CHECK(sk_auto_sample(&s, 7.5, -90, flag != 0, flag == 0) == 0);
        CHECK(s.blocked);
        check_cold(&s);
        sk_auto_result(&s, SK_UNLOCK, true, 7.75);
        CHECK(s.blocked && !s.unlockedVisit);
    }
}

static void test_auth_or_permission_loss_erases_visit_and_arm(void)
{
    for (int flag = 0; flag < 2; ++flag) {
        SKAutoState s;
        fresh(&s); far_arm(&s, 0.0);
        CHECK(sk_auto_sample(&s, 5.0, -50, flag != 0, flag == 0) == 0);
        check_cold(&s);
        CHECK(!s.blocked);
        for (int i = 6; i <= 10; ++i) SAMPLE(&s, (double)i, -50, 0);
        sk_auto_manual(&s, SK_UNLOCK, true, 11.0);
        SAMPLE(&s, 12.0, -50, 0);
        CHECK(s.unlockedVisit && s.nearSeen);
        CHECK(sk_auto_sample(&s, 13.0, -90, flag != 0, flag == 0) == 0);
        check_cold(&s);
        for (int i = 14; i <= 30; ++i) SAMPLE(&s, (double)i, -90, 0);
        CHECK(s.awayArmed && !s.unlockedVisit);
        SAMPLE(&s, 31.0, -50, 0);
        SAMPLE(&s, 33.0, -50, SK_UNLOCK);
    }
}

static void test_unauthenticated_far_never_arms(void)
{
    SKAutoState s;
    fresh(&s);
    for (int i = 0; i <= 20; ++i) {
        CHECK(sk_auto_sample(&s, (double)i, -90, false, true) == 0);
    }
    for (int i = 21; i <= 30; ++i) SAMPLE(&s, (double)i, -50, 0);
    CHECK(!s.awayArmed && !s.unlockedVisit);
    for (int i = 31; i <= 50; ++i) {
        CHECK(sk_auto_sample(&s, (double)i, -90, true, false) == 0);
    }
    for (int i = 51; i <= 60; ++i) SAMPLE(&s, (double)i, -50, 0);
    CHECK(!s.awayArmed);
}

static void test_invalid_sample_time_resets_epoch(void)
{
    const double invalid[] = {NAN, INFINITY, -INFINITY, -1.0, -DBL_MAX};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
        SKAutoState s;
        fresh(&s); far_arm(&s, 0.0);
        SAMPLE(&s, 5.0, -50, 0);
        SAMPLE(&s, invalid[i], -50, 0);
        check_cold(&s);
        CHECK(!s.blocked && s.lastNow == 5.0);
        for (int t = 6; t <= 10; ++t) SAMPLE(&s, (double)t, -50, 0);
    }
}

static void test_invalid_pending_time_blocks(void)
{
    const double invalid[] = {NAN, INFINITY, -INFINITY, -1.0, 6.999};
    for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
        SKAutoState s;
        fresh(&s); unlock_pending(&s, 0.0);
        SAMPLE(&s, invalid[i], -50, 0);
        CHECK(s.blocked); check_cold(&s);
        fresh(&s); unlock_pending(&s, 0.0);
        sk_auto_result(&s, SK_UNLOCK, true, invalid[i]);
        CHECK(s.blocked); check_cold(&s);
        fresh(&s); unlock_pending(&s, 0.0);
        sk_auto_manual(&s, SK_UNLOCK, true, invalid[i]);
        CHECK(s.blocked); check_cold(&s);
    }
}

static void test_backward_clock_resets_without_command(void)
{
    SKAutoState s;
    fresh(&s); far_arm(&s, 10.0);
    SAMPLE(&s, 15.0, -50, 0);
    SAMPLE(&s, 14.5, -50, 0);
    check_cold(&s);
    CHECK(!s.blocked && s.lastNow == 14.5);
    SAMPLE(&s, 16.0, -50, 0);
    SAMPLE(&s, 18.0, -50, 0);
    far_arm(&s, 20.0);
    SAMPLE(&s, 25.0, -50, 0);
    SAMPLE(&s, 27.0, -50, SK_UNLOCK);
}

static void test_backward_clock_preserves_cooldown(void)
{
    SKAutoState s;
    fresh(&s);
    sk_auto_manual(&s, SK_UNLOCK, true, 100.0);
    SAMPLE(&s, 99.0, -50, 0);
    CHECK(!s.unlockedVisit && s.hasCommand && s.lastCommand == 100.0);
    far_arm(&s, 100.0);
    for (int i = 105; i <= 109; ++i) SAMPLE(&s, (double)i, -50, 0);
    SAMPLE(&s, 110.0, -50, SK_UNLOCK);
}

static void test_large_finite_time_and_signed_zero(void)
{
    SKAutoState s;
    fresh(&s);
    SAMPLE(&s, -0.0, -90, 0);
    CHECK(s.hasTime && s.hasSample && !s.blocked);
    SAMPLE(&s, 1e300, -90, 0);
    SAMPLE(&s, DBL_MAX, -90, 0);
    SAMPLE(&s, DBL_MAX, -90, 0);
    CHECK(!s.awayArmed && !s.blocked && isfinite(s.lastNow));
    SAMPLE(&s, 0.0, -90, 0);
    check_cold(&s);
}

static void test_manual_unlock_requires_post_confirmation_near(void)
{
    SKAutoState s;
    fresh(&s);
    sk_auto_manual(&s, SK_UNLOCK, true, 0.0);
    CHECK(s.unlockedVisit && !s.nearSeen && !s.awayArmed);
    for (int i = 1; i <= 20; ++i) SAMPLE(&s, (double)i, -90, 0);
    CHECK(!s.nearSeen && s.unlockedVisit && !s.awayArmed);
    SAMPLE(&s, 21.0, -50, 0);
    CHECK(s.nearSeen);
    for (int i = 22; i <= 25; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 26.0, -90, SK_LOCK);
    CHECK(s.pendingCommand == SK_LOCK && s.unlockedVisit);
}

static void test_manual_lock_clears_visit_and_arm(void)
{
    SKAutoState s;
    fresh(&s); far_arm(&s, 0.0);
    sk_auto_manual(&s, SK_LOCK, true, 5.0);
    check_cold(&s);
    CHECK(!s.blocked && s.hasCommand && s.lastCommand == 5.0);
    for (int i = 6; i <= 20; ++i) SAMPLE(&s, (double)i, -50, 0);
    far_arm(&s, 21.0);
    SAMPLE(&s, 26.0, -50, 0);
    SAMPLE(&s, 28.0, -50, SK_UNLOCK);
}

static void test_manual_failed_or_unknown_blocks(void)
{
    SKAutoState s;
    const uint8_t commands[] = {SK_UNLOCK, SK_LOCK, 0, 0xff};
    for (size_t i = 0; i < sizeof(commands) / sizeof(commands[0]); ++i) {
        fresh(&s);
        sk_auto_manual(&s, commands[i], false, 0.0);
        CHECK(s.blocked); check_cold(&s);
    }
    fresh(&s); sk_auto_manual(&s, 0xff, true, 0.0);
    CHECK(s.blocked); check_cold(&s);
    fresh(&s); sk_auto_manual(&s, SK_UNLOCK, true, NAN);
    CHECK(s.blocked); check_cold(&s);
}

static void test_manual_unlock_consumes_pending(void)
{
    SKAutoState s;
    unsigned char before[sizeof(s)];
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_manual(&s, SK_UNLOCK, true, 7.5);
    CHECK(s.unlockedVisit && !s.pending && !s.nearSeen && !s.nearTiming && !s.farTiming);
    memcpy(before, &s, sizeof(s));
    sk_auto_result(&s, SK_UNLOCK, true, 7.75);
    CHECK(memcmp(before, &s, sizeof(s)) == 0);
    SAMPLE(&s, 8.0, -50, 0);
    for (int i = 9; i <= 17; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 17.5, -90, SK_LOCK);
}

static void test_manual_lock_consumes_pending(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_manual(&s, SK_LOCK, true, 7.5);
    check_cold(&s);
    sk_auto_result(&s, SK_UNLOCK, true, 7.75);
    CHECK(!s.unlockedVisit);
    far_arm(&s, 8.0);
    for (int i = 13; i <= 17; ++i) SAMPLE(&s, (double)i, -50, 0);
    SAMPLE(&s, 17.5, -50, SK_UNLOCK);
}

static void test_manual_failure_consumes_pending(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_manual(&s, SK_UNLOCK, false, 7.5);
    CHECK(s.blocked); check_cold(&s);
    sk_auto_result(&s, SK_UNLOCK, true, 7.75);
    CHECK(s.blocked && !s.unlockedVisit);
}

static void test_complete_auto_visit_and_second_visit(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_result(&s, SK_UNLOCK, true, 7.25);
    CHECK(s.unlockedVisit && !s.nearSeen && !s.awayArmed && !s.pending);
    for (int i = 8; i <= 20; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 21.0, -50, 0);
    CHECK(s.nearSeen);
    for (int i = 22; i <= 25; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 26.0, -90, SK_LOCK);
    sk_auto_result(&s, SK_LOCK, true, 26.25);
    CHECK(!s.unlockedVisit && !s.nearSeen && !s.awayArmed && !s.pending);
    for (int i = 27; i <= 30; ++i) SAMPLE(&s, (double)i, -50, 0);
    far_arm(&s, 31.0);
    SAMPLE(&s, 36.0, -50, 0);
    SAMPLE(&s, 37.0, -50, 0);
    SAMPLE(&s, 38.0, -50, SK_UNLOCK);
}

static void test_cooldown_is_from_confirmation_inclusive(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_result(&s, SK_UNLOCK, true, 11.0);
    SAMPLE(&s, 11.5, -50, 0);
    for (int i = 12; i <= 20; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 20.999, -90, 0);
    SAMPLE(&s, 21.0, -90, SK_LOCK);
}

static void test_failed_lock_blocks_not_retry(void)
{
    SKAutoState s;
    fresh(&s);
    sk_auto_manual(&s, SK_UNLOCK, true, 0.0);
    SAMPLE(&s, 1.0, -50, 0);
    for (int i = 2; i < 10; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 10.0, -90, SK_LOCK);
    sk_auto_result(&s, SK_UNLOCK, true, 10.25); /* Wrong command is ignored. */
    CHECK(s.pending && s.pendingCommand == SK_LOCK);
    sk_auto_result(&s, SK_LOCK, false, 10.5);
    CHECK(s.blocked); check_cold(&s);
    for (int i = 11; i < 50; ++i) SAMPLE(&s, (double)i, -90, 0);
    CHECK(s.blocked);
}

static void test_unknown_lock_timeout_blocks(void)
{
    SKAutoState s;
    fresh(&s);
    sk_auto_manual(&s, SK_UNLOCK, true, 0.0);
    SAMPLE(&s, 1.0, -50, 0);
    for (int i = 2; i < 10; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 10.0, -90, SK_LOCK);
    SAMPLE(&s, 14.001, -90, 0);
    CHECK(s.blocked); check_cold(&s);
    sk_auto_result(&s, SK_LOCK, true, 15.0);
    CHECK(s.blocked);
}

static void test_one_unlock_per_visit_with_lock_disabled(void)
{
    SKAutoConfig c = enabled();
    SKAutoState s;
    c.lockEnabled = false;
    sk_auto_init(&s, &c);
    unlock_pending(&s, 0.0);
    sk_auto_result(&s, SK_UNLOCK, true, 7.25);
    SAMPLE(&s, 8.0, -50, 0);
    for (int i = 9; i <= 100; ++i) SAMPLE(&s, (double)i, -90, 0);
    for (int i = 101; i <= 120; ++i) SAMPLE(&s, (double)i, -50, 0);
    CHECK(s.unlockedVisit && !s.awayArmed && !s.pending);
}

static void test_lock_only_requires_manual_visit(void)
{
    SKAutoConfig c = enabled();
    SKAutoState s;
    c.unlockEnabled = false;
    sk_auto_init(&s, &c);
    far_arm(&s, 0.0);
    for (int i = 5; i <= 10; ++i) SAMPLE(&s, (double)i, -50, 0);
    sk_auto_manual(&s, SK_UNLOCK, true, 11.0);
    SAMPLE(&s, 12.0, -50, 0);
    for (int i = 13; i <= 20; ++i) SAMPLE(&s, (double)i, -90, 0);
    SAMPLE(&s, 21.0, -90, SK_LOCK);
}

static void test_reset_cancels_pending_and_requires_new_far(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    sk_auto_reset(&s);
    check_cold(&s);
    CHECK(!s.hasTime && !s.hasCommand && !s.blocked && s.config.unlockEnabled);
    sk_auto_result(&s, SK_UNLOCK, true, 8.0);
    CHECK(!s.unlockedVisit && !s.hasTime);
    for (int i = 8; i <= 20; ++i) SAMPLE(&s, (double)i, -50, 0);
    unlock_pending(&s, 21.0);
}

static void test_minimum_and_maximum_holds(void)
{
    SKAutoConfig c = enabled();
    SKAutoState s;
    c.nearHold = 1.0; c.farHold = 1.0; c.staleAfter = 1.0;
    sk_auto_init(&s, &c);
    SAMPLE(&s, 0.0, -90, 0);
    SAMPLE(&s, 1.0, -90, 0);
    CHECK(s.awayArmed);
    SAMPLE(&s, 2.0, -50, 0);
    SAMPLE(&s, 3.0, -50, SK_UNLOCK);
    c.nearHold = 30.0; c.farHold = 30.0;
    sk_auto_init(&s, &c);
    for (int i = 0; i <= 29; ++i) SAMPLE(&s, (double)i, -90, 0);
    CHECK(!s.awayArmed);
    SAMPLE(&s, 30.0, -90, 0);
    CHECK(s.awayArmed);
    for (int i = 31; i <= 60; ++i) SAMPLE(&s, (double)i, -50, 0);
    SAMPLE(&s, 61.0, -50, SK_UNLOCK);
}

static void test_stale_or_invalid_dwell_preserves_visit_not_lock(void)
{
    SKAutoState s;
    fresh(&s);
    sk_auto_manual(&s, SK_UNLOCK, true, 0.0);
    SAMPLE(&s, 1.0, -50, 0);
    SAMPLE(&s, 2.0, -90, 0);
    SAMPLE(&s, 5.0, -90, 0);
    SAMPLE(&s, 6.0, 127, 0);
    CHECK(s.unlockedVisit && s.nearSeen && !s.farTiming);
    SAMPLE(&s, 7.0, -90, 0);
    SAMPLE(&s, 12.0, -90, 0); /* The silent gap itself cannot lock. */
    CHECK(s.farSince == 12.0 && s.unlockedVisit && s.nearSeen);
    SAMPLE(&s, 15.999, -90, 0);
    SAMPLE(&s, 16.0, -90, SK_LOCK);
}

static void test_result_clock_must_follow_all_samples(void)
{
    SKAutoState s;
    fresh(&s); unlock_pending(&s, 0.0);
    SAMPLE(&s, 8.0, -50, 0);
    sk_auto_result(&s, SK_UNLOCK, true, 7.5);
    CHECK(s.blocked && !s.unlockedVisit && !s.pending);
}

static uint32_t random_word(uint32_t *seed)
{
    uint32_t x = *seed;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    *seed = x;
    return x;
}

static void test_deterministic_event_trace_invariants(void)
{
    SKAutoState s;
    uint32_t seed = UINT32_C(0x16d00d21);
    double t = 0.0;
    fresh(&s);
    for (unsigned i = 0; i < 25000U; ++i) {
        uint32_t r = random_word(&seed);
        unsigned event = r % 100U;
        SKAutoState before = s;
        t += 0.25;
        if (event < 2U) {
            sk_auto_reset(&s);
        } else if (event < 7U) {
            uint8_t command = (r & 256U) != 0U ? SK_UNLOCK : SK_LOCK;
            sk_auto_manual(&s, command, (r & 512U) != 0U, t);
        } else if (event < 14U) {
            uint8_t command = (r & 256U) != 0U ? s.pendingCommand : SK_LOCK;
            sk_auto_result(&s, command, (r & 512U) != 0U, t);
        } else {
            int zone = (int)((i / 40U) % 3U);
            int rssi = zone == 0 ? -50 : (zone == 1 ? -90 : -70);
            bool auth = (r & 0x3f00U) != 0U;
            bool permit = (r & 0x7e00U) != 0U;
            double now = t;
            uint8_t action;
            if ((r & 0x7f0000U) == 0U) rssi = 127;
            if ((r & 0x1ff00000U) == 0U) now = NAN;
            if ((r & 0x1ff00000U) == 0x100000U) now = t - 10.0;
            action = sk_auto_sample(&s, now, rssi, auth, permit);
            CHECK(action == 0 || action == SK_UNLOCK || action == SK_LOCK);
            if (before.pending || before.blocked) CHECK(action == 0);
            if (action != 0) {
                CHECK(s.pending && s.pendingCommand == action && !s.blocked);
                CHECK(auth && permit && isfinite(now) && now >= 0.0);
                CHECK(rssi >= -110 && rssi <= -1 && s.lastCommand == now);
                if (action == SK_UNLOCK) CHECK(before.awayArmed && !before.unlockedVisit);
                if (action == SK_LOCK) CHECK(before.unlockedVisit && before.nearSeen);
            }
        }
        if (event >= 2U && before.blocked) CHECK(s.blocked);
        CHECK(!(s.nearTiming && s.farTiming));
        CHECK(!s.nearSeen || s.unlockedVisit);
        CHECK(!s.awayArmed || !s.unlockedVisit);
        CHECK(s.hasSample || (!s.nearTiming && !s.farTiming));
        CHECK(isfinite(s.lastNow) && isfinite(s.lastCommand));
        CHECK(isfinite(s.nearSince) && isfinite(s.farSince) && isfinite(s.lastSample));
        if (s.pending) {
            CHECK(s.hasCommand && !s.blocked);
            CHECK(s.pendingCommand == SK_UNLOCK || s.pendingCommand == SK_LOCK);
            CHECK(!s.nearTiming && !s.farTiming);
        } else {
            CHECK(s.pendingCommand == 0);
        }
        if (s.blocked) {
            CHECK(!s.pending && !s.unlockedVisit && !s.nearSeen && !s.awayArmed);
        }
    }
}

static void test_android_raw_departure_four_frame_gate(void)
{
    SKAutoState s;
    SKAutoConfig c = enabled();
    c.farHold = 2.0;
    c.cooldown = 10.0;
    sk_auto_init(&s, &c);
    s.unlockedVisit = true;
    s.nearSeen = true;
    s.hasCommand = false;
    s.lastCommand = 0.0;
    CHECK(sk_auto_sample_raw(&s, 1.0, -60, -60, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 2.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 3.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 3.0, -80, -80, true, true) == 0);
    CHECK(s.rawAwayFrames == 2);
    CHECK(sk_auto_sample_raw(&s, 4.0, -80, -80, true, true) == 0);
    CHECK(s.rawAwayFrames == 3);
    CHECK(sk_auto_sample_raw(&s, 5.0, -80, -80, true, true) == SK_LOCK);
    sk_auto_init(&s, &c);
    s.unlockedVisit = true;
    s.nearSeen = true;
    s.hasCommand = true;
    s.lastCommand = 0.0;
    CHECK(sk_auto_sample_raw(&s, 1.0, -60, -60, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 2.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 3.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 4.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 6.001, -80, -80, true, true) == 0);
    CHECK(s.rawAwayFrames == 1 && !s.pending);
    CHECK(sk_auto_sample_raw(&s, 7.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 8.0, -80, -80, true, true) == 0);
    CHECK(sk_auto_sample_raw(&s, 9.0, -80, -80, true, true) == 0);
    CHECK(!s.pending && s.rawAwayFrames == 4);
    CHECK(sk_auto_sample_raw(&s, 10.0, -80, -80, true, true) == SK_LOCK);
    CHECK(s.pending && s.pendingCommand == SK_LOCK);
}

static void test_motion_power_policy(void)
{
    SKMotionPowerState state;
    sk_motion_power_init(&state);
    CHECK(sk_motion_power_update(&state, 0.0, true, true, false) == SKMotionPowerNormal);
    CHECK(sk_motion_power_update(&state, 119.999, true, true, false) == SKMotionPowerNormal);
    CHECK(sk_motion_power_update(&state, 120.0, true, true, false) == SKMotionPowerLowRate);
    CHECK(sk_motion_power_update(&state, 599.999, true, true, false) == SKMotionPowerLowRate);
    CHECK(sk_motion_power_update(&state, 600.0, true, true, false) == SKMotionPowerPaused);
    CHECK(sk_motion_power_update(&state, 900.0, true, true, true) == SKMotionPowerLowRate);
    CHECK(sk_motion_power_update(&state, 901.0, true, false, false) == SKMotionPowerNormal);
    CHECK(sk_motion_power_update(&state, 902.0, true, true, false) == SKMotionPowerNormal);
    CHECK(sk_motion_power_update(&state, 903.0, false, true, false) == SKMotionPowerNormal);
    CHECK(!state.stationary && state.stationarySince == 0.0);
    CHECK(sk_motion_power_update(&state, 904.0, true, true, false) == SKMotionPowerNormal);
    CHECK(sk_motion_power_update(&state, 1024.0, true, true, false) == SKMotionPowerLowRate);
    CHECK(sk_motion_power_update(&state, 1023.0, true, true, false) == SKMotionPowerNormal);
    CHECK(!state.stationary && !state.hasTime);
}

static void test_rssi_filter(void)
{
    SKRSSIFilter filter;
    int value = 0;
    CHECK(sk_rssi_filter_default_alpha() == 0.2);
    CHECK(sk_rssi_filter_init(&filter, sk_rssi_filter_default_alpha()));
    CHECK(sk_rssi_filter_sample(&filter, -50, &value) && value == -50);
    CHECK(sk_rssi_filter_sample(&filter, -100, &value) && value == -60);
    CHECK(sk_rssi_filter_sample(&filter, -100, &value) && value == -68);
    CHECK(!sk_rssi_filter_sample(&filter, 127, &value) && !filter.initialized);
    CHECK(sk_rssi_filter_sample(&filter, -80, &value) && value == -80);
    CHECK(sk_rssi_filter_init(&filter, 0.5));
    CHECK(sk_rssi_filter_sample(&filter, -50, &value) && value == -50);
    CHECK(sk_rssi_filter_sample(&filter, -100, &value) && value == -75);
    CHECK(sk_rssi_filter_init(&filter, 1.0));
    CHECK(sk_rssi_filter_sample(&filter, -100, &value) && value == -100);
    CHECK(!sk_rssi_filter_init(&filter, NAN) && filter.alpha == 0.2 && !filter.initialized);
    CHECK(!sk_rssi_filter_init(&filter, 0.0) && filter.alpha == 0.2);
    CHECK(!sk_rssi_filter_sample(&filter, -111, &value) && !filter.initialized);
    CHECK(sk_rssi_filter_init(&filter, 0.2));
    CHECK(sk_rssi_filter_sample(&filter, -60, &value) && filter.initialized);
    filter.alpha = NAN;
    CHECK(!sk_rssi_filter_sample(&filter, -50, &value) && !filter.initialized);
}

int main(void)
{
    RUN(test_rssi_filter);
    RUN(test_android_raw_departure_four_frame_gate);
    RUN(test_motion_power_policy);
    RUN(test_defaults_and_disabled);
    RUN(test_config_thresholds);
    RUN(test_config_times);
    RUN(test_invalid_config_init_and_runtime);
    RUN(test_alias_init_reset_and_null);
    RUN(test_cold_near_and_far_never_command);
    RUN(test_exact_holds_and_duplicate_time);
    RUN(test_hysteresis_band_resets_holds);
    RUN(test_opposite_zone_resets_hold);
    RUN(test_invalid_rssi_breaks_near_hold);
    RUN(test_invalid_rssi_breaks_far_hold_and_bounds);
    RUN(test_stale_gap_resets_dwell);
    RUN(test_exact_stale_gap_allows_hold);
    RUN(test_pending_never_repeats_and_expires);
    RUN(test_pending_invalid_rssi_does_not_cancel);
    RUN(test_ack_deadline_boundaries);
    RUN(test_wrong_or_unsolicited_result_is_exact_noop);
    RUN(test_failure_latch_survives_all_ordinary_resets);
    RUN(test_pending_timeout_latch_survives_stale);
    RUN(test_auth_or_permission_loss_clears_pending);
    RUN(test_auth_or_permission_loss_erases_visit_and_arm);
    RUN(test_unauthenticated_far_never_arms);
    RUN(test_invalid_sample_time_resets_epoch);
    RUN(test_invalid_pending_time_blocks);
    RUN(test_backward_clock_resets_without_command);
    RUN(test_backward_clock_preserves_cooldown);
    RUN(test_large_finite_time_and_signed_zero);
    RUN(test_manual_unlock_requires_post_confirmation_near);
    RUN(test_manual_lock_clears_visit_and_arm);
    RUN(test_manual_failed_or_unknown_blocks);
    RUN(test_manual_unlock_consumes_pending);
    RUN(test_manual_lock_consumes_pending);
    RUN(test_manual_failure_consumes_pending);
    RUN(test_complete_auto_visit_and_second_visit);
    RUN(test_cooldown_is_from_confirmation_inclusive);
    RUN(test_failed_lock_blocks_not_retry);
    RUN(test_unknown_lock_timeout_blocks);
    RUN(test_one_unlock_per_visit_with_lock_disabled);
    RUN(test_lock_only_requires_manual_visit);
    RUN(test_reset_cancels_pending_and_requires_new_far);
    RUN(test_minimum_and_maximum_holds);
    RUN(test_stale_or_invalid_dwell_preserves_visit_not_lock);
    RUN(test_result_clock_must_follow_all_samples);
    RUN(test_deterministic_event_trace_invariants);
    printf("PASS: %u tests, %lu checks; 25000 deterministic mixed events\n", tests, checks);
    return EXIT_SUCCESS;
}
