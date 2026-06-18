/* write to a magic address to signal end of program */
#define TOHOST (*(volatile int*)0x10000000)

int main() {
    volatile int x = 0;
    for(int i = 0; i < 1000; i++) x += i;
    TOHOST = x;  /* writing here signals program done */
    return x;
}
