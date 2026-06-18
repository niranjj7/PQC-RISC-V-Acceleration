#!/bin/bash
set -e
cd /home/ubuntu/rvslh/verilator_tb
verilator --cc --exe --build -Mdir obj_dir_golden -I. \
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
  sim_main.cpp -o sim_rvslh_golden
echo "GOLDEN_BUILD_OK"
