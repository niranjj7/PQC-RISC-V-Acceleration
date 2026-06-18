# RVSLH — SLH-DSA acceleration on a customized RISC-V core

Hardware/software co-design accelerating the post-quantum signature standard
**SLH-DSA** (FIPS 205, SPHINCS+) on a customized **cv32e40p** RISC-V core with
SIMD/Keccak extensions, targeting a Xilinx Artix-7 (`xc7a35t`) FPGA.

## Contents

| Path               | Description                                                              |
| ------------------ | ------------------------------------------------------------------------ |
| `cv32e40p_rvslh/`  | Customized cv32e40p core (RTL) with the SLH-DSA / SIMD-Keccak extensions |
| `simd_sw/`         | SIMD software (Keccak / SLH-DSA reference + accelerated C)               |
| `verilator_tb/`    | Verilator testbench harness, test vectors, and engine variants          |
| `report/`          | Write-ups: report, profiling, Pareto size/throughput analysis           |

## Dependencies (not vendored here)

Clone these separately alongside this repo:

- [openhwgroup/cv32e40p](https://github.com/openhwgroup/cv32e40p) — base RISC-V core
- [sphincs/sphincsplus](https://github.com/sphincs/sphincsplus) — SLH-DSA reference
- [verilator/verilator](https://github.com/verilator/verilator) — simulator
- [riscv-collab/riscv-gnu-toolchain](https://github.com/riscv-collab/riscv-gnu-toolchain) — toolchain

Build outputs (`obj_*/`, `vivado_project/`, toolchain) are intentionally not tracked.
