#ifndef SK_AUTOMATION_H
#define SK_AUTOMATION_H
#include <stdbool.h>
#include <stdint.h>
#include "SKProtocol.h"
typedef struct { int nearRSSI,farRSSI; double nearHold,farHold,cooldown,staleAfter; bool unlockEnabled,lockEnabled; } SKAutoConfig;
/* Public fields only for logging/tests; caller must use functions to mutate. */
typedef struct { SKAutoConfig config; double lastNow,lastSample,nearSince,farSince,lastCommand; bool hasTime,hasSample,nearTiming,farTiming,hasCommand,awayArmed,nearSeen,unlockedVisit,pending,blocked; uint8_t pendingCommand; } SKAutoState;
SKAutoConfig sk_auto_defaults(void);
bool sk_auto_config_valid(const SKAutoConfig *c);
void sk_auto_init(SKAutoState *s,const SKAutoConfig *c);
/* Reset observations and pending state but preserve config. Cold start never unlocks. */
void sk_auto_reset(SKAutoState *s);
/* Zero=no action. Conditions must include fresh authenticated session+explicit user arming. */
uint8_t sk_auto_sample(SKAutoState *s,double now,int rssi,bool authenticated,bool permitted);
void sk_auto_result(SKAutoState *s,uint8_t command,bool confirmed,double now);
/* A manual command cancels observation; only confirmed manual unlock may establish a visit. */
void sk_auto_manual(SKAutoState *s,uint8_t command,bool confirmed,double now);
#endif
