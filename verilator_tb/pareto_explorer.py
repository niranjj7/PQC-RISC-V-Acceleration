#!/usr/bin/env python3
"""
RVSLH size / throughput Pareto explorer for SLH-DSA (SPHINCS+).

Anchored to the 2026-06-10 signing-run profile:
  - Keccak-f[1600] is a FIXED 1600-bit permutation: its cost is identical for
    every SPHINCS+ parameter set.  The only thing that varies across configs is
    the PERMUTE COUNT, which this script computes exactly from the FIPS-205 /
    SPHINCS+-ref call structure (wots.c / wotsx1.c / fors.c / merkle.c / sign.c).
  - The permute-count model is validated against the host cross-check measured
    last session: 128f keygen = 4,527 permutes, sign = 105,937 permutes.
  - SW per-permute cost (this cv32e40p, 1-cycle-latency mem):
        18,223 cyc/permute  (KeccakF1600 + __lshrdi3/__ashldi3 rotate emul)
    which is 88.8 % of total cycles; the remaining 11.2 % is SHAKE sponge glue.
    => all-in 18,223 / 0.888 ~= 20,521 cyc per permute -> 128f sign = 2.17e9 cyc.

Acceleration model (matches the paper: the accelerator speeds the PERMUTE only):
    cyc_total(S) = permutes * (18,223 / S)  +  glue
    glue = (SW all-in cycles) * 0.112        (config-invariant, per-permute)
  S = permute speedup factor.  S=1 is the SW baseline; S->inf is the 8.9x
  Amdahl ceiling for a permute-only accelerator.

No external deps beyond the stdlib (matplotlib optional; falls back to ASCII).
"""

import math
import sys

# ---------------------------------------------------------------------------
# Calibration constants (from report/PROFILE_signing.md, 2026-06-10)
# ---------------------------------------------------------------------------
CYC_PERMUTE_SW = 18223.0     # SW Keccak-f permute incl. shift helpers
PERMUTE_SHARE  = 0.888       # permute fraction of total cycles (128f, == all configs)
GLUE_SHARE     = 1.0 - PERMUTE_SHARE   # 0.112 SHAKE sponge glue
FREQ_ROUTED    = 105e6       # Hz, routed Artix-7 ceiling (xc7a35t-1)
FREQ_PAPER     = 185e6       # Hz, post-synthesis logic frontier

# MEASURED SIMD permute cost on the real RVSLH core (keccak_bench.c through the
# fixed profiler TB, 2026-06-11; two-rep-count difference method):
CYC_PERMUTE_HW_FULL = 1281.0  # LD(50)+24 rounds+ST(50): drop-in StatePermute repl.
CYC_PERMUTE_HW_CORE = 926.0   # 24 rounds only, state resident (amortised movement)
S_MEAS_FULL = CYC_PERMUTE_SW / CYC_PERMUTE_HW_FULL   # ~14.2x
S_MEAS_CORE = CYC_PERMUTE_SW / CYC_PERMUTE_HW_CORE   # ~19.7x

# DIRECT HW MEASUREMENT of the whole-SHAKE-in-HW sponge unit (2026-06-15):
# keccak_sponge.sv -- a synthesizable FSM that drives the BRAM SIMD RF + SIMD ALU
# through absorb + the 24-round permute autonomously (no per-op CPU instruction).
# Measured cycle-accurately in tb_sponge.cpp, output verified bit-exact against a
# software Keccak-f[1600] reference.  These replace the on-CPU CORE *estimate*:
#   permute (start->done, state resident) = 914 cyc  (456 ALU ops x 2 cyc/op +
#       2 fill; the BRAM RF's 1-cycle read latency forces ~2 cyc/dependent op).
#   -> corroborates the 926-cyc on-CPU CORE figure to within 1.3%; the FSM only
#      shaves the ~12 cyc of per-call CPU loop/branch overhead.  So 926 was NOT
#      optimistic -- the resident-permute floor really is ~914, not lower.
#   absorb (sponge glue moved to HW) = 2 cyc per rate-row (one XOR2 op);
#       SHAKE256 rate = 17 lanes = 4 rows -> <= 8 cyc/call.  Padding folds into
#       the absorbed block (no extra HW cost).  This is the *measured* HW orch,
#       ~10x below the old 0.4%/82-cyc guess.
CYC_PERMUTE_HW_FSM = 914.0    # MEASURED: keccak_sponge.sv permute, start->done
CYC_ORCH_HW        = 8.0      # MEASURED: HW absorb (4 rate-rows x 2 cyc), full block

# DIRECT HW MEASUREMENT of the 2-way INTERLEAVED permute engine (2026-06-15):
# keccak_engine2.sv -- two independent permutes (rf0/rf1) share ONE ALU, offset
# by one cycle, so while lane A sits in its BRAM read-latency bubble lane B's
# compute uses the ALU.  The ALU is busy EVERY cycle -> ~1 cyc/op.  Measured in
# tb_engine2.cpp: two 456-op permutes complete in 916 cyc (vs 2*914=1828 serial),
# BOTH outputs bit-exact vs the SW Keccak-f reference -> 458 cyc/permute, a clean
# 2.00x.  This is the "free" 2x: same single ALU, just a 2nd RF (state storage) +
# interleaved scheduling; it fills the read bubble the single-RF FSM wastes.
# Beyond 2-way the single ALU is already saturated; further throughput needs ALU
# replication (Q datapaths -> 458/Q cyc/permute, area ~Q*ALU), fed by SLH-DSA's
# abundant independent hashes (WOTS chains / FORS trees).  ORTHOGONAL to (and
# composes with) whole-SHAKE-in-HW: that lever removes sponge glue from the CPU,
# this one raises permute throughput.
CYC_PERMUTE_HW_2WAY = 458.0   # MEASURED: keccak_engine2.sv, 916 cyc / 2 permutes
INTERLEAVE_X        = CYC_PERMUTE_HW_FSM / CYC_PERMUTE_HW_2WAY   # ~2.00x

# VIVADO SYNTHESIS + PLACE + ROUTE of both engines (2026-06-15, OOC, xc7a35t-1,
# synth_engine.tcl; 0 errors, design state Routed).  This RESOLVES the last open
# caveat -- the 914/458-cyc numbers above are now backed by real placed-and-routed
# silicon area + Fmax, not just cycle-accurate simulation.  Key results:
#   keccak_sponge  : Fmax 92.3 MHz | 3,396 LUT |  27 FF | 25 RAMB36 (50%) | 0 DSP
#   keccak_engine2 : Fmax 83.4 MHz | 4,990 LUT |  48 FF | 50 RAMB36 (100%) | 0 DSP
# Findings: (1) the SIMD register file inferred correctly as RAMB36 block RAM ->
# the model's "BRAM read-latency-bound ~2 cyc/op" premise is confirmed in hardware.
# (2) BRAM, not the ALU, is the replication limiter: each RF = 25 RAMB36 (5 read
# ports x 5 tiles for the 320-bit row; depth 16/512 ~= 3% used).  The naive 2-way
# (two whole RFs) maxes the xc7a35t at 50 tiles.  (3) routed Fmax 83-95 MHz sits
# just under the generic 105 MHz ceiling and far below the 185 MHz synth-only
# figure.  Speedup RATIOS below are clock-invariant; only absolute wall-clock
# scales by 105/Fmax if the SoC is clocked at the engine's own routed Fmax.
FMAX_SPONGE_SYNTH  = 92.3e6   # Hz, keccak_sponge.sv routed on xc7a35t-1
FMAX_ENGINE2_SYNTH = 83.4e6   # Hz, keccak_engine2.sv routed on xc7a35t-1
AREA_SPONGE  = dict(lut=3396, ff=27, bram=25, dsp=0)   # RAMB36 tiles
AREA_ENGINE2 = dict(lut=4990, ff=48, bram=50, dsp=0)   # 50/50 BRAM = full part

# DUAL-LANE SHARED RF (Option B densification, 2026-06-15) -- RTL-MEASURED +
# SYNTHESIZED.  cv32e40p_simd_rf_dual.sv serves TWO interleaved lanes from ONE
# 25-tile bank set: the lanes never read in the same cycle (A's operands are
# fetched while B computes), so the 5 read banks are time-multiplexed by phase
# and the two 16-register windows are depth-packed (lane0=rows0-15, lane1=16-31)
# into the unused BRAM depth.  Each bank stays simple-dual-port -> still 25 tiles,
# now for 2 lanes.  Verified bit-exact (tb_engine2_dual / tb_engine4_dual) and
# routed on xc7a35t-1 (0 errors):
#   keccak_engine2_dual : 2 lanes, 1 ALU, 458 cyc/perm (2.00x) |
#       Fmax 92.4 MHz | 3,489 LUT | 25 RAMB36 (50%)  -- HALF the BRAM of engine2,
#       fewer LUTs, AND higher Fmax (relieves engine2's 100%-BRAM congestion).
#   keccak_engine4_dual : 4 lanes, 2 ALU, 229 cyc/perm (4.00x) |
#       Fmax 95.2 MHz | 6,795 LUT | 50 RAMB36 (100%)  -- the throughput build that
#       FITS the real xc7a35t.  This is the modelled "x2-ALU = 229" row, now MEASURED
#       + synthesized; impossible under naive replication (would need 100 tiles).
# The x4-ALU (8-lane, 114 cyc/perm) build = 100 tiles -> needs a larger part
# (e.g. xc7a200t, 365 RAMB36); cycle-measurable in sim but left modelled here.
CYC_PERMUTE_HW_2WAY_DUAL = 458.0   # MEASURED: keccak_engine2_dual, 916/2
CYC_PERMUTE_HW_4LANE     = 229.0   # MEASURED: keccak_engine4_dual, 916/4
FMAX_ENGINE2_DUAL_SYNTH  = 92.4e6  # Hz, keccak_engine2_dual routed on xc7a35t-1
FMAX_ENGINE4_DUAL_SYNTH  = 95.2e6  # Hz, keccak_engine4_dual routed on xc7a35t-1
AREA_ENGINE2_DUAL = dict(lut=3489, ff=32, bram=25, dsp=0)   # 2 lanes in 25 tiles
AREA_ENGINE4_DUAL = dict(lut=6795, ff=62, bram=50, dsp=0)   # 4 lanes, fits xc7a35t

RATE = 136   # SHAKE256 rate (bytes)
ADDR = 32    # SPX_ADDR_BYTES

# ---------------------------------------------------------------------------
# Parameter-set definitions (n, full_height h, layers d, FORS a, FORS k, w)
# ---------------------------------------------------------------------------
# These are the FIPS-205 / SPHINCS+ sets; hash family (shake/sha2/haraka) does
# not change the permute COUNT, only the per-permute primitive, so one row per
# (level, f/s).  All standard sets use w=16.
NIST_SETS = {
    "128s": dict(n=16, h=63, d=7,  a=12, k=14, w=16),
    "128f": dict(n=16, h=66, d=22, a=6,  k=33, w=16),
    "192s": dict(n=24, h=63, d=7,  a=14, k=17, w=16),
    "192f": dict(n=24, h=66, d=22, a=8,  k=33, w=16),
    "256s": dict(n=32, h=64, d=8,  a=14, k=22, w=16),
    "256f": dict(n=32, h=68, d=17, a=9,  k=35, w=16),
}

# Known-good signature sizes (bytes) for validation.
KNOWN_SIG = {"128s":7856, "128f":17088, "192s":16224, "192f":35664,
             "256s":29792, "256f":49856}


# ---------------------------------------------------------------------------
# WOTS+ dimensioning
# ---------------------------------------------------------------------------
def wots_len(n, w):
    logw = {16: 4, 256: 8}[w]
    len1 = 8 * n // logw
    len2 = math.floor(math.log(len1 * (w - 1)) / math.log(w)) + 1
    return len1, len2, len1 + len2


# ---------------------------------------------------------------------------
# Permute counting.  permutes(thash with `inblocks` n-byte input blocks):
#   input bytes = n (pub_seed) + 32 (addr) + inblocks*n
#   SHAKE256 absorb: floor(bytes/rate)+1 permutes; output n<=rate -> no extra.
# ---------------------------------------------------------------------------
def p_thash(n, inblocks):
    nbytes = n + ADDR + inblocks * n
    return nbytes // RATE + 1

def p_prf(n):
    nbytes = n + ADDR        # prf_addr: pub/sk seed (n) + addr (32)
    return nbytes // RATE + 1


def subtree_permutes(n, h_sub, w):
    """One hypertree layer: build a height-h_sub Merkle tree of WOTS leaves
       (also yields the WOTS signature on the signing path)."""
    _, _, length = wots_len(n, w)
    leaves = 1 << h_sub
    per_leaf = (length * p_prf(n)                 # WOTS-PRF secret per chain
                + length * (w - 1) * p_thash(n, 1)  # chain steps
                + p_thash(n, length))             # WOTS pk compression
    merkle = (leaves - 1) * p_thash(n, 2)         # internal Merkle nodes
    return leaves * per_leaf + merkle


def fors_permutes(n, a, k):
    leaves = 1 << a
    per_tree = (leaves * (p_prf(n) + p_thash(n, 1))  # gen_sk + sk_to_leaf
                + (leaves - 1) * p_thash(n, 2)        # FORS Merkle nodes
                + p_prf(n))                           # extra gen_sk for sig leaf
    return k * per_tree + p_thash(n, k)               # + FORS-pk compression


MSG_PERMUTES = 2   # gen_message_random + hash_message (small message)
MSG_CALLS    = 2


def subtree_calls(n, h_sub, w):
    """SHAKE invocations (prf + thash) in one hypertree layer -- one per call,
       regardless of how many permutes a multi-block thash needs."""
    _, _, length = wots_len(n, w)
    leaves = 1 << h_sub
    per_leaf = length + length * (w - 1) + 1     # prf + chain thashes + pk compress
    return leaves * per_leaf + (leaves - 1)       # + Merkle internal nodes


def fors_calls(n, a, k):
    leaves = 1 << a
    per_tree = leaves * 2 + (leaves - 1) + 1      # (gen_sk+sk_to_leaf) + Merkle + sig sk
    return k * per_tree + 1                        # + FORS-pk compression


def permute_counts(cfg):
    n, h, d, a, k, w = cfg["n"], cfg["h"], cfg["d"], cfg["a"], cfg["k"], cfg["w"]
    h_sub = h // d
    p_sub = subtree_permutes(n, h_sub, w)
    keygen = p_sub                                   # build top subtree only
    sign   = MSG_PERMUTES + fors_permutes(n, a, k) + d * p_sub

    # Verify (average case: chain work ~ len*(w-1)/2; data-dependent -> flag).
    _, _, length = wots_len(n, w)
    wots_verify_avg = length * (w - 1) / 2 * p_thash(n, 1) + p_thash(n, length)
    ht_verify = d * (wots_verify_avg + h_sub * p_thash(n, 2))
    fors_verify = k * (p_thash(n, 1) + a * p_thash(n, 2)) + p_thash(n, k)
    verify = MSG_PERMUTES + fors_verify + ht_verify
    return keygen, sign, verify


def call_counts(cfg):
    """Number of SHAKE hash invocations (prf + thash) for keygen / sign."""
    n, h, d, a, k, w = cfg["n"], cfg["h"], cfg["d"], cfg["a"], cfg["k"], cfg["w"]
    c_sub = subtree_calls(n, h // d, w)
    keygen = c_sub
    sign   = MSG_CALLS + fors_calls(n, a, k) + d * c_sub
    return keygen, sign


# ---------------------------------------------------------------------------
# Sizes
# ---------------------------------------------------------------------------
def sizes(cfg):
    n, h, d, a, k, w = cfg["n"], cfg["h"], cfg["d"], cfg["a"], cfg["k"], cfg["w"]
    _, _, length = wots_len(n, w)
    sig = n + k * (a + 1) * n + d * length * n + h * n
    return dict(sig=sig, pk=2 * n, sk=4 * n)


# ---------------------------------------------------------------------------
# Cycle / time model
# ---------------------------------------------------------------------------
def cycles(permutes, S):
    """Total cycles for `permutes` Keccak-f calls at permute speedup S.
       Permute-only accelerator: SHAKE sponge glue (11.2%) stays in software."""
    sw_allin_per_permute = CYC_PERMUTE_SW / PERMUTE_SHARE   # ~20,521
    glue = permutes * sw_allin_per_permute * GLUE_SHARE
    return permutes * (CYC_PERMUTE_SW / S) + glue

def time_s(permutes, S, freq):
    return cycles(permutes, S) / freq


# --- Whole-SHAKE-in-HW model ----------------------------------------------
# Move the ENTIRE SHAKE256 (absorb + pad + permute + squeeze) into hardware, so
# the CPU issues one "hash(input)->n bytes" call per thash/prf instead of
# driving the sponge.  This is the lever that BREAKS the 8.9x permute-only
# Amdahl wall, because the 11.2% SW sponge glue (absorb XOR / pad / squeeze copy)
# no longer runs on the CPU -- it moves into the HW datapath alongside the
# permute.  The permute runs at the resident-state CORE cost (926 cyc, measured)
# since the sponge state never leaves HW between rounds.
#
# What necessarily STAYS in software, paid once per HASH CALL:
#   (a) SLH-DSA orchestration: ADRS construction, FORS/WOTS loop control, the
#       memcpy that marshals the input block and stores the n-byte digest.
#   (b) the CPU<->HW interface: write the input block + trigger + read result.
#
# CRUX (measured this session): permutes/call ~= 1.007-1.013 for EVERY set --
# SLH-DSA is almost entirely single-permute calls -- so this per-call overhead
# is amortised over only ~1 permute and adds almost directly to the 926-cyc
# permute cost.  The interface cost, not memory bandwidth, is the new bottleneck.
#
# CONSTANTS (was two ESTIMATE flags; the first two are now MEASURED, see above):
#   ORCH_PER_CALL  : the sponge glue (absorb/pad/squeeze) that moves into HW.
#                 NOW MEASURED at 8 cyc/call (CYC_ORCH_HW) by keccak_sponge.sv,
#                 replacing the old 0.4%/82-cyc guess.  (Any SLH-DSA orchestration
#                 that genuinely stays in SW -- ADRS build, FORS/WOTS loop control
#                 -- is baseline-common: it also runs in the all-SW reference, so
#                 to first order it cancels in the per-permute ratio; it is NOT in
#                 the HW-side per-call term.)
#   IFACE_PER_CALL: CPU<->HW handshake+move per call.  Still a design knob (depends
#                 on the coupling), but now BOUNDED by the measured port traffic:
#                 the FSM moves data through the load/store ports at ~2 cyc/lane-
#                 word, so a typical few-lane SLH-DSA call is ~8-40 cyc end to end
#                 (custom-instruction .. polled-MMIO).  The sweep in main() is the
#                 real deliverable; 64 is a deliberately conservative centre.
CYC_ALLIN_SW   = CYC_PERMUTE_SW / PERMUTE_SHARE   # ~20,521 cyc/permute, SW all-in
ORCH_PER_CALL  = CYC_ORCH_HW                      # MEASURED HW sponge glue, 8 cyc/call
IFACE_PER_CALL = 64                               # design knob (bounded ~8-40 measured)

def cycles_wholeHW(permutes, calls, iface=IFACE_PER_CALL,
                   hw_permute=CYC_PERMUTE_HW_FSM, orch=ORCH_PER_CALL):
    """Total cycles with the whole SHAKE in HW.  Permutes run at hw_permute
       (MEASURED resident-state FSM cost); absorb glue + interface per-call."""
    return permutes * hw_permute + calls * (orch + iface)

def time_wholeHW(permutes, calls, freq, **kw):
    return cycles_wholeHW(permutes, calls, **kw) / freq

def e2e_wholeHW(cfg, iface=IFACE_PER_CALL, hw_permute=CYC_PERMUTE_HW_FSM,
                orch=ORCH_PER_CALL):
    """End-to-end SIGN speedup of whole-SHAKE-in-HW vs the all-SW baseline.
       = SW all-in cycles / whole-SHAKE-in-HW cycles, for this config's sign op.
       Near config-invariant because permutes/call is ~constant (~1.01)."""
    _, permutes, _ = permute_counts(cfg)
    _, calls       = call_counts(cfg)
    sw  = permutes * CYC_ALLIN_SW
    hw  = cycles_wholeHW(permutes, calls, iface=iface, hw_permute=hw_permute,
                         orch=orch)
    return sw / hw


# ---------------------------------------------------------------------------
# Validation against measured anchors + known sizes
# ---------------------------------------------------------------------------
def validate():
    ok = True
    kg, sg, _ = permute_counts(NIST_SETS["128f"])
    for name, got, want in [("128f keygen permutes", kg, 4527),
                            ("128f sign permutes", sg, 105937)]:
        flag = "OK" if got == want else "MISMATCH"
        if got != want: ok = False
        print(f"  [{flag}] {name}: {got} (expect {want})")
    for name, cfg in NIST_SETS.items():
        got = sizes(cfg)["sig"]; want = KNOWN_SIG[name]
        flag = "OK" if got == want else "MISMATCH"
        if got != want: ok = False
        print(f"  [{flag}] {name} sig bytes: {got} (expect {want})")
    # full 128f sign cycle anchor
    cyc = cycles(105937, S=1)
    print(f"  [info] 128f sign SW cycles: {cyc/1e9:.3f}e9 (expect ~2.17e9), "
          f"{cyc/FREQ_ROUTED:.1f}s @105MHz")
    # whole-SHAKE-in-HW self-check: at zero interface+orchestration cost the
    # end-to-end speedup must collapse to the pure permute bound (all-in SW per
    # permute / HW core permute), config-INVARIANT (calls term vanishes).
    bound = CYC_ALLIN_SW / CYC_PERMUTE_HW_FSM
    for name, cfg in NIST_SETS.items():
        got = e2e_wholeHW(cfg, iface=0, orch=0)
        flag = "OK" if abs(got - bound) < 1e-6 else "MISMATCH"
        if flag == "MISMATCH": ok = False
    print(f"  [{'OK' if ok else 'MISMATCH'}] whole-SHAKE-in-HW zero-overhead "
          f"bound = {bound:.2f}x end-to-end (config-invariant, all 6 sets), "
          f"MEASURED permute={CYC_PERMUTE_HW_FSM:.0f} cyc")
    return ok


# ---------------------------------------------------------------------------
# Reporting helpers
# ---------------------------------------------------------------------------
def human(t):
    if t >= 1:    return f"{t:.2f} s"
    if t >= 1e-3: return f"{t*1e3:.1f} ms"
    return f"{t*1e6:.0f} us"


def row(name, cfg, S, freq):
    sz = sizes(cfg); kg, sg, vf = permute_counts(cfg)
    return dict(name=name, n=cfg["n"], h=cfg["h"], d=cfg["d"], a=cfg["a"],
                k=cfg["k"], w=cfg["w"], sig=sz["sig"],
                sign_permutes=sg, keygen_permutes=kg, verify_permutes=int(vf),
                sign_t=time_s(sg, S, freq), keygen_t=time_s(kg, S, freq),
                verify_t=time_s(int(vf), S, freq))


def pareto_front(points, xkey, ykey):
    """Lower-left Pareto frontier (minimize x and y)."""
    pts = sorted(points, key=lambda p: (p[xkey], p[ykey]))
    front, best_y = [], math.inf
    for p in pts:
        if p[ykey] < best_y:
            front.append(p); best_y = p[ykey]
    return front


def ascii_scatter(points, xkey, ykey, front_names, w=64, h=20,
                  xlabel="", ylabel="", logx=False, logy=False):
    xs = [p[xkey] for p in points]; ys = [p[ykey] for p in points]
    fx = (lambda v: math.log10(v)) if logx else (lambda v: v)
    fy = (lambda v: math.log10(v)) if logy else (lambda v: v)
    xs2 = [fx(x) for x in xs]; ys2 = [fy(y) for y in ys]
    x0, x1 = min(xs2), max(xs2); y0, y1 = min(ys2), max(ys2)
    if x1 == x0: x1 += 1
    if y1 == y0: y1 += 1
    grid = [[" "] * w for _ in range(h)]
    for p in points:
        cx = int((fx(p[xkey]) - x0) / (x1 - x0) * (w - 1))
        cy = int((fy(p[ykey]) - y0) / (y1 - y0) * (h - 1))
        cy = h - 1 - cy
        ch = "#" if p["name"] in front_names else "."
        grid[cy][cx] = ch
    lines = ["".join(r) for r in grid]
    out = [f"  {ylabel} (top=max)"]
    out += ["  |" + ln for ln in lines]
    out += ["  +" + "-" * w, f"   {xlabel} ->   (#=Pareto-optimal, .=dominated)"]
    return "\n".join(out)


# ---------------------------------------------------------------------------
# Beyond-paper sweep: ISO-SECURITY (h,d) re-split + w knob.
#   The hypertree-layer count d and the Winternitz w are the two knobs that are
#   RIGOROUSLY security-neutral: at fixed (n, h, a, k) they leave every SPHINCS+
#   security term unchanged (d only regroups the same h tree levels; w trades
#   WOTS chain length vs len via the checksum).  We therefore hold (n,h,a,k)
#   fixed at the chosen NIST anchor and sweep d | h and w in {16,256}.  Every
#   swept point has EXACTLY the anchor's security level -- no security re-proof
#   needed.  (Varying h or (a,k) would change security and is out of scope.)
# ---------------------------------------------------------------------------
def divisors(x):
    return [d for d in range(1, x + 1) if x % d == 0]

def sweep_level(base_name, S, freq):
    """Iso-security sweep around one NIST anchor: fix (n,h,a,k), vary d|h, w."""
    base = NIST_SETS[base_name]
    n, h, a, k = base["n"], base["h"], base["a"], base["k"]
    pts = []
    for d in divisors(h):
        h_sub = h // d
        if h_sub > 20:            # 2^h_sub leaves/subtree -> keep tractable
            continue
        for w in (16, 256):
            cfg = dict(n=n, h=h, d=d, a=a, k=k, w=w)
            pts.append(row(f"h{h}_d{d}_w{w}", cfg, S, freq))
    return pts


# ---------------------------------------------------------------------------
def fmt_table(rows, S, freq):
    hdr = (f"{'set':<14}{'sig(B)':>8}{'sign#':>10}{'sign':>10}"
           f"{'keygen':>10}{'verify':>10}")
    out = [hdr, "-" * len(hdr)]
    for r in rows:
        out.append(f"{r['name']:<14}{r['sig']:>8}{r['sign_permutes']:>10}"
                   f"{human(r['sign_t']):>10}{human(r['keygen_t']):>10}"
                   f"{human(r['verify_t']):>10}")
    return "\n".join(out)


def main():
    print("=" * 72)
    print("RVSLH SLH-DSA size/throughput Pareto explorer")
    print("=" * 72)
    print("\n[validate] model vs measured anchors + known sizes:")
    if not validate():
        print("\n!! VALIDATION FAILED -- model does not match anchors; aborting.")
        sys.exit(1)
    print("  -> model validated.\n")

    freq = FREQ_ROUTED
    scenarios = [("SW baseline (S=1)", 1),
                 (f"MEASURED full (S={S_MEAS_FULL:.1f})", S_MEAS_FULL),
                 (f"MEASURED core (S={S_MEAS_CORE:.1f})", S_MEAS_CORE),
                 ("ceiling S=inf", 1e9)]

    # End-to-end realised speedup at the measured drop-in S (config-invariant,
    # since accel is a constant factor on the permute term):
    e2e_full = (CYC_PERMUTE_SW / PERMUTE_SHARE) / (CYC_PERMUTE_HW_FULL +
                CYC_PERMUTE_SW / PERMUTE_SHARE * GLUE_SHARE)
    e2e_core = (CYC_PERMUTE_SW / PERMUTE_SHARE) / (CYC_PERMUTE_HW_CORE +
                CYC_PERMUTE_SW / PERMUTE_SHARE * GLUE_SHARE)
    print(f"\n[measured] SIMD permute: full={CYC_PERMUTE_HW_FULL:.0f} cyc "
          f"(S={S_MEAS_FULL:.1f}x), core={CYC_PERMUTE_HW_CORE:.0f} cyc "
          f"(S={S_MEAS_CORE:.1f}x) vs SW {CYC_PERMUTE_SW:.0f} cyc/permute")
    print(f"[measured] end-to-end sign speedup (any config): "
          f"full={e2e_full:.2f}x, core={e2e_core:.2f}x  (Amdahl ceiling 8.9x)\n")

    # --- Whole-SHAKE-in-HW: breaking the 8.9x permute-only Amdahl wall --------
    print("=" * 72)
    print("WHOLE-SHAKE-IN-HW  |  the lever that beats the 8.9x Amdahl wall")
    print("=" * 72)
    amdahl_wall = 1.0 / GLUE_SHARE                       # permute-only ceiling
    wHW_bound   = CYC_ALLIN_SW / CYC_PERMUTE_HW_FSM      # whole-SHAKE zero-ovhd (MEASURED permute)
    print(f"""
  WHY it breaks the wall: the permute-only accelerator leaves the 11.2% SHAKE
  sponge glue in software -> end-to-end caps at 1/0.112 = {amdahl_wall:.1f}x no matter how
  fast the permute.  Moving the WHOLE sponge (absorb/pad/permute/squeeze) into
  HW deletes that glue from the CPU; the only SW residual is per-CALL
  orchestration + the CPU<->HW interface.  New zero-overhead ceiling =
  all-in_SW/HW-FSM-permute = {CYC_ALLIN_SW:.0f}/{CYC_PERMUTE_HW_FSM:.0f} = {wHW_bound:.1f}x end-to-end
  (permute MEASURED by the synthesizable keccak_sponge.sv FSM, not estimated).

  CRUX: permutes/call ~= 1.01 for every set (single-permute hash calls), so the
  per-call overhead is paid ~once per permute -> the INTERFACE cost, not
  bandwidth, sets where between {amdahl_wall:.1f}x and {wHW_bound:.1f}x we actually land.
""")
    # The speedup ladder (128f, config-invariant to ~1%):
    print("  Speedup ladder (128f sign @105 MHz, end-to-end vs all-SW):")
    t_sw = time_s(105937, 1, freq)
    ladder = [
        ("SW baseline",                       1.0,        t_sw),
        ("permute accel, drop-in (S=14.2)",   e2e_full,   t_sw/e2e_full),
        ("permute accel, amortised (S=19.7)", e2e_core,   t_sw/e2e_core),
        ("permute-only Amdahl ceiling",       amdahl_wall, t_sw/amdahl_wall),
        (f"whole-SHAKE-in-HW (iface={IFACE_PER_CALL})",
                                  e2e_wholeHW(NIST_SETS['128f']),
                                  t_sw/e2e_wholeHW(NIST_SETS['128f'])),
        ("whole-SHAKE-in-HW, zero-overhead",  wHW_bound,  t_sw/wHW_bound),
    ]
    print(f"    {'scenario':<38}{'e2e x':>8}{'128f sign':>12}")
    print("    " + "-" * 58)
    for nm, sp, t in ladder:
        star = "  <== breaks wall" if sp > amdahl_wall + 1e-6 else ""
        print(f"    {nm:<38}{sp:>7.1f}x{human(t):>12}{star}")

    # Per-set end-to-end (whole-SHAKE-in-HW at the default interface cost):
    print(f"\n  Per-set end-to-end whole-SHAKE-in-HW (iface={IFACE_PER_CALL}, "
          f"orch={ORCH_PER_CALL:.0f} cyc/call):")
    print(f"    {'set':<8}{'e2e x':>8}{'sign time':>12}{'vs drop-in':>12}")
    print("    " + "-" * 40)
    for name, cfg in NIST_SETS.items():
        _, sg, _ = permute_counts(cfg)
        sp = e2e_wholeHW(cfg)
        t  = time_wholeHW(*[*[sg], call_counts(cfg)[1]], freq=freq)
        print(f"    {name:<8}{sp:>7.1f}x{human(t):>12}{sp/e2e_full:>10.1f}x")

    # Interface-cost sweep -- the real design deliverable:
    print(f"\n  INTERFACE-COST SWEEP (128f & 128s end-to-end; the design knob):")
    print(f"    a cheap tightly-coupled iface keeps us near {wHW_bound:.1f}x; a slow")
    print(f"    polled MMIO iface bleeds it back toward the {amdahl_wall:.1f}x wall.")
    print(f"    {'iface cyc/call':>16}{'128f e2e':>10}{'128s e2e':>10}{'128f sign':>12}")
    print("    " + "-" * 48)
    for iface in (0, 16, 32, 64, 128, 256, 512, 1024):
        s_f = e2e_wholeHW(NIST_SETS["128f"], iface=iface)
        s_s = e2e_wholeHW(NIST_SETS["128s"], iface=iface)
        t_f = t_sw / s_f
        print(f"    {iface:>16}{s_f:>9.1f}x{s_s:>9.1f}x{human(t_f):>12}")
    # Break-evens (128f; calls/permute ~= 1.007, treat as 1 per permute):
    #   whole-SHAKE e2e == target  =>  iface = all-in/target - hw_core - orch
    ifc = lambda tgt: CYC_ALLIN_SW / tgt - CYC_PERMUTE_HW_FSM - ORCH_PER_CALL
    print(f"\n  Break-even interface budget (128f):")
    print(f"    vs 8.9x permute-only wall : iface < {ifc(amdahl_wall):.0f} cyc/call")
    print(f"    vs 5.7x measured drop-in  : iface < {ifc(e2e_full):.0f} cyc/call")
    print(f"  -> whole-SHAKE-in-HW beats the wall for ANY interface cheaper than")
    print(f"     ~{ifc(amdahl_wall):.0f} cyc/call -- a wide, easily-met budget for a tightly")
    print(f"     coupled (custom-instruction / TCM-mapped) sponge unit.\n")

    # --- Batched / parallel permute engine: the OTHER beyond-wall lever --------
    print("=" * 72)
    print("BATCHED / INTERLEAVED PERMUTE  |  raising permute THROUGHPUT (composes)")
    print("=" * 72)
    print(f"""
  The whole-SHAKE ceiling ({wHW_bound:.1f}x) still runs permutes SERIALLY at the
  MEASURED {CYC_PERMUTE_HW_FSM:.0f}-cyc resident cost -- and that cost is BRAM-read-latency
  bound (~2 cyc/op), so the ALU is idle every other cycle.  keccak_engine2.sv
  fills that bubble by INTERLEAVING two independent permutes through one ALU:
  MEASURED {CYC_PERMUTE_HW_2WAY:.0f} cyc/permute (916 cyc / 2 permutes, both bit-exact) =
  a clean {INTERLEAVE_X:.2f}x for FREE (same single ALU, +1 state RF).  Beyond 2-way the
  ALU is saturated; wider throughput = Q replicated ALU datapaths -> {CYC_PERMUTE_HW_2WAY:.0f}/Q
  cyc/permute, fed by SLH-DSA's many independent WOTS/FORS hashes.
  This is ORTHOGONAL to whole-SHAKE and COMPOSES with it (permute term shrinks).
""")
    # composed (whole-SHAKE + Q-ALU interleaved) end-to-end, 128f, iface=64
    print(f"    {'engine (whole-SHAKE +)':<26}{'cyc/perm':>9}{'ceiling':>9}"
          f"{'e2e@64':>9}{'128f sign':>12}")
    print("    " + "-" * 65)
    # cyc/perm tagged measured (RTL+synth) vs modelled
    configs = [("serial permute (FSM)", CYC_PERMUTE_HW_FSM, "meas"),
               ("2-way x1 ALU (engine2)", CYC_PERMUTE_HW_2WAY, "meas"),
               ("4-lane x2 ALU (engine4_dual)", CYC_PERMUTE_HW_4LANE, "meas"),
               ("8-lane x4 ALU", CYC_PERMUTE_HW_2WAY/4, "model")]
    for nm, pcyc, tag in configs:
        ceil = CYC_ALLIN_SW / pcyc
        e64  = e2e_wholeHW(NIST_SETS["128f"], iface=64, hw_permute=pcyc)
        tsign = t_sw / e64
        print(f"    {nm:<30}{pcyc:>8.0f}{ceil:>7.1f}x{e64:>7.1f}x{human(tsign):>11} [{tag}]")
    print(f"""
  Read: the FREE 2-way interleave alone lifts the whole-SHAKE ceiling from
  {wHW_bound:.1f}x to {CYC_ALLIN_SW/CYC_PERMUTE_HW_2WAY:.1f}x; the 4-lane/2-ALU build doubles that again
  to {CYC_ALLIN_SW/CYC_PERMUTE_HW_4LANE:.1f}x.  The dual-lane shared RF (Option B) is what lets the
  4-lane build FIT the xc7a35t (50 BRAM); naive RF replication would need 100.
  The 8-lane/x4 row needs a larger part (100 BRAM); left modelled.
""")

    # --- Synthesis: real placed-and-routed area + Fmax -------------------------
    print("=" * 72)
    print("VIVADO SYNTH+P&R  |  real area + Fmax (OOC, xc7a35t-1, 0 errors, routed)")
    print("=" * 72)
    print(f"    {'engine':<26}{'lanes':>6}{'Fmax':>8}{'LUT':>7}{'BRAM':>8}{'thru':>6}")
    print("    " + "-" * 62)
    rows = [("keccak_sponge", 1, FMAX_SPONGE_SYNTH, AREA_SPONGE, "1x"),
            ("keccak_engine2", 2, FMAX_ENGINE2_SYNTH, AREA_ENGINE2, "2x"),
            ("keccak_engine2_dual", 2, FMAX_ENGINE2_DUAL_SYNTH, AREA_ENGINE2_DUAL, "2x"),
            ("keccak_engine4_dual", 4, FMAX_ENGINE4_DUAL_SYNTH, AREA_ENGINE4_DUAL, "4x")]
    for nm, lanes, fmax, a, thru in rows:
        print(f"    {nm:<26}{lanes:>6}{fmax/1e6:>6.1f}M{a['lut']:>7}"
              f"{a['bram']:>5}/50{thru:>6}")
    print(f"""
  (1) The SIMD RF inferred as RAMB36 -> the ~2 cyc/op read-latency floor is real
      silicon.  Each RF = 25 tiles (width/port-bound; depth ~3% used).
  (2) DUAL-LANE SHARED RF (Option B) serves 2 lanes from one 25-tile RF -> the
      2-way drops 50->25 BRAM with FEWER LUTs and HIGHER Fmax (83.4->92.4) by
      relieving the 100%-BRAM congestion.  Bit-exact, same 458 cyc/perm.
  (3) It unlocks keccak_engine4_dual = 4 lanes / 2 ALU / 229 cyc/perm (4x) that
      FITS the xc7a35t at 50 BRAM / 95.2 MHz -- impossible under naive replication
      (100 tiles).  Routed Fmax 83-95 MHz; speedup ratios clock-invariant.
""")

    # --- NIST sets across scenarios ---
    for label, S in scenarios:
        print("=" * 72)
        print(f"NIST parameter sets  |  {label}  |  @{freq/1e6:.0f} MHz routed")
        print("=" * 72)
        rows = [row(name, NIST_SETS[name], S, freq) for name in NIST_SETS]
        print(fmt_table(rows, S, freq))
        front = pareto_front(rows, "sig", "sign_t")
        print("\nPareto frontier (min signature size, min sign time):")
        for r in front:
            print(f"   * {r['name']:<6} sig={r['sig']}B  sign={human(r['sign_t'])}")
        print()

    # --- Pareto scatter (SW) ---
    print("=" * 72)
    print("Size vs sign-time scatter (SW baseline, log-log):")
    print("=" * 72)
    rows = [row(name, NIST_SETS[name], 1, freq) for name in NIST_SETS]
    front = {r["name"] for r in pareto_front(rows, "sig", "sign_t")}
    print(ascii_scatter(rows, "sig", "sign_t", front,
                        xlabel="signature size (log B)",
                        ylabel="sign time (log s)", logx=True, logy=True))

    # --- Beyond-paper ISO-SECURITY sweep around each cat-1 anchor ---
    print("\n" + "=" * 72)
    print("BEYOND-PAPER ISO-SECURITY SWEEP -- fix (n,h,a,k), vary d|h and w")
    print("=" * 72)
    for anchor in ("128f", "128s"):
        base = NIST_SETS[anchor]
        print(f"\n##### anchor {anchor}  (n={base['n']} h={base['h']} "
              f"a={base['a']} k={base['k']}) -- every point below is iso-security")
        for label, S in [("SW baseline (S=1)", 1),
                         (f"MEASURED full (S={S_MEAS_FULL:.1f})", S_MEAS_FULL)]:
            pts = sweep_level(anchor, S, freq)
            anc = row(f"NIST-{anchor}", NIST_SETS[anchor], S, freq)
            front = pareto_front(pts, "sig", "sign_t")
            print(f"\n--- {label} --- ({len(pts)} iso-sec configs, "
                  f"{len(front)} on frontier)")
            print(f"{'config':<14}{'sig(B)':>8}{'sign#':>12}{'sign':>11}")
            for r in front:
                tag = ("  == NIST-" + anchor) if (r["sig"] == anc["sig"]
                       and r["w"] == base["w"] and r["d"] == base["d"]) else ""
                print(f"{r['name']:<14}{r['sig']:>8}{r['sign_permutes']:>12}"
                     f"{human(r['sign_t']):>11}{tag}")
            dom = [r for r in pts
                   if r["sig"] <= anc["sig"] and r["sign_t"] <= anc["sign_t"]
                   and (r["sig"] < anc["sig"] or r["sign_t"] < anc["sign_t"])]
            if dom:
                best = min(dom, key=lambda r: (r["sig"] + r["sign_t"]))
                print(f"   -> NIST-{anchor} ({anc['sig']}B, "
                      f"{human(anc['sign_t'])}) is DOMINATED by {best['name']} "
                      f"({best['sig']}B, {human(best['sign_t'])})")
            else:
                print(f"   -> NIST-{anchor} ({anc['sig']}B, "
                      f"{human(anc['sign_t'])}) is Pareto-optimal "
                      f"(the d,w knobs only trade, never dominate).")

    print("\nDone.  (See report/PARETO_size_throughput.md for the writeup.)")


if __name__ == "__main__":
    main()
