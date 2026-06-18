// Throughput + correctness TB for keccak_engine4_dual (4 lanes, 2 ALU, 50 BRAM).
// Loads FOUR independent Keccak states, runs all four permutes, verifies each
// bit-exact vs a software Keccak-f[1600] reference, reports cyc/permute.
#include "Vkeccak_engine4_dual.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstring>

typedef uint64_t u64;
static Vkeccak_engine4_dual* d;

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
static void ldword(int sel,int sreg,int klane,int hi,uint32_t w){
  d->we_ld=1; d->sel_ld=sel; d->waddr_ld=sreg; d->lane_ld=klane; d->hi_ld=hi; d->wdata_ld=w;
  tick(); d->we_ld=0;
}
static void ldlane(int sel,int sreg,int klane,u64 v){
  ldword(sel,sreg,klane,0,(uint32_t)v); ldword(sel,sreg,klane,1,(uint32_t)(v>>32));
}
static uint32_t stword(int sel,int sreg,int klane,int hi){
  d->sel_st=sel; d->raddr_st=sreg; d->lane_st=klane; d->hi_st=hi; d->st_sel=1;
  tick(); d->st_sel=0;
  return d->rdata_st;
}
static u64 stlane(int sel,int sreg,int klane){
  return ((u64)stword(sel,sreg,klane,1)<<32)|(u64)stword(sel,sreg,klane,0);
}

int main(int argc,char**argv){
  Verilated::commandArgs(argc,argv);
  d=new Vkeccak_engine4_dual;
  d->clk=0; d->rst_n=0; d->start_i=0; d->we_ld=0; d->st_sel=0;
  d->sel_ld=0; d->sel_st=0; d->eval();
  tick(); tick(); d->rst_n=1; d->eval();

  // four independent initial states (sel 0..3 = {group,lane})
  u64 S[4][25];
  for(int s=0;s<4;s++)
    for(int i=0;i<25;i++)
      S[s][i] = (s==0) ? (u64)i*0x0123456789ABCDEFULL              // known 0xf64b9e07 vector
                       : (0x1111111111111111ULL*(i+1) ^ (0xFEEDFACE12345678ULL + s*0x9E3779B97F4A7C15ULL));

  for(int s=0;s<4;s++)
    for(int y=0;y<5;y++) for(int x=0;x<5;x++)
      ldlane(s,y,x,S[s][x+5*y]);

  // run all four permutes; count cycles start->done
  d->start_i=1; tick(); d->start_i=0;
  long cyc=1;
  while(!d->done_o){ tick(); cyc++; if(cyc>200000){ printf("TIMEOUT\n"); return 2; } }

  u64 ref[4][25];
  for(int s=0;s<4;s++){ memcpy(ref[s],S[s],sizeof(S[s])); keccakf(ref[s]); }

  bool ok=true;
  for(int s=0;s<4;s++){
    bool oks=true; int bad=-1;
    for(int y=0;y<5;y++) for(int x=0;x<5;x++)
      if(stlane(s,y,x)!=ref[s][x+5*y]){ oks=false; if(bad<0)bad=x+5*y; }
    printf("[engine4_dual] lane %d full-state %s%s\n", s, oks?"PASS":"FAIL",
           oks?"":"");
    if(!oks){ printf("          lane %d first mismatch idx=%d\n",s,bad); ok=false; }
  }
  u64 a0=stlane(0,0,0);
  printf("[engine4_dual] lane 0 vector check: %s\n",
         ((a0&0xFFFFFFFF)==0xf64b9e07)?"0xf64b9e07 OK":"??");
  printf("[engine4_dual] TOTAL cycles for 4 permutes = %ld  -> effective %.1f cyc/permute\n",
         cyc, cyc/4.0);
  printf("          serial single-engine would be 4*914 = 3656  -> speedup %.2fx\n", 3656.0/cyc);
  printf("%s\n", ok?"OVERALL: PASS":"OVERALL: FAIL");
  delete d;
  return ok?0:1;
}
