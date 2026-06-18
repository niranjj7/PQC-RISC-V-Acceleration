#include "simd_insn.h"

#define TOHOST  (*(volatile unsigned int*)0x10000000)
#define TOHOST2 (*(volatile unsigned int*)0x10000004)

static inline unsigned long long rotl64(unsigned long long x, int n) {
    if(n == 0) return x;
    return (x << n) | (x >> (64 - n));
}

unsigned long long s[25];
unsigned long long C[5], D[5], B[25];

int main() {
    int x;
    for(x=0;x<25;x++)
        s[x]=(unsigned long long)x * 0x0123456789ABCDEFULL;

    /* Theta */
    C[0]=s[0]^s[5]^s[10]^s[15]^s[20];
    C[1]=s[1]^s[6]^s[11]^s[16]^s[21];
    C[2]=s[2]^s[7]^s[12]^s[17]^s[22];
    C[3]=s[3]^s[8]^s[13]^s[18]^s[23];
    C[4]=s[4]^s[9]^s[14]^s[19]^s[24];
    D[0]=C[4]^rotl64(C[1],1); D[1]=C[0]^rotl64(C[2],1);
    D[2]=C[1]^rotl64(C[3],1); D[3]=C[2]^rotl64(C[4],1);
    D[4]=C[3]^rotl64(C[0],1);
    for(x=0;x<5;x++){
        s[x]  ^=D[x]; s[x+5] ^=D[x];
        s[x+10]^=D[x]; s[x+15]^=D[x];
        s[x+20]^=D[x];
    }

    /* Rho+Pi - fully unrolled */
    B[ 0]=rotl64(s[ 0], 0); B[10]=rotl64(s[ 1], 1);
    B[20]=rotl64(s[ 2],62); B[ 5]=rotl64(s[ 3],28);
    B[15]=rotl64(s[ 4],27); B[16]=rotl64(s[ 5],36);
    B[ 1]=rotl64(s[ 6],44); B[11]=rotl64(s[ 7], 6);
    B[21]=rotl64(s[ 8],55); B[ 6]=rotl64(s[ 9],20);
    B[ 7]=rotl64(s[10], 3); B[17]=rotl64(s[11],10);
    B[ 2]=rotl64(s[12],43); B[12]=rotl64(s[13],25);
    B[22]=rotl64(s[14],39); B[23]=rotl64(s[15],41);
    B[ 8]=rotl64(s[16],45); B[18]=rotl64(s[17],15);
    B[ 3]=rotl64(s[18],21); B[13]=rotl64(s[19], 8);
    B[14]=rotl64(s[20],18); B[24]=rotl64(s[21], 2);
    B[ 9]=rotl64(s[22],61); B[19]=rotl64(s[23],56);
    B[ 4]=rotl64(s[24],14);

    /* Chi - fully unrolled */
    s[ 0]=B[ 0]^((~B[ 5])&B[10]); s[ 1]=B[ 1]^((~B[ 6])&B[11]);
    s[ 2]=B[ 2]^((~B[ 7])&B[12]); s[ 3]=B[ 3]^((~B[ 8])&B[13]);
    s[ 4]=B[ 4]^((~B[ 9])&B[14]); s[ 5]=B[ 5]^((~B[10])&B[15]);
    s[ 6]=B[ 6]^((~B[11])&B[16]); s[ 7]=B[ 7]^((~B[12])&B[17]);
    s[ 8]=B[ 8]^((~B[13])&B[18]); s[ 9]=B[ 9]^((~B[14])&B[19]);
    s[10]=B[10]^((~B[15])&B[20]); s[11]=B[11]^((~B[16])&B[21]);
    s[12]=B[12]^((~B[17])&B[22]); s[13]=B[13]^((~B[18])&B[23]);
    s[14]=B[14]^((~B[19])&B[24]); s[15]=B[15]^((~B[20])&B[ 0]);
    s[16]=B[16]^((~B[21])&B[ 1]); s[17]=B[17]^((~B[22])&B[ 2]);
    s[18]=B[18]^((~B[23])&B[ 3]); s[19]=B[19]^((~B[24])&B[ 4]);
    s[20]=B[20]^((~B[ 0])&B[ 5]); s[21]=B[21]^((~B[ 1])&B[ 6]);
    s[22]=B[22]^((~B[ 2])&B[ 7]); s[23]=B[23]^((~B[ 3])&B[ 8]);
    s[24]=B[24]^((~B[ 4])&B[ 9]);

    /* Iota */
    s[0]^=0x0000000000000001ULL;

    /* Write both halves */
    TOHOST  = (unsigned int)(s[0] & 0xFFFFFFFF);          /* low  */
    TOHOST2 = (unsigned int)((s[0] >> 32) & 0xFFFFFFFF);  /* high */
    return 0;
}
