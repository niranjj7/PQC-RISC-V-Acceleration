#include "simd_insn.h"

#define TOHOST (*(volatile unsigned int*)0x10000000)
#define ROTL64(x,n) (((unsigned long long)(x)<<(n))|((unsigned long long)(x)>>(64-(n))))

unsigned long long s[25];
unsigned long long C[5], D[5], B[25];

int main() {
    int x;

    /* Initialize same as host test */
    for(x = 0; x < 25; x++)
        s[x] = (unsigned long long)x * 0x0123456789ABCDEFULL;

    /* ONE round of Keccak manually - fully scalar, no loops */

    /* Theta */
    C[0]=s[0]^s[5]^s[10]^s[15]^s[20];
    C[1]=s[1]^s[6]^s[11]^s[16]^s[21];
    C[2]=s[2]^s[7]^s[12]^s[17]^s[22];
    C[3]=s[3]^s[8]^s[13]^s[18]^s[23];
    C[4]=s[4]^s[9]^s[14]^s[19]^s[24];
    D[0]=C[4]^ROTL64(C[1],1);
    D[1]=C[0]^ROTL64(C[2],1);
    D[2]=C[1]^ROTL64(C[3],1);
    D[3]=C[2]^ROTL64(C[4],1);
    D[4]=C[3]^ROTL64(C[0],1);
    for(x=0;x<25;x++) s[x]^=D[x%5];

    /* Rho+Pi */
    B[ 0]=ROTL64(s[ 0], 0); B[10]=ROTL64(s[ 1], 1);
    B[20]=ROTL64(s[ 2],62); B[ 5]=ROTL64(s[ 3],28);
    B[15]=ROTL64(s[ 4],27); B[16]=ROTL64(s[ 5],36);
    B[ 1]=ROTL64(s[ 6],44); B[11]=ROTL64(s[ 7], 6);
    B[21]=ROTL64(s[ 8],55); B[ 6]=ROTL64(s[ 9],20);
    B[ 7]=ROTL64(s[10], 3); B[17]=ROTL64(s[11],10);
    B[ 2]=ROTL64(s[12],43); B[12]=ROTL64(s[13],25);
    B[22]=ROTL64(s[14],39); B[23]=ROTL64(s[15],41);
    B[ 8]=ROTL64(s[16],45); B[18]=ROTL64(s[17],15);
    B[ 3]=ROTL64(s[18],21); B[13]=ROTL64(s[19], 8);
    B[14]=ROTL64(s[20],18); B[24]=ROTL64(s[21], 2);
    B[ 9]=ROTL64(s[22],61); B[19]=ROTL64(s[23],56);
    B[ 4]=ROTL64(s[24],14);

    /* Chi */
    for(x=0;x<25;x++)
        s[x]=B[x]^((~B[(x+5)%25])&B[(x+10)%25]);

    /* Iota - round 0 constant */
    s[0]^=0x0000000000000001ULL;

    /* Report s[0] low 32 bits */
    TOHOST = (unsigned int)(s[0] & 0xFFFFFFFF);
    return 0;
}
