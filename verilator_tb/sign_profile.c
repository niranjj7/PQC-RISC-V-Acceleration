/* Signing-run profiling driver for RVSLH.
 *
 * Runs SLH-DSA (SPHINCS+) keygen then a detached signature, emitting phase
 * markers so the testbench can attribute cycles to keygen vs. signing.
 *
 * Phase marker protocol (store word to PHASE_ADDR):
 *   1 = keygen begins
 *   2 = signing begins
 *   3 = signing done
 * Completion protocol (matches sim_main): write checksum to TOHOST low, then
 * siglen to TOHOST high (the high write signals "done").
 */
#include "../sphincsplus/ref/api.h"

#define PHASE_ADDR  (*(volatile unsigned int*)0x10000010)
#define TOHOST_LO   (*(volatile unsigned int*)0x10000000)
#define TOHOST_HI   (*(volatile unsigned int*)0x10000004)

/* Deterministic test RNG (no OS randomness in the freestanding TB). Used by
 * both keygen (seed) and signing (optrand for hedged signatures). */
void randombytes(unsigned char *out, unsigned long long len) {
    static unsigned long long s = 0x123456789abcdef0ULL;
    for (unsigned long long i = 0; i < len; i++) {
        s = s * 6364136223846793005ULL + 1442695040888963407ULL;
        out[i] = (unsigned char)(s >> 33);
    }
}

#define MLEN 32

unsigned char pk[CRYPTO_PUBLICKEYBYTES];
unsigned char sk[CRYPTO_SECRETKEYBYTES];
unsigned char sig[CRYPTO_BYTES];
unsigned char msg[MLEN];

int main(void) {
    size_t siglen = 0;
    unsigned int cs = 0;
    int ret;

    for (int i = 0; i < MLEN; i++) msg[i] = (unsigned char)(i * 7 + 1);

    PHASE_ADDR = 1;                       /* --- keygen --- */
    ret = crypto_sign_keypair(pk, sk);

    PHASE_ADDR = 2;                       /* --- sign --- */
    if (ret == 0)
        ret = crypto_sign_signature(sig, &siglen, msg, MLEN, sk);

    PHASE_ADDR = 3;                       /* --- done --- */

    /* checksum the signature so we can sanity-check correctness/determinism */
    for (size_t i = 0; i < siglen; i++) cs += sig[i];

    TOHOST_LO = (ret == 0) ? cs : 0xDEAD;
    TOHOST_HI = (unsigned int)siglen;     /* high write => done */
    return ret;
}
