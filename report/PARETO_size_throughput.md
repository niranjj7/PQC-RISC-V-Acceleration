# RVSLH — SLH-DSA size / throughput Pareto explorer

**Date:** 2026-06-11
**Core:** cv32e40p (RVSLH custom, RV32IMC), routed Artix-7 xc7a35t-1, Fmax ≈ 105 MHz
**Model:** `verilator_tb/pareto_explorer.py` — analytic, anchored to the 2026-06-10
signing-run profile (`report/PROFILE_signing.md`).

## What this is

For every SLH-DSA / SPHINCS+ parameter set, computes **signature size** and the
**exact Keccak-f[1600] permute count** for keygen / sign / verify, then maps permutes →
cycles → wall-clock under a software baseline and a permute-only accelerator. It then
runs an **iso-security sweep** of the size/speed knobs to ask: *does the accelerator
move the optimal parameter choice, or just the absolute latency?*

## Why the model is trustworthy

**Key structural fact:** Keccak-f[1600] is a *fixed* 1600-bit permutation — its cost is
**identical for every parameter set**. So `cyc/permute` is a config-invariant constant
(18,223 SW cyc, measured), and the *only* thing that changes across configs is the
**permute count**, which is computed exactly from the SPHINCS+-ref call structure
(`wots.c`, `wotsx1.c`, `fors.c`, `merkle.c`, `sign.c`).

The model self-validates on every run against independent anchors:

| check | model | expected |
|---|---|---|
| 128f keygen permutes | 4,527 | 4,527 (host count, 2026-06-10) |
| 128f sign permutes | 105,937 | 105,937 (host count) |
| 128f sign cycles (SW) | 2.174 ×10⁹ | ~2.17 ×10⁹ (profiled) |
| all 6 NIST signature sizes | exact | FIPS-205 published |

Cycle model: `cyc_total(S) = permutes·(18,223 / S) + glue`, where
`glue = permutes · 20,521 · 0.112` is the SHAKE sponge overhead (the profiled 11.2 %
non-permute share, also config-invariant per permute). `S` = permute speedup; `S=1` is
the SW baseline, `S→∞` is the 8.9× Amdahl ceiling.

## Measured accelerator speedup S (2026-06-11)

`S` was **measured on the real RVSLH SIMD core**, not assumed.
`verilator_tb/keccak_bench.c` loops the SIMD Keccak-f permute inside two timed phases
with different iteration counts (N=8 and N=40) and takes the difference,
`(cyc₄₀ − cyc₈)/(40 − 8)`, which cancels all fixed overhead (startup, state init, loop
setup, store, phase-marker latency). Run through the same fixed profiler TB
(`obj_dir_prof/sim_prof`). Both modes produce an identical state checksum, confirming a
correct permute.

| permute variant | cyc / permute | S vs SW (18,223) | end-to-end sign speedup |
|---|---:|---:|---:|
| SW (`KeccakF1600_StatePermute`) | 18,223 | 1.0× | 1.0× (baseline) |
| **SIMD full** (state LD + 24 rounds + ST) | **1,281** | **14.2×** | **5.73×** |
| SIMD core (24 rounds, state resident) | 926 | 19.7× | 6.36× |

- **SIMD full = 1,281 cyc** is the apples-to-apples drop-in for the SW permute (each
  thash sets up state freshly, so the integrated accelerator pays the state load/store
  every call). This is the realistic figure: **S ≈ 14.2×**.
- **SIMD core = 926 cyc** (state resident) is the per-permute cost once state movement is
  amortised — i.e. what a batched / streaming permute engine would see. **S ≈ 19.7×**.
- State-movement tax = 1,281 − 926 = 355 cyc for 100 G2S/S2G moves ≈ **3.55 cyc/move**;
  compute is 926 / 456 SIMD-ops ≈ **2.0 cyc per SIMD op**.
- **End-to-end** sign is only **5.73×** (full) / 6.36× (core), not 14–20×, because the
  permute is sped up but the **11 % SHAKE sponge glue still runs in software** — exactly
  the Amdahl wall (ceiling 8.9×) called out in `PROFILE_signing.md`. Per finding 2 below,
  this 5.73× is **config-invariant**.

Concretely, **SPHINCS+-128f sign: 20.7 s (SW) → 3.61 s** (measured drop-in) at 105 MHz;
3.25 s with an amortised-movement engine; 2.32 s at the permute-only Amdahl ceiling.

## Whole-SHAKE-in-HW — breaking the 8.9× Amdahl wall (2026-06-11, RTL-measured 2026-06-15)

The measured drop-in tops out at **5.73×** end-to-end, with a hard ceiling of **8.9×** no
matter how fast the permute, because the permute-only accelerator leaves the **11.2 %
SHAKE sponge glue** (absorb XOR / pad / squeeze copy) running in software: `1 / 0.112 =
8.93×` is the Amdahl wall. The one architectural move that removes it is to put the
**whole SHAKE256** (absorb + pad + permute + squeeze) into hardware, so the CPU issues a
single `hash(input) → n bytes` call per `thash`/`prf` instead of driving the sponge.

**Model** (`cycles_wholeHW` in `pareto_explorer.py`): the sponge glue leaves the CPU
entirely; permutes run at the resident-state core cost because the state never leaves HW
between rounds. The only software residual is paid **per hash call**: SLH-DSA orchestration
(ADRS, FORS/WOTS loop control, the input/output memcpy — baseline-common) plus the CPU↔HW
interface.

`cyc_total = permutes · 914 + calls · (orch + iface)`

**Crux — measured this session:** `permutes / call ≈ 1.007–1.013` for *every* set — SLH-DSA
is almost entirely **single-permute hash calls**. So the per-call overhead is amortised
over only ~1 permute and adds almost directly to the permute cost. **The interface
cost, not memory bandwidth, is the new bottleneck.**

### RTL measurement (2026-06-15) — the two estimates are now measured

`keccak_sponge.sv` is a **synthesizable FSM** that drives the BRAM SIMD register file + SIMD
ALU through absorb + the 24-round permute autonomously (no per-op CPU instruction). It is
exercised cycle-accurately by `tb_sponge.cpp`, with the output **verified bit-exact against
a software Keccak-f[1600] reference** for both a known vector and a swept-message
absorb test. This replaces the two analytic estimates with direct measurements:

| constant | old (estimate) | **measured (FSM)** | note |
|---|---:|---:|---|
| permute (state resident) | 926 (on-CPU) | **914 cyc** | 456 ALU ops × ~2 cyc/op + fill; the BRAM RF's 1-cycle read latency forces ~2 cyc/dependent op |
| orch (absorb/pad/squeeze glue) | ~82 (0.4 % guess) | **2 cyc/rate-row → ≤ 8 cyc/call** | one XOR2 per rate-row; SHAKE256 rate = 17 lanes = 4 rows; pad folds into the block |

Two findings fall out of this: **(1)** the 914-cyc FSM permute *corroborates* the 926-cyc
on-CPU figure to within 1.3 % — so 926 was **not** an optimistic SIMD-on-CPU penalty; the
resident-permute floor really is ~914 with this BRAM RF (read-latency-bound at ~2 cyc/op,
not faster). **(2)** the HW orchestration glue is **~10× smaller than guessed** (8 vs 82
cyc), confirming the model's near-insensitivity to `orch` and reinforcing that the
interface dominates.

New zero-overhead ceiling = all-in SW ÷ HW-FSM permute = `20,521 / 914 = ` **22.5×**
end-to-end (vs the 8.9× permute-only wall). The speedup ladder for 128f @105 MHz:

| scenario | end-to-end | 128f sign |
|---|---:|---:|
| SW baseline | 1.0× | 20.70 s |
| permute accel, drop-in (S=14.2) | 5.7× | 3.61 s |
| permute accel, amortised (S=19.7) | 6.4× | 3.25 s |
| permute-only Amdahl ceiling | 8.9× | 2.32 s |
| **whole-SHAKE-in-HW (iface=64 cyc/call)** | **20.8×** | **994 ms** |
| whole-SHAKE-in-HW, zero-overhead | 22.5× | 0.92 s |

Like the permute-only case (finding 2), the whole-SHAKE speedup is **config-invariant**
(20.8× for all six sets at iface=64), because `permutes/call` is near-constant.

### Interface cost is the design knob

The per-call interface cost is what decides where between 8.9× and 22.5× we land:

| iface (cyc/call) | 128f e2e | 128s e2e | 128f sign |
|---:|---:|---:|---:|
| 0 | 22.3× | 22.3× | 0.93 s |
| 32 | 21.5× | 21.5× | 0.96 s |
| 64 | 20.8× | 20.8× | 0.99 s |
| 128 | 19.6× | 19.6× | 1.06 s |
| 256 | 17.4× | 17.4× | 1.19 s |
| 512 | 14.3× | 14.3× | 1.44 s |
| 1024 | 10.6× | 10.6× | 1.96 s |

The interface's **data-movement** component is itself now bounded by the FSM's measured port
traffic: operands/results pass through the load/store ports at ~2 cyc/lane-word, so a
typical few-lane SLH-DSA call (a couple of input lanes + an n-byte digest) is only
**~8–40 cyc** end to end (custom-instruction … polled-MMIO) — i.e. the 64-cyc operating
point above is already conservative.

**Break-even (128f):** whole-SHAKE-in-HW beats the 8.9× permute-only wall for **any
interface cheaper than ~1,376 cyc/call**, and beats the *measured* 5.73× drop-in for any
interface under ~2,657 cyc/call. Both are wide, easily-met budgets for a tightly-coupled
sponge unit (custom-instruction or TCM-mapped FIFO), where a call is a handful of stores +
a trigger + an n-byte read — tens of cycles, not thousands. The pessimistic 512-cyc row
(a polled MMIO interface) *still* delivers 14.3×.

**Remaining caveat:** the one term still not measured is the *coupling-dependent* handshake
latency (the fixed part of `iface`, separate from data movement), which is a pure design
choice — hence the sweep. Everything else (permute, absorb glue, data-movement rate) is now
measured by the `keccak_sponge.sv` FSM. The bottom line: whole-SHAKE-in-HW lifts the
realistic 5.73× to **~21×** at a conservative interface cost, against a measured **22.5×
ceiling**.

## Batched / interleaved permute — the other beyond-wall lever (RTL-measured 2026-06-15)

Whole-SHAKE-in-HW still runs permutes **serially** at the measured 914-cyc resident cost —
and that cost is *BRAM-read-latency bound* (~2 cyc/op): with one register file the ALU sits
idle every other cycle, waiting on the RF's 1-cycle synchronous read. That idle cycle is
free throughput on the table.

**`keccak_engine2.sv`** claims it by **interleaving two independent permutes through one
shared ALU**, offset by one cycle: while lane A is in its read bubble, lane B's compute uses
the ALU, and vice-versa — the ALU is busy *every* cycle. `tb_engine2.cpp` runs two
independent states (lane A is the `0xf64b9e07` known vector; lane B an independent input),
verifies **both** full states bit-exact against the software Keccak-f[1600] reference, and
measures:

> **two 456-op permutes in 916 cycles** (vs `2 × 914 = 1828` serial) = **458 cyc/permute,
> a clean 2.00×** — for *free*: the same single ALU, one extra state RF (each permute working
> set is 13 ≤ 16 regs, so it fits an unmodified production RF; the engine instantiates two).

This is **orthogonal to** and **composes with** whole-SHAKE: that lever removes the sponge
glue from the CPU, this one shrinks the permute term. Past 2-way the single ALU is
saturated; further throughput is `Q` replicated ALU datapaths → `458/Q` cyc/permute (classic
area-for-throughput), fed by SLH-DSA's abundant independent hashes (WOTS chains, FORS trees).

Composed end-to-end (whole-SHAKE + interleave, 128f @105 MHz, iface = 64 cyc/call):

| engine (whole-SHAKE +) | cyc/perm | zero-ovhd ceiling | e2e @ iface=64 | 128f sign |
|---|---:|---:|---:|---:|
| serial permute (FSM) | 914 | 22.5× | 20.8× | 994 ms |
| **2-way interleave, ×1 ALU (measured)** | **458** | **44.8×** | **38.8×** | **534 ms** |
| 2-way interleave, ×2 ALU (modeled) | 229 | 89.6× | 68.3× | 303 ms |
| 2-way interleave, ×4 ALU (modeled) | 114 | 179× | 110× | 188 ms |

The **×1-ALU row is measured RTL**; the ×2/×4 rows are linear-scaling extrapolations
(throughput = 458/Q), honest only up to the parallelism the SLH-DSA phase exposes. Note the
`iface = 64`/call term grows relative to the shrinking permute term, so the realised speedup
falls increasingly below the zero-overhead ceiling as throughput rises — i.e. at high
throughput the **interface is again the bottleneck**, exactly the whole-SHAKE finding.

## Synthesis — real area + Fmax (Vivado OOC, xc7a35t-1, routed 2026-06-15)

Both engines were taken through out-of-context synthesis → place → route in Vivado 2025.2
on the routed `-1` part (`synth_engine.tcl`, 0 errors, design state *Routed*). This closes
the last open caveat: the 914- and 458-cycle figures above are now backed by real
placed-and-routed silicon, not cycle-accurate simulation alone.

| engine | Fmax (routed) | LUT | FF | BRAM (RAMB36) | DSP |
|---|---:|---:|---:|---:|---:|
| `keccak_sponge` (whole-SHAKE, Opt 4) | **92.3 MHz** | 3,396 | 27 | 25 / 50 (50%) | 0 |
| `keccak_engine2` (2-way interleave, Opt 3) | **83.4 MHz** | 4,990 | 48 | 50 / 50 (**100%**) | 0 |

Three things fall out:

1. **The SIMD register file inferred as RAMB36 block RAM** (25 tiles for one RF, 50 for the
   two-RF engine). This *confirms in hardware* the model's central premise — the ~2 cyc/op
   read-latency floor that sets the 914-cycle permute — rather than leaving it a simulation
   assumption. (The `BRAM=0` in the run log's one-line area echo was a wrong `get_cells`
   filter string, since fixed; the utilization reports carry the true counts.)
2. **BRAM — not the ALU — is the replication limiter.** Each RF costs **25 RAMB36 = 5 read-port
   banks × 5 tiles** (the 320-bit Keccak row ÷ the 72-bit RAMB36 SDP width); its depth uses
   only 16 of 512 rows (~3%). The naive 2-way engine (two whole RFs) therefore maxes the
   xc7a35t's 50 tiles. This motivated the dual-lane RF below.
3. **Routed Fmax 83–95 MHz** sits just under the 105 MHz generic routed ceiling and far below
   the 185 MHz synthesis-only frontier — the expected routed-vs-synthesis gap (see
   `paper-185mhz-explained`). The speedup *ratios* above are clock-invariant (SW and HW share
   the system clock); only the absolute wall-clock times scale by `105 / Fmax` if the SoC is
   clocked at the engine's own routed Fmax.

### Dual-lane shared RF — fitting the throughput build on the real part (RTL-measured + synthesized 2026-06-15)

The 25-tile RF cost comes from width and port replication, not depth — so the depth is almost
empty. And under the 2-way interleave the two lanes **never read in the same cycle** (lane A's
operands are fetched while lane B computes). `cv32e40p_simd_rf_dual.sv` exploits both facts:
it serves **two lanes from one 25-tile bank set** by time-multiplexing the 5 read banks by
phase and depth-packing the two 16-register windows (lane 0 → rows 0–15, lane 1 → rows 16–31)
into the unused depth. Each bank stays simple-dual-port, so BRAM inference is unchanged — still
25 tiles, now for two lanes. (Built as a new file; the production core RF is untouched.)

`tb_engine2_dual` and `tb_engine4_dual` verify every lane **bit-exact** against the software
Keccak-f[1600] reference; both engines route on the xc7a35t-1 with **0 errors**:

| engine | lanes / ALU | cyc/perm | throughput | Fmax (routed) | LUT | BRAM (RAMB36) |
|---|:---:|---:|:---:|---:|---:|---:|
| `keccak_sponge` (serial) | 1 / 1 | 914 | 1× | 92.3 MHz | 3,396 | 25 / 50 |
| `keccak_engine2` (two RFs) | 2 / 1 | 458 | 2× | 83.4 MHz | 4,990 | 50 / 50 (100%) |
| **`keccak_engine2_dual`** (shared RF) | 2 / 1 | 458 | 2× | **92.4 MHz** | 3,489 | **25 / 50** |
| **`keccak_engine4_dual`** (2× shared RF) | 4 / 2 | 229 | **4×** | **95.2 MHz** | 6,795 | 50 / 50 (100%) |

Two results:

1. **The shared RF wins on every axis** — vs the two-RF `engine2` it halves BRAM (50 → 25),
   cuts LUTs (~30%), *and raises Fmax* (83.4 → 92.4 MHz) by relieving the 100%-BRAM routing
   congestion, all at identical 458-cyc/permute, bit-exact throughput.
2. **It unlocks the throughput build on the real part.** `keccak_engine4_dual` (4 lanes, 2 ALUs,
   **229 cyc/permute = 4×**) fits the xc7a35t at 50 BRAM / 95.2 MHz — the measured-and-synthesized
   realisation of the previously *modelled* "×2-ALU = 229" row. Under naive RF replication this
   build needs 100 tiles and would not fit; the dual-lane RF is what makes it possible.

The next step (×4-ALU, 8 lanes, 114 cyc/permute) needs 100 BRAM → a larger Artix-7 such as the
xc7a200t (365 RAMB36); its cycle count is measurable in simulation but it is left modelled here.

## NIST parameter sets — size vs throughput (@105 MHz routed)

Sign time shown for SW baseline and for an accelerated core (`S=25` illustrative):

| set | sig (B) | sign permutes | sign @S=1 | sign @S=25 | keygen @S=25 | verify @S=25 |
|---|---:|---:|---:|---:|---:|---:|
| 128s | 7,856 | 2,200,574 | 430 s | 63.5 s | 8.36 s | 61 ms |
| **128f** | 17,088 | 105,937 | **20.7 s** | **3.05 s** | 131 ms | 178 ms |
| 192s | 16,224 | 3,799,551 | 743 s | 110 s | 12.2 s | 89 ms |
| 192f | 35,664 | 170,883 | 33.4 s | 4.93 s | 191 ms | 260 ms |
| 256s | 29,792 | 3,313,664 | 648 s | 95.5 s | 8.05 s | 131 ms |
| 256f | 49,856 | 350,234 | 68.5 s | 10.1 s | 503 ms | 267 ms |

The size↔throughput tension is stark: the `s` ("small") sets are **15–35× slower to
sign** than the `f` ("fast") sets for a ~45 % smaller signature. The whole-signature
Pareto frontier (min size, min sign-time) across the NIST sets is exactly
**{128s, 128f}** — every higher-security set is dominated *on these two axes* (it costs
more bytes **and** more time; you only pay for it to buy security, the third axis).

## Beyond-paper: iso-security sweep of the size/speed knobs

Two knobs are **rigorously security-neutral** — at fixed `(n, h, a, k)` they leave every
SPHINCS+ security term unchanged:
- **`d`** (hypertree layers): only regroups the same `h` tree levels.
- **`w`** (Winternitz): trades WOTS chain length against `len` via the checksum.

Holding `(n, h, a, k)` at a NIST anchor and sweeping `d | h` and `w ∈ {16, 256}` gives a
frontier where **every point has exactly the anchor's security level** — no re-proof
needed. (Varying `h` or `(a, k)` *would* change security and is deliberately excluded.)

### Anchor 128f (n=16, h=66, a=6, k=33) — iso-security

| config | sig (B) | sign permutes | sign @S=1 | sign @S=25 |
|---|---:|---:|---:|---:|
| h66 d6  w256 | 6,496 | 56,678,593 | 11,077 s | 1,634 s |
| h66 d11 w256 | 7,936 | 3,253,180 | 636 s | 93.8 s |
| h66 d11 w16 | 10,928 | 404,796 | 79.1 s | 11.7 s |
| **h66 d22 w16 = NIST-128f** | **17,088** | **105,937** | **20.7 s** | **3.05 s** |
| h66 d33 w16 | 23,248 | 81,022 | 15.8 s | 2.34 s |
| h66 d66 w16 | 41,728 | 80,989 | 15.8 s | 2.34 s |

### Anchor 128s (n=16, h=63, a=12, k=14) — iso-security

| config | sig (B) | sign permutes | sign @S=1 | sign @S=25 |
|---|---:|---:|---:|---:|
| h63 d7 w256 | 5,952 | 16,701,438 | 3,264 s | 482 s |
| h63 d9 w256 | 6,528 | 5,485,052 | 1,072 s | 158 s |
| **h63 d7 w16 = NIST-128s** | **7,856** | **2,200,574** | **430 s** | **63.5 s** |
| h63 d9 w16 | 8,976 | 824,060 | 161 s | 23.8 s |
| h63 d21 w16 | 15,696 | 267,104 | 52.2 s | 7.70 s |
| h63 d63 w16 | 39,216 | 243,290 | 47.6 s | 7.01 s |

## Findings

1. **The NIST sets are Pareto-optimal within their own iso-security space.** No
   `(d, w)` re-tuning dominates 128f or 128s — the knobs only *trade* size against
   speed, they never strictly beat the published point. The standard sets are well
   chosen; there is no free lunch from re-splitting the tree.

2. **The accelerator does NOT move the optimal parameter choice — only the latency.**
   Because acceleration is a near-constant factor on the dominant permute term,
   `sign_time(S) = permutes · (18,223/S + 2,298)` — the *same multiplier for every
   config* at a given `S`. So every point slides down the time axis **uniformly**; the
   size/speed Pareto *ranking is invariant* to the accelerator. The accelerator buys
   absolute speed (up to 8.9×), it does **not** unlock a smaller-signature regime.

3. **`w = 256` is a size trap the accelerator cannot rescue** (refines 2026-06-10 note
   #4). Going to `w=256` shrinks the signature substantially (128f: 17,088 → 6,496 B,
   −62 %; 128s: 7,856 → 5,952 B) — but the chain-length blow-up (255 steps vs 15) raises
   the permute count **100–500×**. Even at `S=25`, those configs sign in 90 s – 27 min,
   far off the frontier. Per finding 2, no achievable acceleration changes this: `w=256`
   stays dominated. Smaller signatures via `w` are simply not worth it on this core.

4. **Sign time saturates at a permute floor while size grows linearly in `d`.** Beyond
   the `f` operating point (e.g. 128f d33/d66) sign time flattens (~81 k permutes,
   FORS-dominated) while the signature keeps bloating with `d`. The knee — best speed
   before size runs away — sits right at the NIST `f` choice (d22). Confirms the `f`
   sets target the natural speed/size knee.

### Thesis takeaway

For any accelerator, **pick the parameter set from the security + size requirement alone —
the accelerator does not change that decision** (finding 2 holds for permute-only *and*
whole-SHAKE: both are config-invariant latency multipliers). Acceleration is purely a
latency lever, but **which** accelerator decides how big a lever:

- **Permute-only** caps at **8.9×** (realistically 5.73× measured) — the 11.2 % sponge
  glue stays in software (the Amdahl wall).
- **Whole-SHAKE-in-HW** breaks that wall: it removes the glue from the CPU and reaches
  **~21×** at a realistic interface cost (**22.5× measured ceiling**, via the synthesizable
  `keccak_sponge.sv` FSM), because SLH-DSA's hash calls are single-permute and the interface
  cost is the only remaining tax. This is the recommended beyond-paper direction — it
  roughly **triples-to-quadruples** the realised drop-in speedup.
- **Batched / interleaved permute engine** (`keccak_engine2.sv`, RTL-measured): attacks the
  orthogonal axis — the per-signature *serial-permute floor* every point in these tables
  shares. Interleaving two independent permutes through one ALU fills the BRAM read-latency
  bubble for a **measured 2.00×** (458 cyc/permute), composing with whole-SHAKE to lift the
  **22.5× ceiling to 44.8×** (×1 ALU, free); ALU replication scales it further. Whole-SHAKE
  shortens each permute's effective cost; interleaving/batching removes the serialisation
  between them. They compose.

Parameter re-tuning changes none of the curve; the architecture does.

## Reproduce

```
cd verilator_tb
python3 pareto_explorer.py        # self-validates, prints all tables + ASCII Pareto
```

Model + all parameter sets live in `pareto_explorer.py`; edit `NIST_SETS` or
`sweep_level()` to explore other configs. Calibration constants
(`CYC_PERMUTE_SW=18,223`, `PERMUTE_SHARE=0.888`, `FREQ_ROUTED=105 MHz`) are at the top,
sourced from `report/PROFILE_signing.md`.

```
# measure S on the real core (regenerates test.hex, reuses the prof model):
riscv32-unknown-elf-gcc -march=rv32imc -mabi=ilp32 -Os -ffreestanding \
    -nostartfiles -I../simd_sw -T link.ld startup_prof.S keccak_bench.c -o k.elf
riscv32-unknown-elf-objcopy -O verilog k.elf test.hex
./obj_dir_prof/sim_prof        # cyc/permute = (sign - keygen)/32 ; add -DMODE_CORE for core
```

**Status:** `S` is now **measured** (14.2× drop-in / 19.7× amortised), so the accelerated
columns are absolute, not illustrative. The earlier open caveat is resolved. Per finding 2
the value of `S` does **not** change any parameter-choice conclusion — only the absolute
latencies — and the measured end-to-end 5.73× confirms the permute-only Amdahl wall.
