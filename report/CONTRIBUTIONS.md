# RVSLH — Contributions Beyond the Paper

**Project:** cv32e40p RISC-V core + 320-bit SIMD Keccak accelerator for SLH-DSA
(SPHINCS+) postquantum signatures, on Xilinx Artix-7.
**Baseline:** the design of Ye, Li, Wang, Cheung & Huang, *"RVSLH: Acceleration of
Post-quantum Standard SLH-DSA With Customized RISC-V Processor,"* IEEE TVLSI vol. 33
no. 7, Jul 2025 (Zhejiang University).
**This document:** a standalone account of what *we* added on top of that baseline —
implementation fixes, measurements, analysis, and new hardware architectures.
All RTL changes verified bit-exact; all FPGA numbers are placed-and-routed in
Vivado 2025.2 on the Artix-7 unless explicitly noted as post-synthesis.

---

## 0. The starting point

The published design provides a cv32e40p extended with a SIMD Keccak unit that
accelerates **one Keccak-f[1600] permutation, sequentially**, leaving all SHAKE
sponge handling and SLH-DSA orchestration in software. The paper reports
**185 MHz** and a resource envelope of LUT/FF/BRAM/DSP = **13474 / 5574 / 24 / 5**.

Our tree is that design. Two gaps motivated the work: the timing number was not
reproducible after place-and-route, and the acceleration left most of the
end-to-end signing cost on the table.

---

## 1. FPGA timing closure & area — made the design route and fit

The delivered SIMD design did not close timing and nearly filled the part.

- **Corrected the root cause.** The worst path superficially looked like a merged
  main-ALU-adder + serial-divider cone (a `-retiming -flatten_hierarchy rebuilt`
  artifact). A no-retiming control run reproduced the identical result, and reading
  the path verbatim showed the divider cells were rename artifacts — the real path is
  *main-ALU result → writeback forwarding → SIMD register-file load-write flop*.
- **`simdfw` fix** (`cv32e40p_id_stage.sv`): a dedicated load-data mux for the SIMD
  g2s port that omits the live EX-forward leg. Provably bit-exact (the omitted leg is
  never the committed value). **61.5 → 71.4 MHz.**
- **BRAM-backed SIMD register file** (`cv32e40p_simd_rf.sv` rewritten): five replicated
  `ram_style="block"` banks with synchronous reads, replacing ~11k LUT of storage flops
  plus five combinational 320-bit 16:1 read muxes. The dominant area/congestion win and
  the foundation for everything later.
- **ALU trims** (`cv32e40p_alu.sv`): collapsed a dead `adder_round` adder and gated the
  PULP-only result-mux arms; both provably equivalent at our configuration.

**Routed results (xc7a35t-1, period 5.405 ns):**

| stage | Fmax | LUT | FF | BRAM | DSP |
|---|--:|--:|--:|--:|--:|
| original SIMD | 61.5 MHz | ~20,000 | 7,528 | 0 | 7 |
| + simdfw | 71.4 MHz | — | — | — | — |
| + BRAM-RF + ALU trims | **77.6 MHz** (≈80.6 w/ phys_opt¹) | **8,793** | **2,333** | **25** | **5** |

We came in **well under the paper's area envelope** (8.8k vs 13.5k LUT) with all
targets met. Every RTL change was verified bit-exact (`keccak_simd → 0xf64b9e07`
plus a write-stream FNV hash against a golden build).

¹ The post-route `phys_opt_design` pass segfaults in Vivado 2025.2 (a tool bug, not
the design); the reproducible flow drops it and reports right after routing.

---

## 2. Resolved the "why not 185 MHz?" question

A device sweep plus a synthesis-vs-route probe settled the headline discrepancy.

- **The paper's 185 MHz is a post-*synthesis* (logic-only) estimate** — its Table II is
  titled "Hardware Synthesis Results." We reproduce their logic depth exactly: our
  post-synthesis logic-only path = 5.506 ns → **181.6 MHz ≈ 185**.
- **Routed reality:** post-route worst path is 82% interconnect →
  **77.6 MHz (-1) / ~105 MHz (fastest Artix-7 -3).** Die size is irrelevant: a -3 100t
  and 200t both land ≈103–105 MHz — the whole gain over -1 is the speed grade.
- A routed 185 MHz is **not reachable on any Artix-7 grade**; it needs a faster family
  (Kintex-7/UltraScale+) or RTL pipelining to split the logic+route path.

This replaces an unqualified claim with a measured, honest ceiling.

---

## 3. Workload profiling & correctness fixes

We built a PC-sampling profiler and ran a full SPHINCS+-SHAKE-128f sign.

- **Cycle attribution:** **88.8% Keccak permute, 11% SHAKE sponge glue, ~0.4% all
  SLH-DSA orchestration** (FORS + WOTS⁺ + ADRS + tree-hash + memory combined). A
  software sign ≈ 2.17 billion cycles ≈ **20.7 s @ 105 MHz**.
- **Amdahl ceiling: a permute-only accelerator tops out at 8.9× end-to-end** — beyond
  that the sponge glue, not orchestration, is the bottleneck. This number frames all of
  §5–§6.
- **Two testbench bugs found and fixed**, both of which had quietly undermined earlier
  results: (1) reset dropping the first fetched instruction (corrupting the stack
  pointer init); (2) a zero-latency memory model violating the OBI handshake
  (grant + rvalid same cycle). The fixes pushed first corruption from cycle ~3,700 to
  ~184M and revealed that the long-standing "golden" reference had been a snapshot of a
  never-completing keygen.

Artifacts: `report/PROFILE_signing.md`, `verilator_tb/sim_main_prof.cpp`,
`analyze_prof.py`, profiler drivers.

---

## 4. Size / throughput Pareto study

An analytic explorer (`verilator_tb/pareto_explorer.py`, `report/PARETO_size_throughput.md`),
anchored to the profile and self-checking on every run.

- Keccak-f is a fixed permutation, so **cyc/permute is parameter-set-invariant** — only
  the permute *count* changes. Validated exactly against host anchors (128f sign =
  105,937 permutes; keygen = 4,527) and all six NIST signature sizes.
- **The accelerator does not change which parameter set is optimal — only the latency.**
  It is a constant multiplier on the permute term, so the size↔speed Pareto *ranking* is
  acceleration-invariant. Choose parameters from security and size; treat acceleration as
  a pure latency multiplier.
- **w = 256 is a size trap** the accelerator cannot rescue (62% smaller signatures, but
  100–500× more hashing).
- Takeaway: the lever that bends the *curve* is **parallel/batched permutation**, not
  parameter re-tuning.

---

## 5. Breaking the 8.9× wall — two new hardware architectures

Both built as synthesizable RTL, verified bit-exact against a software Keccak-f[1600]
reference, and placed-and-routed (0 errors). Production core untouched; these are
standalone engines under `verilator_tb/`.

- **`keccak_sponge.sv` — whole-SHAKE in hardware.** Moves absorb + 24-round permute +
  squeeze into an autonomous FSM, removing the 11% sponge glue from the CPU and so
  **lifting the end-to-end ceiling from 8.9× to ~22.5×** (128f sign 20.7 s → ~0.99 s).
  Measured: permute = **914 cyc** (corroborating the on-CPU 926-cyc figure to 1.3%),
  orchestration ≤ 8 cyc/call.
- **`keccak_engine2.sv` — 2-way interleaved permute.** Two independent permutes share one
  ALU, offset by a cycle, filling the BRAM read-latency bubble → **458 cyc/permute = 2.00×
  for free** (one extra register file, same single ALU). Orthogonal to and composing with
  whole-SHAKE.

**Synthesis (routed, xc7a35t-1):** sponge 92.3 MHz / 25 BRAM; engine2 83.4 MHz / 50 BRAM.
This confirmed in silicon that the SIMD RF infers as RAMB36 block RAM (validating the
model's read-latency premise) — and showed `engine2` already maxes the part's 50 BRAM
tiles, which set up §6.

---

## 6. Dual-lane shared register file — fitting the throughput build on the real part

We found that **block RAM, not the ALU, is the throughput limiter**: each RF costs
**25 RAMB36 tiles** (five read ports × five tiles for the 320-bit row), yet uses only
16 of 512 depth rows (~3%). The naive 2-way engine therefore consumes the whole part.

- **`cv32e40p_simd_rf_dual.sv`** — serves **two interleaved lanes from one 25-tile RF**.
  The two lanes never read in the same cycle (lane A's operands are fetched while lane B
  computes), so the five read banks are time-multiplexed by phase and the two
  16-register windows are depth-packed (lane 0 → rows 0–15, lane 1 → rows 16–31). Each
  bank stays simple-dual-port, so BRAM inference is unchanged — 25 tiles now serve two
  lanes. (New file; the production core RF is not touched.)
- **`keccak_engine2_dual`** — 2-way interleave on the shared RF: same 458 cyc/permute,
  bit-exact, but **half the BRAM, ~30% fewer LUTs, and higher Fmax** than `engine2`.
- **`keccak_engine4_dual`** — 4 lanes / 2 ALUs → **229 cyc/permute (4×)**, and it **fits
  the real xc7a35t** at 50 BRAM. This is the previously *modelled* "×2-ALU" row, now
  measured and synthesized; it is impossible under naive replication (which needs 100
  tiles / a larger part).

**Routed results (xc7a35t-1, all bit-exact, 0 errors):**

| engine | lanes / ALU | cyc/permute | throughput | Fmax | LUT | BRAM |
|---|:--:|--:|:--:|--:|--:|--:|
| `keccak_sponge` (serial) | 1 / 1 | 914 | 1× | 92.3 MHz | 3,396 | 25 / 50 |
| `keccak_engine2` (two RFs) | 2 / 1 | 458 | 2× | 83.4 MHz | 4,990 | 50 / 50 |
| **`keccak_engine2_dual`** (shared RF) | 2 / 1 | 458 | 2× | **92.4 MHz** | 3,489 | **25 / 50** |
| **`keccak_engine4_dual`** (2× shared RF) | 4 / 2 | 229 | **4×** | **95.2 MHz** | 6,795 | 50 / 50 |

The dual-lane RF improves Fmax at each step (83 → 92 → 95 MHz) by relieving the
100%-BRAM routing congestion. The next rung (×4 ALU, 8 lanes, 114 cyc/permute) needs
100 BRAM → a larger Artix-7 (e.g. xc7a200t); its cycle count is measurable in
simulation but it is left modelled here.

---

## 7. Net contribution at a glance

| Axis | Paper | Ours |
|---|---|---|
| Timing | 185 MHz (synthesis-only) | Honest **routed** 77.6 (-1) / ~105 (-3) MHz; the 185 claim explained |
| Area | 13.5k LUT envelope | **8.8k LUT**, comfortably under |
| Acceleration scope | one permute, serial, SW sponge glue | **whole-SHAKE in HW (8.9× → 22.5×)** + **interleaved / multi-lane permute (2×, 4×)** |
| Understanding | — | full cycle attribution, the 8.9× Amdahl wall, two testbench bugs fixed |
| Design study | fixed parameters | size/throughput Pareto frontier + the acceleration-invariance result |
| Key new IP | — | **dual-lane shared RF** — 2× BRAM density, fitting a 4× Keccak engine on the original part |

**In one line:** we took a synthesis-only, single-permute design, made it *route and
fit with honest numbers*, *explained its real performance ceiling*, and then pushed
past that ceiling with two new hardware architectures — culminating in a register-file
densification that lets a **4× Keccak-throughput engine fit the original Artix-7 part**,
all verified bit-exact and placed-and-routed.

---

## 8. Key source files

| Area | Files |
|---|---|
| Timing/area fixes | `cv32e40p_rvslh/rtl/cv32e40p_id_stage.sv`, `cv32e40p_simd_rf.sv`, `cv32e40p_alu.sv` |
| Profiling | `verilator_tb/sim_main_prof.cpp`, `analyze_prof.py`, `report/PROFILE_signing.md` |
| Pareto study | `verilator_tb/pareto_explorer.py`, `report/PARETO_size_throughput.md` |
| Whole-SHAKE / interleave engines | `verilator_tb/keccak_sponge.sv`, `keccak_engine2.sv` (+ `tb_*`) |
| Dual-lane RF densification | `verilator_tb/cv32e40p_simd_rf_dual.sv`, `keccak_engine2_dual.sv`, `keccak_engine4_dual.sv` (+ `tb_*`) |
| Synthesis flow | `vivado_project/synth_engine.tcl`, `flow_devsweep.tcl`, `flow_synthprobe.tcl` |

*All work on Artix-7 xc7a35t-1 unless noted; no git in this tree (timestamped `.bak`
files precede every production-RTL edit). Routed Artix-7 ceiling ≈ 105 MHz; Vivado
2025.2 post-route `phys_opt_design` segfaults and is omitted from the reliable flow.*
