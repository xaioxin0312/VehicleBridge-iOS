#include "SKPreviewPolicy.h"
#include <assert.h>
#include <stdio.h>
static unsigned checks;
#define CHECK(x) do { assert(x); checks++; } while (0)
int main(void) {
    SKPreviewState s;
    sk_preview_init(&s,-70,-82);
    CHECK(!sk_preview_fresh(&s,0));
    CHECK(sk_preview_sample(&s,0,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,0.999,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,1,-70,true)==SKPreviewNear);
    CHECK(sk_preview_sample(&s,1.1,-75,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,2,-82,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,4,-82,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,6.999,-82,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,7,-82,true)==SKPreviewFar);
    CHECK(sk_preview_fresh(&s,11));
    CHECK(!sk_preview_fresh(&s,11.001));
    CHECK(sk_preview_sample(&s,12,-82,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,13,-82,false)==SKPreviewNone);
    CHECK(!s.hasSample);
    CHECK(sk_preview_sample(&s,14,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,15,-70,true)==SKPreviewNear);
    CHECK(sk_preview_sample(&s,14.5,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,15,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,16,-70,true)==SKPreviewNear);
    const int bad[]={127,0,-111,20};
    for (unsigned i=0;i<sizeof bad/sizeof *bad;i++) {
        CHECK(sk_preview_sample(&s,17+i,bad[i],true)==SKPreviewNone);
        CHECK(!s.hasSample);
    }
    CHECK(sk_preview_sample(&s,NAN,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,INFINITY,-70,true)==SKPreviewNone);
    CHECK(sk_preview_sample(&s,-1,-70,true)==SKPreviewNone);
    sk_preview_init(&s,-70,-74);
    CHECK(sk_preview_sample(&s,1,-70,true)==SKPreviewNone);
    CHECK(!s.hasSample);
    CHECK(sk_preview_sample(NULL,1,-70,true)==SKPreviewNone);
    printf("PREVIEW_PASS %u checks; -70/-82, near1s/far5s, stale4s, no BLE command API\n",checks);
    return 0;
}
