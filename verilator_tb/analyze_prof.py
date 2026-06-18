#!/usr/bin/env python3
"""Map the per-PC cycle histogram (prof_hist.txt) onto ELF functions and
category buckets, then print keygen/sign cycle attribution + Amdahl analysis."""
import subprocess, sys, collections

ELF = "prof.elf"
HIST = "prof_hist.txt"
NM = "/opt/riscv/bin/riscv32-unknown-elf-nm"

# ---- build function ranges from nm -nS (start, size, name) ----
out = subprocess.check_output([NM, "-nS", ELF]).decode()
syms = []  # (start, end, name)
rows = []
for line in out.splitlines():
    p = line.split()
    if len(p) == 4 and p[2] in ("t", "T"):
        rows.append((int(p[0], 16), int(p[1], 16), p[3]))
    elif len(p) == 3 and p[1] in ("t", "T"):
        rows.append((int(p[0], 16), 0, p[2]))  # sizeless (e.g. _start)
rows.sort()
for i, (start, size, name) in enumerate(rows):
    end = start + size if size else (rows[i+1][0] if i+1 < len(rows) else start+4)
    syms.append((start, end, name))

def fn_of(pc):
    for start, end, name in syms:
        if start <= pc < end:
            return name
    return "<unknown 0x%x>" % pc

# ---- category mapping ----
def cat_of(name):
    # __lshrdi3/__ashldi3 are the 64-bit lane-rotation emulation called from
    # inside KeccakF1600_StatePermute on RV32 -> part of the permute the HW
    # accelerator replaces.
    if name in ("KeccakF1600_StatePermute","__lshrdi3","__ashldi3"):
                                                       return "1 Keccak-f[1600] permute (HW target)"
    if name.startswith("shake256") or name in (
        "SPX_thash","SPX_prf_addr","SPX_hash_message",
        "SPX_gen_message_random","SPX_initialize_hash_function"):
                                                       return "2 SHAKE sponge glue (absorb/squeeze)"
    if name.startswith("SPX_wots") or name.startswith("SPX_chain") or name=="base_w":
                                                       return "3 WOTS+ chain orchestration"
    if name.startswith("SPX_fors") or name in ("message_to_indices","fors_gen_leafx1"):
                                                       return "4 FORS orchestration"
    if name.startswith("SPX_merkle") or name.startswith("SPX_treehash") or name=="SPX_compute_root":
                                                       return "5 Merkle / treehash"
    if name.startswith("SPX_set_") or name.startswith("SPX_copy_"):
                                                       return "6 ADRS address ops"
    if name in ("memcpy","memset","memmove","memcmp"): return "7 memory (memcpy/set)"
    if name in ("SPX_ull_to_bytes","SPX_u32_to_bytes","SPX_bytes_to_ull"):
                                                       return "8 byte/int utils"
    return "9 driver / other"

# ---- read histogram ----
fn_cyc = collections.defaultdict(lambda: [0,0])   # name -> [keygen, sign]
for line in open(HIST):
    if line.startswith("#"): continue
    pc_s, kg, sg = line.split()
    pc = int(pc_s, 16); kg = int(kg); sg = int(sg)
    n = fn_of(pc)
    fn_cyc[n][0] += kg
    fn_cyc[n][1] += sg

tot_kg = sum(v[0] for v in fn_cyc.values())
tot_sg = sum(v[1] for v in fn_cyc.values())

def report(idx, title, tot):
    print("\n" + "="*64)
    print(f"{title}   total = {tot:,} cycles")
    print("="*64)
    cat = collections.defaultdict(int)
    for n, v in fn_cyc.items():
        cat[cat_of(n)] += v[idx]
    print("-- by category --")
    for c in sorted(cat):
        if cat[c] == 0: continue
        print(f"  {c:<32} {cat[c]:>12,}  {100*cat[c]/tot:5.1f}%")
    print("-- top functions --")
    for n, v in sorted(fn_cyc.items(), key=lambda x:-x[1][idx])[:14]:
        if v[idx] == 0: continue
        print(f"  {n:<32} {v[idx]:>12,}  {100*v[idx]/tot:5.1f}%")

if tot_kg: report(0, "KEYGEN", tot_kg)
if tot_sg: report(1, "SIGN", tot_sg)

# ---- Amdahl on the SIGN phase ----
if tot_sg:
    perm = sum(v[1] for n,v in fn_cyc.items()
               if cat_of(n).startswith("1 Keccak"))
    print("\n" + "="*64)
    print("AMDAHL (sign phase): if HW accelerator makes Keccak-f permute ~free")
    print("="*64)
    f = perm / tot_sg
    print(f"  permute fraction f          = {100*f:.1f}%")
    print(f"  non-permute (stays in SW)   = {100*(1-f):.1f}%")
    for sp in (2,5,10,1e9):
        # speedup of permute by factor sp; rest unchanged
        new = (tot_sg - perm) + (perm/sp if sp<1e9 else 0)
        tag = "infinite (permute=0)" if sp>=1e9 else f"{sp:g}x"
        print(f"  permute {tag:<20} -> overall speedup {tot_sg/new:5.2f}x"
              f"   (new bottleneck share: non-permute = {100*(tot_sg-perm)/new:5.1f}%)")
