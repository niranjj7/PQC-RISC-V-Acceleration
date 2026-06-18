/* RVSLH SIMD Keccak-f[1600] cycle microbenchmark.
 *
 * Measures cycles-per-permute on the real RVSLH SIMD core by looping the
 * permute inside two timed phases with DIFFERENT iteration counts, then taking
 * the difference: (cyc_hi - cyc_lo)/(N_HI - N_LO).  The difference cancels ALL
 * fixed overhead (startup, state init, loop setup, the final store, and the
 * phase-marker write latency), leaving the marginal cost of one permute.
 *
 *   default (MODE_FULL): each iteration = state LOAD (50 G2S) + 24 rounds +
 *     state STORE (50 S2G).  This is the apples-to-apples replacement for the
 *     software KeccakF1600_StatePermute (which also reads/writes the 25 lanes
 *     from memory) -> use this S to compare against the 18,223-cyc SW permute.
 *
 *   -DMODE_CORE: state is loaded ONCE into the SIMD RF; each iteration = 24
 *     rounds only (state stays resident).  This is the per-permute cost a
 *     batched / streaming engine would see once state-movement is amortised.
 *
 * All SIMD ops are __asm__ volatile, so the loop body is never elided or
 * collapsed; with volatile reps the iteration count is preserved.
 */
#include "simd_insn.h"

#define TOHOST    (*(volatile unsigned int*)0x10000000)
#define TOHOST_HI (*(volatile unsigned int*)0x10000004)
#define PHASE     (*(volatile unsigned int*)0x10000010)

#define N_LO 8
#define N_HI 40

unsigned long long keccak_state[25];

#define LD(y,x) do { \
    volatile unsigned int *q = (unsigned int*)&keccak_state[(y)*5+(x)]; \
    SIMD_G2S((y),(x),0,q[0]); SIMD_G2S((y),(x),1,q[1]); } while(0)

#define ST(y,x) do { \
    volatile unsigned int *q = (unsigned int*)&keccak_state[(y)*5+(x)]; \
    unsigned int lo, hi; \
    SIMD_S2G((y),(x),0,lo); SIMD_S2G((y),(x),1,hi); \
    q[0]=lo; q[1]=hi; } while(0)

#define KROUND(r) do { \
    SIMD_XOR3(5,0,1,2); SIMD_XOR3(6,5,3,4); SIMD_THETAD(7,6); \
    SIMD_XOR2(0,0,7); SIMD_XOR2(1,1,7); SIMD_XOR2(2,2,7); SIMD_XOR2(3,3,7); SIMD_XOR2(4,4,7); \
    SIMD_RHOPI(8,0); SIMD_RHOPI(9,1); SIMD_RHOPI(10,2); SIMD_RHOPI(11,3); SIMD_RHOPI(12,4); \
    SIMD_CHI(0,8); SIMD_CHI(1,9); SIMD_CHI(2,10); SIMD_CHI(3,11); SIMD_CHI(4,12); \
    SIMD_IOTA(0,0,(r)); } while(0)

#define LD_ALL  do { \
    LD(0,0);LD(0,1);LD(0,2);LD(0,3);LD(0,4); LD(1,0);LD(1,1);LD(1,2);LD(1,3);LD(1,4); \
    LD(2,0);LD(2,1);LD(2,2);LD(2,3);LD(2,4); LD(3,0);LD(3,1);LD(3,2);LD(3,3);LD(3,4); \
    LD(4,0);LD(4,1);LD(4,2);LD(4,3);LD(4,4); } while(0)

#define ST_ALL  do { \
    ST(0,0);ST(0,1);ST(0,2);ST(0,3);ST(0,4); ST(1,0);ST(1,1);ST(1,2);ST(1,3);ST(1,4); \
    ST(2,0);ST(2,1);ST(2,2);ST(2,3);ST(2,4); ST(3,0);ST(3,1);ST(3,2);ST(3,3);ST(3,4); \
    ST(4,0);ST(4,1);ST(4,2);ST(4,3);ST(4,4); } while(0)

#define ROUNDS  do { \
    KROUND(0); KROUND(1); KROUND(2); KROUND(3); KROUND(4); KROUND(5); \
    KROUND(6); KROUND(7); KROUND(8); KROUND(9); KROUND(10);KROUND(11); \
    KROUND(12);KROUND(13);KROUND(14);KROUND(15);KROUND(16);KROUND(17); \
    KROUND(18);KROUND(19);KROUND(20);KROUND(21);KROUND(22);KROUND(23); } while(0)

#ifdef MODE_CORE
/* state resident in SIMD RF; one permute = 24 rounds only */
static void permute(void) { ROUNDS; }
#define PRELUDE   LD_ALL          /* load state once before the timed loops */
#define EPILOGUE  ST_ALL          /* store once after */
#else
/* full permute including state movement to/from memory */
static void permute(void) { LD_ALL; ROUNDS; ST_ALL; }
#define PRELUDE   ((void)0)
#define EPILOGUE  ((void)0)
#endif

int main(void) {
    int i;
    for (i = 0; i < 25; i++)
        keccak_state[i] = (unsigned long long)i * 0x0123456789ABCDEFULL;

    volatile int n_lo = N_LO, n_hi = N_HI;
    int r;

    PRELUDE;

    PHASE = 1;                         /* timed region A: n_lo permutes */
    for (r = 0; r < n_lo; r++) permute();

    PHASE = 2;                         /* timed region B: n_hi permutes */
    for (r = 0; r < n_hi; r++) permute();

    PHASE = 3;
    EPILOGUE;

    TOHOST = (unsigned int)(keccak_state[0] & 0xFFFFFFFF);  /* checksum (low) */
    TOHOST_HI = (unsigned int)(n_hi - n_lo);                /* stops the TB    */
    return 0;
}
