#include "SKCoordinatorPolicy.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
static unsigned checks;
#define CHECK(x) do{assert(x);checks++;}while(0)
static SKAutoState pending(void){
 SKAutoConfig c=sk_auto_defaults();c.unlockEnabled=true;c.lockEnabled=true;
 SKAutoState s;sk_auto_init(&s,&c);
 CHECK(sk_auto_sample(&s,100,-90,true,true)==0);
 CHECK(sk_auto_sample(&s,104,-90,true,true)==0);
 CHECK(sk_auto_sample(&s,105,-50,true,true)==0);
 CHECK(sk_auto_sample(&s,107,-50,true,true)==SK_UNLOCK);
 return s;
}
int main(void){
 for(unsigned bits=0;bits<16;bits++){
  bool u=bits&1,l=bits&2,nu=bits&4,nl=bits&8;
  CHECK(sk_policy_reduces(u,l,nu,nl)==((!nu&&!nl)||(u&&!nu)||(l&&!nl)));
 }
 /* Same actual production C state as independent audit, now delivered through
  * the exact shared helper called by ObjC. Positive BLE reply is not enough. */
 const double times[]={107.0,110.999,111.0,111.001,111.5,112.999,113.0,114.0,NAN,INFINITY};
 for(unsigned i=0;i<sizeof times/sizeof *times;i++){
  SKAutoState s=pending();bool accepted=sk_policy_deliver(&s,SK_UNLOCK,true,times[i]);
  CHECK(accepted==(isfinite(times[i])&&times[i]<=111.0));
  if(accepted)CHECK(!s.blocked&&!s.pending&&s.unlockedVisit);
  else CHECK(s.blocked||!s.pending);
 }
 SKAutoState s=pending();CHECK(!sk_policy_deliver(&s,SK_LOCK,true,108));
 s=pending();CHECK(!sk_policy_deliver(&s,SK_UNLOCK,false,108));
 s=pending();sk_auto_reset(&s);CHECK(!sk_policy_deliver(&s,SK_UNLOCK,true,108));
 s=pending();CHECK(sk_policy_deliver(&s,SK_UNLOCK,true,108));CHECK(!sk_policy_deliver(&s,SK_UNLOCK,true,109));
 printf("POLICY_PASS %u checks; actual C 4-second/4-to-6-second boundaries, revoked epoch-equivalent, negative/mismatch/duplicate result; not UIKit runtime\n",checks);
 return 0;
}
