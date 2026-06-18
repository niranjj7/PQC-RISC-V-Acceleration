#include "simd_insn.h"

#define TOHOST (*(volatile unsigned int*)0x10000000)

/* Test data - simple Keccak-like state */
unsigned long long test_state[5] = {
    0x123456789ABCDEF0ULL,
    0xFEDCBA9876543210ULL,
    0xA5A5A5A5A5A5A5A5ULL,
    0x5A5A5A5A5A5A5A5AULL,
    0x0F0F0F0F0F0F0F0FULL
};

unsigned long long result_state[5];

int main() {
    /* Test SIMD load - load test_state into SIMD RF */
    /* Using a0 (reg 10) as base address */
    unsigned int base = (unsigned int)test_state;

    /* Load state into SIMD RF registers 0-4 */
    SIMD_LOAD(SREG0, 10, 0);   /* SREG0 = test_state[0] */
    SIMD_LOAD(SREG1, 10, 8);   /* SREG1 = test_state[1] */
    SIMD_LOAD(SREG2, 10, 16);  /* SREG2 = test_state[2] */
    SIMD_LOAD(SREG3, 10, 24);  /* SREG3 = test_state[3] */
    SIMD_LOAD(SREG4, 10, 32);  /* SREG4 = test_state[4] */

    /* Test XOR3: SREG5 = SREG0 ^ SREG1 ^ SREG2 */
    SIMD_XOR3(SREG5, SREG0, SREG1, SREG2);

    /* Store result */
    unsigned int dst = (unsigned int)result_state;
    SIMD_STORE(SREG5, 11, 0);  /* store SREG5 to result_state[0] */

    /* Signal completion */
    TOHOST = 1;
    return 0;
}
