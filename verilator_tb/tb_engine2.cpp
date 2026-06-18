// Throughput TB for keccak_engine2 (RVSLH option 3, 2-way interleaved permute).
// Loads two INDEPENDENT Keccak states into rf0/rf1, runs both permutes
// interleaved, verifies BOTH full states bit-exact vs a software Keccak-f[1600]
// reference, and reports the total cycle count -> effective cyc/permute.
#include "Vkeccak_engine2.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstring>

typedef uint64_t u64;
static Vkeccak_engine2* d;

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
static void ldword(int eng,int sreg,int lane,int hi,uint32_t w){
  d->we_ld=1; d->eng_ld=eng; d->waddr_ld=sreg; d->lane_ld=lane; d->hi_ld=hi; d->wdata_ld=w;
  tick(); d->we_ld=0;
}
static void ldlane(int eng,int sreg,int lane,u64 v){
  ldword(eng,sreg,lane,0,(uint32_t)v); ldword(eng,sreg,lane,1,(uint32_t)(v>>32));
}
static uint32_t stword(int eng,int sreg,int lane,int hi){
  d->eng_st=eng; d->raddr_st=sreg; d->lane_st=lane; d->hi_st=hi; d->st_sel=1;
  tick(); d->st_sel=0;
  return d->rdata_st;
}
static u64 stlane(int eng,int sreg,int lane){
  return ((u64)stword(eng,sreg,lane,1)<<32)|(u64)stword(eng,sreg,lane,0);
}

int main(int argc,char**argv){
  Verilated::commandArgs(argc,argv);
  d=new Vkeccak_engine2;
  d->clk=0; d->rst_n=0; d->start_i=0; d->we_ld=0; d->st_sel=0;
  d->eng_ld=0; d->eng_st=0; d->eval();
  tick(); tick(); d->rst_n=1; d->eval();

  // two independent initial states
  u64 A[25], B[25];
  for(int i=0;i<25;i++){
    A[i]=(u64)i*0x0123456789ABCDEFULL;                 // == the known 0xf64b9e07 vector
    B[i]=0x1111111111111111ULL*(i+1) ^ 0xFEEDFACE12345678ULL;
  }
  for(int y=0;y<5;y++) for(int x=0;x<5;x++){
    ldlane(0,y,x,A[x+5*y]);
    ldlane(1,y,x,B[x+5*y]);
  }

  // run both permutes interleaved; count cycles start->done
  d->start_i=1; tick(); d->start_i=0;
  long cyc=1;
  while(!d->done_o){ tick(); cyc++; if(cyc>200000){ printf("TIMEOUT\n"); return 2; } }

  // reference
  u64 Aref[25],Bref[25]; memcpy(Aref,A,sizeof(A)); memcpy(Bref,B,sizeof(B));
  keccakf(Aref); keccakf(Bref);

  bool okA=true,okB=true; int badA=-1,badB=-1;
  for(int y=0;y<5;y++) for(int x=0;x<5;x++){
    if(stlane(0,y,x)!=Aref[x+5*y]){ okA=false; if(badA<0)badA=x+5*y; }
    if(stlane(1,y,x)!=Bref[x+5*y]){ okB=false; if(badB<0)badB=x+5*y; }
  }
  u64 a0=stlane(0,0,0);
  printf("[engine2] lane A state[0]=0x%016llx low32=0x%08x  (vector check: %s)\n",
         (unsigned long long)a0,(unsigned)(a0&0xFFFFFFFF),
         ((a0&0xFFFFFFFF)==0xf64b9e07)?"0xf64b9e07 OK":"??");
  printf("[engine2] lane A full-state %s%s\n", okA?"PASS":"FAIL", okA?"":"");
  printf("[engine2] lane B full-state %s%s\n", okB?"PASS":"FAIL", okB?"":"");
  if(!okA) printf("          A first mismatch lane=%d\n",badA);
  if(!okB) printf("          B first mismatch lane=%d\n",badB);
  printf("[engine2] TOTAL cycles for 2 permutes = %ld  -> effective %.1f cyc/permute\n",
         cyc, cyc/2.0);
  printf("          serial single-engine would be 2*914 = 1828  -> speedup %.2fx\n", 1828.0/cyc);
  bool ok = okA && okB;
  printf("%s\n", ok?"OVERALL: PASS":"OVERALL: FAIL");
  delete d;
  return ok?0:1;
}
