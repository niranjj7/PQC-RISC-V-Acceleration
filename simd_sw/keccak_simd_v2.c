#include "simd_insn.h"

#define TOHOST (*(volatile unsigned int*)0x10000000)

/* Correct Keccak using SIMD instructions
 * Strategy: use SIMD RF to hold state, 
 * use SIMD ops for XOR operations,
 * handle rho/pi in scalar for correctness first
 */

#define ROTL64(x,n) (((unsigned long long)(x)<<(n))|((unsigned long long)(x)>>(64-(n))))

static const unsigned long long rc[24] = {
    0x0000000000000001ULL, 0x0000000000008082ULL,
    0x800000000000808AULL, 0x8000000080008000ULL,
    0x000000000000808BULL, 0x0000000080000001ULL,
    0x8000000080008081ULL, 0x8000000000008009ULL,
    0x000000000000008AULL, 0x0000000000000088ULL,
    0x0000000080008009ULL, 0x000000008000000AULL,
    0x000000008000808BULL, 0x800000000000008BULL,
    0x8000000000008089ULL, 0x8000000000008003ULL,
    0x8000000000008002ULL, 0x8000000000000080ULL,
    0x000000000000800AULL, 0x800000008000000AULL,
    0x8000000080008081ULL, 0x8000000000008080ULL,
    0x0000000080000001ULL, 0x8000000080008008ULL
};

/* rho offsets for all 25 lanes */
static const int rho_offsets[25] = {
     0,  1, 62, 28, 27,
    36, 44,  6, 55, 20,
     3, 10, 43, 25, 39,
    41, 45, 15, 21,  8,
    18,  2, 61, 56, 14
};

/* pi permutation: new_pos[i] = where lane i goes */
static const int pi_perm[25] = {
     0, 10, 20,  5, 15,
    16,  1, 11, 21,  6,
     7, 17,  2, 12, 22,
    23,  8, 18,  3, 13,
    14, 24,  9, 19,  4
};

unsigned long long keccak_state[25];
unsigned long long temp_state[25];

void keccak_f1600_simd_v2(unsigned long long *s) {
    int r, x;
    unsigned long long C[5], D[5];

    for(r = 0; r < 24; r++) {

        /* --- THETA using SIMD XOR --- */
        /* C[x] = s[x] ^ s[x+5] ^ s[x+10] ^ s[x+15] ^ s[x+20] */
        /* Load columns into SIMD RF and XOR */
        register unsigned long long *sp asm("a0") = s;

        /* Load 5 rows */
        SIMD_LOAD(SREG0, 10,   0); /* row 0 */
        SIMD_LOAD(SREG1, 10,  40); /* row 1 */
        SIMD_LOAD(SREG2, 10,  80); /* row 2 */
        SIMD_LOAD(SREG3, 10, 120); /* row 3 */
        SIMD_LOAD(SREG4, 10, 160); /* row 4 */

        /* XOR all rows to get column parities */
        SIMD_XOR3(SREG5, SREG0, SREG1, SREG2);  /* SREG5 = r0^r1^r2 */
        SIMD_XOR3(SREG6, SREG5, SREG3, SREG4);  /* SREG6 = C[0..4] */

        /* Store C back to temp for scalar use */
        register unsigned long long *tp asm("a1") = temp_state;
        SIMD_STORE(SREG6, 11, 0);

        /* Scalar: compute D[x] = C[x-1] ^ ROT(C[x+1],1) */
        C[0] = temp_state[0]; C[1] = temp_state[1];
        C[2] = temp_state[2]; C[3] = temp_state[3];
        C[4] = temp_state[4];

        D[0] = C[4] ^ ROTL64(C[1], 1);
        D[1] = C[0] ^ ROTL64(C[2], 1);
        D[2] = C[1] ^ ROTL64(C[3], 1);
        D[3] = C[2] ^ ROTL64(C[4], 1);
        D[4] = C[3] ^ ROTL64(C[0], 1);

        /* Apply D to all lanes */
        for(x = 0; x < 25; x++) s[x] ^= D[x % 5];

        /* --- RHO + PI (scalar for correctness) --- */
        for(x = 0; x < 25; x++)
            temp_state[pi_perm[x]] = ROTL64(s[x], rho_offsets[x]);

        /* --- CHI using SIMD --- */
        register unsigned long long *tp2 asm("a1") = temp_state;
        /* Load rho/pi result */
        SIMD_LOAD(SREG0, 11,   0);
        SIMD_LOAD(SREG1, 11,  40);
        SIMD_LOAD(SREG2, 11,  80);
        SIMD_LOAD(SREG3, 11, 120);
        SIMD_LOAD(SREG4, 11, 160);

        /* Chi: B[x] ^= (~B[x+5]) & B[x+10] */
        SIMD_CHI(SREG5, SREG0, SREG1, SREG2);
        SIMD_CHI(SREG6, SREG1, SREG2, SREG3);
        SIMD_CHI(SREG7, SREG2, SREG3, SREG4);
        SIMD_CHI(SREG8, SREG3, SREG4, SREG0);
        SIMD_CHI(SREG9, SREG4, SREG0, SREG1);

        /* Store chi result back */
        SIMD_STORE(SREG5, 10,   0);
        SIMD_STORE(SREG6, 10,  40);
        SIMD_STORE(SREG7, 10,  80);
        SIMD_STORE(SREG8, 10, 120);
        SIMD_STORE(SREG9, 10, 160);

        /* --- IOTA (scalar) --- */
        s[0] ^= rc[r];
    }
}

int main() {
    int i;
    for(i = 0; i < 25; i++)
        keccak_state[i] = (unsigned long long)i * 0x0123456789ABCDEFULL;

    keccak_f1600_simd_v2(keccak_state);

    TOHOST = (unsigned int)(keccak_state[0] & 0xFFFFFFFF);
    return 0;
}
