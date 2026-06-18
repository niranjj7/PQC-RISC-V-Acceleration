#define TOHOST  (*(volatile unsigned int*)0x10000000)
#define TOHOST2 (*(volatile unsigned int*)0x10000004)

unsigned long long s[25];

int main() {
    int x;
    /* Initialize */
    for(x=0;x<25;x++)
        s[x]=(unsigned long long)x * 0x0123456789ABCDEFULL;

    /* Just write s[1] to verify 64-bit multiply worked */
    /* s[1] should be 0x0123456789ABCDEF */
    TOHOST  = (unsigned int)(s[1] & 0xFFFFFFFF);         /* should be 0x89ABCDEF */
    TOHOST2 = (unsigned int)((s[1]>>32) & 0xFFFFFFFF);   /* should be 0x01234567 */
    return 0;
}
