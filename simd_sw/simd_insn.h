#ifndef SIMD_INSN_H
#define SIMD_INSN_H
#include <stdint.h>

/* RVSLH custom SIMD instructions (CUSTOM_1, opcode 0x2b).
 * A SIMD register (SREG, 0..15) holds one Keccak row = 5 lanes x 64 bits.
 *
 * funct3 [14:12] selects the operation:
 *   0 XOR3   1 XOR2   2 THETAD   3 CHI   4 IOTA   5 RHOPI   6 G2S   7 S2G
 *
 * Compute field layout (funct3 0..5):
 *   dst sreg = [11:8]  srcA = [19:16]  srcB = [23:20]  srcC = [27:24]
 *   RHOPI dst row index Y = [18:16]    IOTA round index = [24:20]
 *
 * Move field layout:
 *   G2S: GPR rs1 = [19:15] (data), dst sreg = [11:8], lane = [27:25], hi = [28]
 *   S2G: GPR rd  = [11:7]  (dest), src sreg = [19:16], lane = [27:25], hi = [28]
 */

#define SIMD_XOR3(dst,a,b,c) \
  __asm__ volatile(".word %0" :: "i"( ((c)<<24)|((b)<<20)|((a)<<16)|(0<<12)|((dst)<<8)|0x2b ))

#define SIMD_XOR2(dst,a,b) \
  __asm__ volatile(".word %0" :: "i"( ((b)<<20)|((a)<<16)|(1<<12)|((dst)<<8)|0x2b ))

#define SIMD_THETAD(dst,a) \
  __asm__ volatile(".word %0" :: "i"( ((a)<<16)|(2<<12)|((dst)<<8)|0x2b ))

#define SIMD_CHI(dst,a) \
  __asm__ volatile(".word %0" :: "i"( ((a)<<16)|(3<<12)|((dst)<<8)|0x2b ))

#define SIMD_IOTA(dst,a,round) \
  __asm__ volatile(".word %0" :: "i"( ((round)<<20)|((a)<<16)|(4<<12)|((dst)<<8)|0x2b ))

#define SIMD_RHOPI(dst,Y) \
  __asm__ volatile(".word %0" :: "i"( ((Y)<<16)|(5<<12)|((dst)<<8)|0x2b ))

/* GPR -> SIMD RF word.  Data is pinned to t0 (x5); rs1 field = 5. */
#define SIMD_G2S(sreg,lane,hi,val) do { \
    register uint32_t __v asm("t0") = (val); \
    __asm__ volatile(".word %0" :: \
      "i"( ((hi)<<28)|((lane)<<25)|(5<<15)|(6<<12)|((sreg)<<8)|0x2b ), "r"(__v) ); \
  } while(0)

/* SIMD RF word -> GPR.  Result is pinned to t0 (x5); rd field = 5. */
#define SIMD_S2G(sreg,lane,hi,dst) do { \
    register uint32_t __r asm("t0"); \
    __asm__ volatile(".word %1" : "=r"(__r) : \
      "i"( ((hi)<<28)|((lane)<<25)|((sreg)<<16)|(7<<12)|(5<<7)|0x2b ) ); \
    (dst) = __r; \
  } while(0)

/* SIMD register names */
#define SREG0 0
#define SREG1 1
#define SREG2 2
#define SREG3 3
#define SREG4 4
#define SREG5 5
#define SREG6 6
#define SREG7 7
#define SREG8 8
#define SREG9 9
#define SREG10 10
#define SREG11 11
#define SREG12 12
#define SREG13 13
#define SREG14 14
#define SREG15 15

#endif /* SIMD_INSN_H */
