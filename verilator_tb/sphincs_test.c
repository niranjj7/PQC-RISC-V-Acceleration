#include "../sphincsplus/ref/api.h"

#define TOHOST (*(volatile unsigned int*)0x10000000)

unsigned char pk[CRYPTO_PUBLICKEYBYTES];
unsigned char sk[CRYPTO_SECRETKEYBYTES];

/* simple deterministic RNG for testing */
void randombytes(unsigned char *out, unsigned long long len) {
    for(unsigned long long i = 0; i < len; i++)
        out[i] = (unsigned char)(i * 6364136223846793005ULL + 1442695040888963407ULL);
}

int main() {
    int ret = crypto_sign_keypair(pk, sk);
    TOHOST = (ret == 0) ? 1 : 0xDEAD;
    return ret;
}
