/* RVSLH SIMD Keccak-f[1600] using the corrected 320-bit SIMD engine.
 * SREG y (y=0..4) holds Keccak row y = 5 lanes (columns x=0..4).
 * State is loaded once, all 24 rounds run inside the SIMD RF, stored once.
 * Reference result for the test input: state[0] low32 = 0xf64b9e07. */
#include "simd_insn.h"

#define TOHOST (*(volatile unsigned int*)0x10000000)

unsigned long long keccak_state[25];

/* load lane x of row y (two 32-bit halves) into the SIMD RF */
#define LD(y,x) do { \
    volatile unsigned int *q = (unsigned int*)&keccak_state[(y)*5+(x)]; \
    SIMD_G2S((y),(x),0,q[0]); SIMD_G2S((y),(x),1,q[1]); } while(0)

/* store lane x of row y from the SIMD RF back to memory */
#define ST(y,x) do { \
    volatile unsigned int *q = (unsigned int*)&keccak_state[(y)*5+(x)]; \
    unsigned int lo, hi; \
    SIMD_S2G((y),(x),0,lo); SIMD_S2G((y),(x),1,hi); \
    q[0]=lo; q[1]=hi; } while(0)

/* one Keccak round: theta (XOR3,XOR3,THETAD,XOR2x5), rho+pi (RHOPIx5),
 * chi (CHIx5), iota.  SREG5..7 = scratch, SREG8..12 = rho+pi temporaries. */
#define KROUND(r) do { \
    SIMD_XOR3(5,0,1,2); SIMD_XOR3(6,5,3,4); SIMD_THETAD(7,6); \
    SIMD_XOR2(0,0,7); SIMD_XOR2(1,1,7); SIMD_XOR2(2,2,7); SIMD_XOR2(3,3,7); SIMD_XOR2(4,4,7); \
    SIMD_RHOPI(8,0); SIMD_RHOPI(9,1); SIMD_RHOPI(10,2); SIMD_RHOPI(11,3); SIMD_RHOPI(12,4); \
    SIMD_CHI(0,8); SIMD_CHI(1,9); SIMD_CHI(2,10); SIMD_CHI(3,11); SIMD_CHI(4,12); \
    SIMD_IOTA(0,0,(r)); } while(0)

int main(void) {
    int i;
    for (i = 0; i < 25; i++)
        keccak_state[i] = (unsigned long long)i * 0x0123456789ABCDEFULL;

    LD(0,0);LD(0,1);LD(0,2);LD(0,3);LD(0,4);
    LD(1,0);LD(1,1);LD(1,2);LD(1,3);LD(1,4);
    LD(2,0);LD(2,1);LD(2,2);LD(2,3);LD(2,4);
    LD(3,0);LD(3,1);LD(3,2);LD(3,3);LD(3,4);
    LD(4,0);LD(4,1);LD(4,2);LD(4,3);LD(4,4);

    KROUND(0); KROUND(1); KROUND(2); KROUND(3); KROUND(4); KROUND(5);
    KROUND(6); KROUND(7); KROUND(8); KROUND(9); KROUND(10);KROUND(11);
    KROUND(12);KROUND(13);KROUND(14);KROUND(15);KROUND(16);KROUND(17);
    KROUND(18);KROUND(19);KROUND(20);KROUND(21);KROUND(22);KROUND(23);

    ST(0,0);ST(0,1);ST(0,2);ST(0,3);ST(0,4);
    ST(1,0);ST(1,1);ST(1,2);ST(1,3);ST(1,4);
    ST(2,0);ST(2,1);ST(2,2);ST(2,3);ST(2,4);
    ST(3,0);ST(3,1);ST(3,2);ST(3,3);ST(3,4);
    ST(4,0);ST(4,1);ST(4,2);ST(4,3);ST(4,4);

    TOHOST = (unsigned int)(keccak_state[0] & 0xFFFFFFFF);
    return 0;
}
