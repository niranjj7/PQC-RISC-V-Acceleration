// Unit test for cv32e40p_simd_alu: run Keccak-f[1600] using the Verilated ALU
// for every compute step, with the row state held in C++. Expect state[0] low32
// == 0xf64b9e07 for the test input s[i]=i*0x0123456789ABCDEF.
#include "Vcv32e40p_simd_alu.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstring>

typedef uint64_t u64;

static const u64 RC[24]={
0x1ULL,0x8082ULL,0x800000000000808AULL,0x8000000080008000ULL,0x808BULL,0x80000001ULL,
0x8000000080008081ULL,0x8000000000008009ULL,0x8AULL,0x88ULL,0x80008009ULL,0x8000000AULL,
0x8000808BULL,0x800000000000008BULL,0x8000000000008089ULL,0x8000000000008003ULL,
0x8000000000008002ULL,0x8000000000000080ULL,0x800AULL,0x800000008000000AULL,
0x8000000080008081ULL,0x8000000000008080ULL,0x80000001ULL,0x8000000080008008ULL};

// op codes (must match cv32e40p_pkg)
enum {XOR3=0, XOR2=1, THETAD=2, CHI=3, IOTA=4, RHOPI=5};

static Vcv32e40p_simd_alu* dut;

// set a 320-bit input (5 lanes) from u64[5]
static void setrow(VlWide<10>& sig, const u64 r[5]){
  for(int j=0;j<5;j++){ sig[2*j]=(uint32_t)r[j]; sig[2*j+1]=(uint32_t)(r[j]>>32); }
}
static void getres(u64 out[5]){
  for(int j=0;j<5;j++){ out[j]=((u64)dut->r_o[2*j+1]<<32)|(u64)dut->r_o[2*j]; }
}
// run one ALU op; a..e are rows (may be null), returns result in out
static void aluop(int op, int y, const u64 a[5], const u64 b[5], const u64 c[5],
                  const u64 d[5], const u64 e[5], u64 rc, u64 out[5]){
  u64 z[5]={0,0,0,0,0};
  dut->op_i=op; dut->rhopi_y_i=y; dut->round_const_i=rc;
  setrow(dut->a_i, a?a:z); setrow(dut->b_i, b?b:z); setrow(dut->c_i, c?c:z);
  setrow(dut->d_i, d?d:z); setrow(dut->e_i, e?e:z);
  dut->eval();
  getres(out);
}

int main(int argc,char**argv){
  Verilated::commandArgs(argc,argv);
  dut=new Vcv32e40p_simd_alu;

  u64 row[5][5];
  for(int y=0;y<5;y++) for(int x=0;x<5;x++) row[y][x]=(u64)(y*5+x)*0x0123456789ABCDEFULL;

  for(int r=0;r<24;r++){
    u64 t1[5],C[5],D[5],tmp[5];
    aluop(XOR3,0,row[0],row[1],row[2],0,0,0,t1);
    aluop(XOR3,0,t1,row[3],row[4],0,0,0,C);
    aluop(THETAD,0,C,0,0,0,0,0,D);
    for(int y=0;y<5;y++){ aluop(XOR2,0,row[y],D,0,0,0,0,tmp); memcpy(row[y],tmp,sizeof tmp); }
    u64 nrow[5][5];
    for(int Y=0;Y<5;Y++) aluop(RHOPI,Y,row[0],row[1],row[2],row[3],row[4],0,nrow[Y]);
    memcpy(row,nrow,sizeof row);
    for(int y=0;y<5;y++){ aluop(CHI,0,row[y],0,0,0,0,0,tmp); memcpy(row[y],tmp,sizeof tmp); }
    aluop(IOTA,0,row[0],0,0,0,0,RC[r],tmp); memcpy(row[0],tmp,sizeof tmp);
  }
  u64 s0=row[0][0];
  printf("ALU-unit-test state[0]=0x%016llx low32=0x%08x\n",(unsigned long long)s0,(unsigned)(s0&0xFFFFFFFF));
  printf("%s\n", ((s0&0xFFFFFFFF)==0xf64b9e07)?"PASS":"FAIL");
  delete dut;
  return ((s0&0xFFFFFFFF)==0xf64b9e07)?0:1;
}
