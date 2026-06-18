// Unit test for SIMD RF + ALU together: load state, run 24 Keccak rounds using
// RF reads -> ALU -> RF writes, read state back, expect low32 == 0xf64b9e07.
#include "Vsimd_engine_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>

typedef uint64_t u64;
static const u64 RC[24]={
0x1ULL,0x8082ULL,0x800000000000808AULL,0x8000000080008000ULL,0x808BULL,0x80000001ULL,
0x8000000080008081ULL,0x8000000000008009ULL,0x8AULL,0x88ULL,0x80008009ULL,0x8000000AULL,
0x8000808BULL,0x800000000000008BULL,0x8000000000008089ULL,0x8000000000008003ULL,
0x8000000000008002ULL,0x8000000000000080ULL,0x800AULL,0x800000008000000AULL,
0x8000000080008081ULL,0x8000000000008080ULL,0x80000001ULL,0x8000000080008008ULL};
enum {XOR3=0, XOR2=1, THETAD=2, CHI=3, IOTA=4, RHOPI=5};

static Vsimd_engine_top* d;
static void tick(){ d->clk=0; d->eval(); d->clk=1; d->eval(); }

// one compute op: result of ALU written to SREG waddr at the clock edge
static void op(int o,int y,int ra,int rb,int rc,int rd,int re,u64 rconst,int waddr){
  d->op=o; d->yidx=y; d->ra=ra; d->rb=rb; d->rc=rc; d->rd=rd; d->re=re;
  d->rconst=rconst; d->we_ld=0;
  d->we_c=1; d->waddr_c=waddr;
  tick();
  d->we_c=0;
}
static void ldword(int sreg,int lane,int hi,uint32_t w){
  d->we_c=0; d->we_ld=1; d->waddr_ld=sreg; d->lane_ld=lane; d->hi_ld=hi; d->wdata_ld=w;
  tick();
  d->we_ld=0;
}
static uint32_t stword(int sreg,int lane,int hi){
  d->raddr_st=sreg; d->lane_st=lane; d->hi_st=hi; d->eval();
  return d->rdata_st;
}

int main(int argc,char**argv){
  Verilated::commandArgs(argc,argv);
  d=new Vsimd_engine_top;
  d->clk=0; d->rst_n=0; d->we_c=0; d->we_ld=0; d->eval(); tick(); tick();
  d->rst_n=1; d->eval();

  // load state: SREG y (row), lane x (col), value s = (y*5+x)*const
  for(int y=0;y<5;y++) for(int x=0;x<5;x++){
    u64 s=(u64)(y*5+x)*0x0123456789ABCDEFULL;
    ldword(y,x,0,(uint32_t)s);
    ldword(y,x,1,(uint32_t)(s>>32));
  }

  for(int r=0;r<24;r++){
    op(XOR3,0, 0,1,2,0,0, 0, 5);          // t1   -> SREG5
    op(XOR3,0, 5,3,4,0,0, 0, 6);          // C    -> SREG6
    op(THETAD,0, 6,0,0,0,0, 0, 7);        // D    -> SREG7
    for(int y=0;y<5;y++) op(XOR2,0, y,7,0,0,0, 0, y);   // row_y ^= D
    for(int Y=0;Y<5;Y++) op(RHOPI,Y, 0,1,2,3,4, 0, 8+Y); // gather -> SREG8..12
    for(int y=0;y<5;y++) op(CHI,0, 8+y,0,0,0,0, 0, y);   // chi -> SREG0..4
    op(IOTA,0, 0,0,0,0,0, RC[r], 0);      // iota -> SREG0
  }

  u64 s0 = ((u64)stword(0,0,1)<<32) | (u64)stword(0,0,0);
  printf("ENGINE-test state[0]=0x%016llx low32=0x%08x\n",(unsigned long long)s0,(unsigned)(s0&0xFFFFFFFF));
  printf("%s\n", ((s0&0xFFFFFFFF)==0xf64b9e07)?"PASS":"FAIL");
  delete d;
  return ((s0&0xFFFFFFFF)==0xf64b9e07)?0:1;
}
