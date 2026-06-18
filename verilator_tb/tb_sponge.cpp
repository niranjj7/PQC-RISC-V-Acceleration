// Cycle-accurate measurement TB for keccak_sponge (RVSLH option 4).
//
// Test 1 (permute only): load a known state, pulse start with nrows=0, count
//   cycles to done, verify low32==0xf64b9e07 (same vector as tb_simd_engine.cpp).
// Test 2 (absorb+permute): load a state and message rows, run absorb(nrows)+
//   permute in HW, verify the FULL 25-lane state bit-exactly against a software
//   Keccak-f[1600] reference, and report the absorb (orch) cost = total - permute.
//
// State layout: SREG y holds row y; lane x = standard state A[x][y], index x+5y.
#include "Vkeccak_sponge.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstring>

typedef uint64_t u64;
static Vkeccak_sponge* d;

// ---- software Keccak-f[1600] reference (A indexed by x+5y) ----
static const u64 RC[24]={
0x1ULL,0x8082ULL,0x800000000000808AULL,0x8000000080008000ULL,0x808BULL,0x80000001ULL,
0x8000000080008081ULL,0x8000000000008009ULL,0x8AULL,0x88ULL,0x80008009ULL,0x8000000AULL,
0x8000808BULL,0x800000000000008BULL,0x8000000000008089ULL,0x8000000000008003ULL,
0x8000000000008002ULL,0x8000000000000080ULL,0x800AULL,0x800000008000000AULL,
0x8000000080008081ULL,0x8000000000008080ULL,0x80000001ULL,0x8000000080008008ULL};
static inline u64 rol(u64 x,int n){ return n? (x<<n)|(x>>(64-n)) : x; }
static const int rho[24]={1,3,6,10,15,21,28,36,45,55,2,14,27,41,56,8,25,43,62,18,39,61,20,44};
static const int pi[24]={10,7,11,17,18,3,5,16,8,21,24,4,15,23,19,13,12,2,20,14,22,9,6,1};
static void keccakf(u64 A[25]){
  for(int r=0;r<24;r++){
    u64 C[5],D[5];
    for(int x=0;x<5;x++) C[x]=A[x]^A[x+5]^A[x+10]^A[x+15]^A[x+20];
    for(int x=0;x<5;x++) D[x]=C[(x+4)%5]^rol(C[(x+1)%5],1);
    for(int x=0;x<5;x++) for(int y=0;y<5;y++) A[x+5*y]^=D[x];
    u64 t=A[1];
    for(int i=0;i<24;i++){ int j=pi[i]; u64 tmp=A[j]; A[j]=rol(t,rho[i]); t=tmp; }
    for(int y=0;y<5;y++){ u64 r0=A[5*y],r1=A[5*y+1],r2=A[5*y+2],r3=A[5*y+3],r4=A[5*y+4];
      A[5*y+0]=r0^((~r1)&r2); A[5*y+1]=r1^((~r2)&r3); A[5*y+2]=r2^((~r3)&r4);
      A[5*y+3]=r3^((~r4)&r0); A[5*y+4]=r4^((~r0)&r1); }
    A[0]^=RC[r];
  }
}

static void tick(){ d->clk=0; d->eval(); d->clk=1; d->eval(); }
static void ldword(int sreg,int lane,int hi,uint32_t w){
  d->we_ld=1; d->waddr_ld=sreg; d->lane_ld=lane; d->hi_ld=hi; d->wdata_ld=w;
  tick(); d->we_ld=0;
}
static uint32_t stword(int sreg,int lane,int hi){
  d->raddr_st=sreg; d->lane_st=lane; d->hi_st=hi; d->st_sel=1;
  tick(); d->st_sel=0;
  return d->rdata_st;
}
static u64 stlane(int sreg,int lane){ return ((u64)stword(sreg,lane,1)<<32)|(u64)stword(sreg,lane,0); }
static void ldlane(int sreg,int lane,u64 v){ ldword(sreg,lane,0,(uint32_t)v); ldword(sreg,lane,1,(uint32_t)(v>>32)); }

static void reset(){
  d->clk=0; d->rst_n=0; d->start_i=0; d->nrows_i=0; d->we_ld=0; d->st_sel=0; d->eval();
  tick(); tick(); d->rst_n=1; d->eval();
}
// pulse start with nrows, return cycles start->done
static long run(int nrows){
  d->nrows_i=nrows; d->start_i=1; tick(); d->start_i=0;
  long cyc=1;
  while(!d->done_o){ tick(); cyc++; if(cyc>200000){ printf("TIMEOUT\n"); return -1; } }
  return cyc;
}

int main(int argc,char**argv){
  Verilated::commandArgs(argc,argv);
  d=new Vkeccak_sponge;
  int fails=0;

  // ---- Test 1: permute only (nrows=0), known vector ----
  reset();
  for(int y=0;y<5;y++) for(int x=0;x<5;x++)
    ldlane(y,x,(u64)(y*5+x)*0x0123456789ABCDEFULL);
  long cyc_perm = run(0);
  u64 s0 = stlane(0,0);
  bool ok1 = ((s0&0xFFFFFFFF)==0xf64b9e07);
  printf("[T1 permute] state[0]=0x%016llx low32=0x%08x -> %s\n",
         (unsigned long long)s0,(unsigned)(s0&0xFFFFFFFF), ok1?"PASS":"FAIL");
  printf("[T1 permute] MEASURED permute cycles = %ld\n", cyc_perm);
  if(!ok1) fails++;

  // ---- Test 2: absorb(nrows)+permute, full-state bit-exact vs reference ----
  // sweep nrows = 1..4 (rate rows touched for a SHAKE256 single block)
  for(int nrows=1;nrows<=4;nrows++){
    reset();
    u64 A[25], M[4][5];
    // arbitrary but deterministic initial state + message
    for(int i=0;i<25;i++) A[i]=0x1111111111111111ULL*(i+1) ^ 0xDEADBEEFCAFEULL;
    for(int r=0;r<4;r++) for(int x=0;x<5;x++) M[r][x]=0xA5A5A5A5A5A5A5A5ULL*(r*5+x+1);
    // load state rows 0..4 -> SREG0..4
    for(int y=0;y<5;y++) for(int x=0;x<5;x++) ldlane(y,x,A[x+5*y]);
    // load message rows -> SREG5..(5+nrows-1)
    for(int r=0;r<nrows;r++) for(int x=0;x<5;x++) ldlane(5+r,x,M[r][x]);
    // HW run
    long cyc = run(nrows);
    // reference: A[x+5*r] ^= M[r][x] for r<nrows, then permute
    u64 Aref[25]; memcpy(Aref,A,sizeof(A));
    for(int r=0;r<nrows;r++) for(int x=0;x<5;x++) Aref[x+5*r]^=M[r][x];
    keccakf(Aref);
    // compare full state
    bool ok=true; int bad=-1;
    for(int y=0;y<5&&ok;y++) for(int x=0;x<5;x++){
      if(stlane(y,x)!=Aref[x+5*y]){ ok=false; bad=x+5*y; break; }
    }
    long orch = cyc - cyc_perm;
    printf("[T2 absorb nrows=%d] full-state %s%s  cycles=%ld  absorb(orch)=%ld\n",
           nrows, ok?"PASS":"FAIL", ok?"":(" bad-lane "), cyc, orch);
    if(!ok){ printf("            first mismatch lane=%d\n",bad); fails++; }
  }

  printf("%s\n", fails? "OVERALL: FAIL":"OVERALL: PASS");
  delete d;
  return fails?1:0;
}
