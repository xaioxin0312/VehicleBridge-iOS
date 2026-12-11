#ifndef SK_COORDINATOR_POLICY_H
#define SK_COORDINATOR_POLICY_H
#include "SKAutomation.h"
/* A reduction always wins over BLE busy. Conservative UI disarms BOTH controls,
 * revokes proof and advances epoch; no already-sent command can be recalled. */
static inline bool sk_policy_reduces(bool oldUnlock,bool oldLock,bool unlock,bool lock) {
    return (!unlock&&!lock)||(oldUnlock&&!unlock)||(oldLock&&!lock);
}
/* BLE positive ACK alone is insufficient. The C transaction must still own this
 * command and accept it within its own monotonic deadline. */
static inline bool sk_policy_deliver(SKAutoState *s,uint8_t command,bool confirmed,double now) {
    bool owned=s->pending&&!s->blocked&&s->pendingCommand==command;
    sk_auto_result(s,command,confirmed,now);
    return owned&&confirmed&&!s->blocked&&!s->pending;
}
#endif
