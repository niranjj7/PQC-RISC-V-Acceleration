#!/bin/bash
# Build the SLH-DSA signing-profile binary + the profiling Verilator model.
# Isolated from the verified golden build (separate obj_dir_prof, separate hex).
set -e
cd /home/ubuntu/rvslh/verilator_tb

PARAMS=${PARAMS:-sphincs-shake-128f}
THASH=${THASH:-simple}
SRC=${SRC:-sign_profile.c}
REF=../sphincsplus/ref
CC=riscv32-unknown-elf-gcc

echo "=== [1/3] compiling signing binary  PARAMS=$PARAMS THASH=$THASH ==="
# shake variant sources (mirrors ref Makefile), randombytes.c replaced by our
# deterministic randombytes in sign_profile.c.
SRCS="$REF/address.c $REF/merkle.c $REF/wots.c $REF/wotsx1.c $REF/utils.c \
      $REF/utilsx1.c $REF/fors.c $REF/sign.c $REF/fips202.c $REF/hash_shake.c \
      $REF/thash_shake_${THASH}.c"

$CC -march=rv32imc -mabi=ilp32 -Os -ffreestanding -nostartfiles \
    -Wno-incompatible-pointer-types -Wno-int-conversion \
    -DPARAMS=$PARAMS -I$REF -I$REF/params \
    -T link.ld \
    startup_prof.S $SRC $SRCS \
    -o prof.elf
riscv32-unknown-elf-objcopy -O verilog prof.elf prof.hex
cp prof.hex test.hex
echo "  text/data/bss:"; riscv32-unknown-elf-size prof.elf

echo "=== [2/3] building Verilator profiling model (obj_dir_prof) ==="
verilator --cc --exe --build -Mdir obj_dir_prof -I. \
  -I../cv32e40p_rvslh/rtl -I../cv32e40p_rvslh/rtl/include \
  --top-module cv32e40p_top -GFPU=0 --bbox-unsup --no-timing \
  -Wno-UNOPTFLAT -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-CASEINCOMPLETE \
  -Wno-INITIALDLY -Wno-BLKANDNBLK -Wno-UNUSEDSIGNAL -Wno-PINMISSING -Wno-MULTITOP \
  fpnew_pkg.sv \
  ../cv32e40p_rvslh/rtl/include/cv32e40p_pkg.sv \
  ../cv32e40p_rvslh/rtl/include/cv32e40p_fpu_pkg.sv \
  ../cv32e40p_rvslh/rtl/include/cv32e40p_apu_core_pkg.sv \
  cv32e40p_fp_wrapper.sv cv32e40p_clock_gate.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_simd_rf.sv ../cv32e40p_rvslh/rtl/cv32e40p_simd_alu.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_register_file_ff.sv ../cv32e40p_rvslh/rtl/cv32e40p_decoder.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_id_stage.sv ../cv32e40p_rvslh/rtl/cv32e40p_if_stage.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_ex_stage.sv ../cv32e40p_rvslh/rtl/cv32e40p_load_store_unit.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_alu.sv ../cv32e40p_rvslh/rtl/cv32e40p_alu_div.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_mult.sv ../cv32e40p_rvslh/rtl/cv32e40p_controller.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_cs_registers.sv ../cv32e40p_rvslh/rtl/cv32e40p_int_controller.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_sleep_unit.sv ../cv32e40p_rvslh/rtl/cv32e40p_prefetch_buffer.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_prefetch_controller.sv ../cv32e40p_rvslh/rtl/cv32e40p_aligner.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_fifo.sv ../cv32e40p_rvslh/rtl/cv32e40p_obi_interface.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_hwloop_regs.sv ../cv32e40p_rvslh/rtl/cv32e40p_popcnt.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_ff_one.sv ../cv32e40p_rvslh/rtl/cv32e40p_core.sv \
  ../cv32e40p_rvslh/rtl/cv32e40p_top.sv \
  sim_main_prof.cpp -o sim_prof
echo "=== [3/3] done. run: ./obj_dir_prof/sim_prof ==="
