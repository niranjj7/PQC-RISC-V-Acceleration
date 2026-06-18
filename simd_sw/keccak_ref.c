/* Reference Keccak-f[1600] in pure C for comparison */

#define ROTL64(x, n) (((x) << (n)) | ((x) >> (64 - (n))))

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

void keccak_f1600_ref(unsigned long long s[25]) {
    int round;
    unsigned long long C[5], D[5], B[25];

    for(round = 0; round < 24; round++) {
        /* Theta */
        C[0] = s[0]^s[5]^s[10]^s[15]^s[20];
        C[1] = s[1]^s[6]^s[11]^s[16]^s[21];
        C[2] = s[2]^s[7]^s[12]^s[17]^s[22];
        C[3] = s[3]^s[8]^s[13]^s[18]^s[23];
        C[4] = s[4]^s[9]^s[14]^s[19]^s[24];
        D[0] = C[4]^ROTL64(C[1],1);
        D[1] = C[0]^ROTL64(C[2],1);
        D[2] = C[1]^ROTL64(C[3],1);
        D[3] = C[2]^ROTL64(C[4],1);
        D[4] = C[3]^ROTL64(C[0],1);
        for(int x=0;x<25;x++) s[x]^=D[x%5];

        /* Rho + Pi */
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
        for(int x=0;x<25;x++)
            s[x]=B[x]^((~B[(x+5)%25])&B[(x+10)%25]);

        /* Iota */
        s[0]^=rc[round];
    }
}

#define TOHOST (*(volatile unsigned int*)0x10000000)

unsigned long long ref_state[25];

int main() {
    int i;
    for(i = 0; i < 25; i++)
        ref_state[i] = (unsigned long long)i * 0x0123456789ABCDEFULL;

    keccak_f1600_ref(ref_state);

    TOHOST = (unsigned int)(ref_state[0] & 0xFFFFFFFF);
    return 0;
}
