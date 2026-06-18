/* Sign-only profiling driver: the secret key is precomputed on the host and
 * embedded, so the core runs crypto_sign_signature() directly (no on-core
 * keygen). This lets us profile the *signing* workload (FORS + hypertree WOTS
 * signing + tree hashing) within a feasible cycle budget.
 *
 * Phase marker (store to PHASE_ADDR): 2 = signing begins, 3 = signing done.
 */
#include "../sphincsplus/ref/api.h"

#define PHASE_ADDR  (*(volatile unsigned int*)0x10000010)
#define TOHOST_LO   (*(volatile unsigned int*)0x10000000)
#define TOHOST_HI   (*(volatile unsigned int*)0x10000004)

/* Deterministic RNG for optrand (hedged signing). */
void randombytes(unsigned char *out, unsigned long long len) {
    static unsigned long long s = 0xabcdef0123456789ULL;
    for (unsigned long long i = 0; i < len; i++) {
        s = s * 6364136223846793005ULL + 1442695040888963407ULL;
        out[i] = (unsigned char)(s >> 33);
    }
}

/* Precomputed sk for sphincs-shake-128f (host keygen, deterministic seed). */
static const unsigned char SK[64] = {
  0xe1,0x53,0x33,0xea,0xd5,0xed,0x1c,0xe1,0x89,0x17,0x28,0x01,
  0x0d,0x1f,0x4e,0xd4,0x73,0x87,0x59,0xba,0x8f,0x3a,0x0b,0xaa,
  0xc1,0xcd,0xa8,0x78,0xb6,0x93,0x33,0xfb,0x12,0x02,0x4c,0x10,
  0x0b,0x9a,0x9e,0x34,0xcf,0x87,0xed,0xb2,0x87,0x94,0x5c,0xda,
  0x43,0xb4,0x9d,0x12,0x52,0xf9,0x00,0xa0,0x18,0xb4,0x1a,0x35,
  0x7d,0xba,0x4e,0x02,
};

#define MLEN 32
unsigned char sig[CRYPTO_BYTES];
unsigned char msg[MLEN];

int main(void) {
    size_t siglen = 0;
    unsigned int cs = 0;
    for (int i = 0; i < MLEN; i++) msg[i] = (unsigned char)(i * 7 + 1);

    PHASE_ADDR = 2;                       /* --- sign --- */
    int ret = crypto_sign_signature(sig, &siglen, msg, MLEN, SK);
    PHASE_ADDR = 3;                       /* --- done --- */

    for (size_t i = 0; i < siglen; i++) cs += sig[i];
    TOHOST_LO = (ret == 0) ? cs : 0xDEAD;
    TOHOST_HI = (unsigned int)siglen;     /* high write => done */
    return ret;
}
