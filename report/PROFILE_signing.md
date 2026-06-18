# RVSLH — Signing-run cycle attribution (Amdahl headroom)

**Date:** 2026-06-10
**Core:** cv32e40p (RVSLH custom, RV32IMC, software Keccak — accelerator NOT engaged)
**Workload:** SLH-DSA / SPHINCS+-SHAKE-128f, THASH=simple (FIPS 205), `crypto_sign_signature`
**Method:** PC-sampled profiler. A debug `pc_id_o` tap (ID-stage PC) is sampled every
cycle in the Verilator TB and binned per ELF function; stall cycles correctly accrue to
the stalling instruction. Histogram → function → category via `analyze_prof.py`.
**Sample:** first 60,000,000 cycles of `sign()` (secret key precomputed on host and
embedded, so the core runs sign directly). Window = 2,923 of 105,937 hashes (2.8%);
all sign phases are thash-dominated so proportions are representative.

## Measured cycle attribution (SIGN)

| Category | cycles | share |
|---|---:|---:|
| **Keccak-f[1600] permute (HW target)** | 53,265,593 | **88.8 %** |
| SHAKE sponge glue (absorb/squeeze/pad) | 6,591,535 | 11.0 % |
| FORS orchestration | 7,408 | <0.1 % |
| Merkle / treehash | 5,403 | <0.1 % |
| ADRS address ops | 1,048 | <0.1 % |
| memory (memcpy/memset) | 126,242 | 0.2 % |
| byte/int utils + driver | 2,459 | <0.1 % |

"Permute (HW target)" = `KeccakF1600_StatePermute` (78.8 %) + `__lshrdi3`/`__ashldi3`
(10.0 %), the 64-bit lane-rotation emulation called from inside the permute on RV32.

**All SLH-DSA orchestration (FORS + WOTS + ADRS + tree + memory) ≈ 0.4 % combined.**
The software Keccak permute is so dominant that the hypertree/FORS bookkeeping is noise.
Keygen profiled identically (88.9 % permute), confirming the breakdown is a property of
the primitives, not the operation.

## Derived costs (this core, 1-cycle-latency memory model)

- cycles / Keccak-f permute call: **16,185** (function), **18,223** incl. shift helpers
- cycles / SHAKE256 (thash) call, all-in: **20,527**
- full 128f signature = 105,937 hashes → **≈ 2.17 billion cycles**
  - @105 MHz (routed Artix-7 ceiling): **≈ 20.7 s / signature** (software baseline)
  - @185 MHz (paper logic frontier): ≈ 11.8 s / signature
- Host cross-check: full sign = 105,937 permutes; keygen = 4,527 (sign/keygen = 23.4×).

## Amdahl analysis — HW Keccak accelerator (paper accelerates the permute only)

f_permute = 88.8 %. Speedup if the permute is sped up by factor S, rest unchanged:

| permute speedup S | overall speedup | post-accel non-permute share |
|---|---:|---:|
| 2× | 1.80× | 20 % |
| 5× | 3.45× | 39 % |
| 10× | 4.97× | 56 % |
| ∞ (permute free) | **8.91×** | 100 % |

**Ceiling for a permute-only accelerator ≈ 8.9× (~2.3 s/sig @105 MHz).** Beyond that the
**SHAKE sponge glue (the 11 %) becomes the bottleneck** — not the WOTS/FORS/ADRS
orchestration, which stays ~0 %.

## Implications for the "beyond-the-paper" thesis

1. The permute-only accelerator hits a hard ~8.9× Amdahl wall. To go further, move the
   **whole SHAKE256 (absorb + permute + squeeze) into HW**, not just the permute — that
   removes the 11 % that otherwise dominates post-acceleration.
2. The bigger lever is **batched / parallel permutes**: a full sign is 105,937 hashes with
   massive independent parallelism (35 WOTS chains/leaf, 8 leaves/subtree, 33 FORS trees
   all independent). Parallel permute engines beat the single-stream Amdahl ceiling.
3. A **WOTS⁺ chain sequencer** helps the *accelerated* system (keeps HW fed without a SW
   round-trip per hash), but it does **not** target SW orchestration overhead — that is
   already ~0 % in the SW baseline. Frame #1 as "feed/keep-busy", not "reduce overhead".
4. Acceleration-enabled size minimisation still holds: larger-w (smaller-signature)
   configs cost more hashes, and hashes are exactly what the accelerator makes cheap.

## Reproduce

```
cd verilator_tb
SRC=sign_only.c PARAMS=sphincs-shake-128f THASH=simple ./build_prof.sh   # build
./obj_dir_prof/sim_prof                                                   # run (60M cyc)
python3 analyze_prof.py                                                    # attribution
```

Artifacts: `sim_main_prof.cpp` (profiling TB + pipelined-OBI memory model),
`sign_only.c` / `sign_profile.c` (drivers), `startup_prof.S`, `analyze_prof.py`,
`build_prof.sh`. Debug tap added to RTL: `pc_id_o` on `cv32e40p_core`/`cv32e40p_top`
(observational; backups `*.sv.bak_prof`).

## Two TB bugs found and fixed (were masking incomplete runs)

1. **Reset drops the first fetched instruction.** The original startup's first instruction
   was the `lui` of the stack-pointer init, so `sp` was left ≈0 and every stack access
   spilled to negative/out-of-range addresses (silently dropped by the TB) → self-corruption.
   Fix: two leading NOPs in `startup_prof.S`. (Affects every existing test binary.)
2. **0-latency combinational memory violates OBI** (asserts `gnt`+`rvalid` same cycle),
   corrupting loads/fetches under heavy control flow → return-address corruption. Fix:
   pipelined OBI model (grant in request cycle, `rvalid` registered to the next, ≤1
   outstanding). This moved the first corruption from cycle 3,738 to ~184 M.

**Consequence:** the project "golden @60M = 0xc5d2d9106a1f437e" reference was a
*write-determinism snapshot of a never-completing keygen* (128f keygen needs ~180 M
cycles and the old TB crashed almost immediately) — it never represented a finished
keypair. A residual rare corruption (~1 per 184 M cycles, wild address loaded as a return
address) still exists under the fixed model and likely points to a corner case in the
custom SIMD-modified core or misaligned-access path — worth a follow-up.
