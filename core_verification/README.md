# PicoRV32 (RV32IMC) UVM 1.2 + DPI-C Lockstep Verification

[Shared-SRAM performance study](../docs/experiment.md) · [Repository overview](../README.md)

SystemVerilog / UVM 1.2 verification testbench for [PicoRV32](https://github.com/YosysHQ/picorv32) (`RV32IMC` + `Zicntr` + Custom IRQ) using **RISC-V Formal Interface (RVFI)** instruction-by-instruction lockstep co-simulation against a C++17 RV32IMC reference ISS over DPI-C, **SystemVerilog Assertions (SVA)**, directed corner/trap/IRQ programs, and constrained-random instruction generation.

---

## Architecture

```text
                    +-------------------------------------------+
                    |     uvm_test (18 directed/stress/IRQ      |
                    |          + constrained-random seeds)      |
                    +---------------------+---------------------+
                                          |
        +---------------------------------+---------------------------------+
        |                                 |                                 |
+-------v--------+               +--------v--------+               +--------v--------+
|   mem_agent    |               |   irq_agent     |               |  rvfi_monitor   |
| (0..14 ws RAM) |               | (pulse/storm)   |               | (retired insns) |
+-------+--------+               +--------+--------+               +--------+--------+
        |                                 |                                 |
        | picorv32_mem_if (15 SVA)        | picorv32_irq_if (2 SVA)         |
        v                                 v                                 v
+-------------------------------------------------------------------+   +---+--------------------+
|              DUT: picorv32.v (RV32IMC + Zicntr + IRQ)             +-->| picorv32_scoreboard    |
|            (unmodified upstream RTL, RVFI enabled)                |   |  <-> spike_rv32imc ISS |
+-------------------------------------------------------------------+   | picorv32_irq_checker   |
                                    ^                                   | rvfi_cov_subscriber    |
                                    | picorv32_rvfi_if (17 SVA)         +------------------------+
```

---

## Historical core-only verification results (Verilator 5.032)

| Metric | Result | Notes |
|---|---|---|
| **Full Regression (`make regress`)** | **120 / 120 PASS** | 20 directed/stress/trap/reset/IRQ runs + 100 random seeds |
| **Instructions Verified** | **62,144** | 60,944 strict co-sim + 1,200 Zicntr checked; **0 mismatches** |
| **Functional Coverage** | **99.55% (221 / 222 bins)** | 100% of reachable bins (`waw_d1.branch` excluded: branches have no `rd`) |
| **RTL Line Coverage** | **91.09% (1309 / 1437)** | 84.48% standard build; 90.34% active core lines |
| **RTL Branch / Toggle Coverage** | **88.12% / 72.00%** | 356/404 branches, 3240/4500 signal toggles |
| **FSM State Coverage** | **75.00% (6 / 8 states)** | 100% active (`cpu_state_ld_rs2`, `cpu_state_shift` tied off by config) |
| **SVA Assertions / Covers** | **34 asserts (0 fail) / 14 / 15** | `c_retire_b2b` unreachable on non-pipelined multi-cycle FSM |

> **Simulator Notes:** Tested on **Verilator 5.032** (Ubuntu/WSL2) using the lightweight UVM shim in `tb/verilator/` and standalone C++17 RV32IMC ISS (`tb/dpi/spike_rv32imc_stub.cc`). Standard EDA Playground filelist (`sim/files.f`) is also kept; Verilator 5.032 does not report condition/expression coverage.

---

## Key Issues Caught & Fixed During Bring-Up

1. **15-bit Packing Bug in `GEN_RVC_ALU` (`tb/tests/picorv32_tests.sv`):** Original concatenation `{16'h0, 4'b1000, 1'b1, crd, funct3[1:0], crs2, 2'b01}` had 15 bits instead of 16 below `16'h0`, silently encoding `c.li` instead of `c.sub/c.xor/c.or/c.and`. Fixed to 16-bit Quadrant-1/0/2 encodings and added `rv32c_compressed_test`.
2. **Verilator Clocking Skew (`a_ready_only_with_valid`):** `clocking` modports skewed `mem_ready` by 1 cycle in Verilator; added `` `ifdef VERILATOR `` direct-edge sampling in drivers/monitors while preserving clocking blocks under `` `ifndef VERILATOR ``.
3. **RVFI Lag vs. `eoi` in `picorv32_irq_checker.sv`:** `picorv32` updates `irq_mask` during execute before RVFI broadcasts `maskirq` retirement and holds `eoi` high across the ISR; added rising-edge EOI detection + a 50-cycle grace queue.
4. **Speculative Prefetch Past `ebreak`:** Under zero-wait and long-stall memory stress tests, PicoRV32 fetches one word past `ebreak` before halting; padded directed hex binaries with trailing `ebreak` words in `scripts/build_directed_hex.py`.
5. **Hardened Reference & Checking:** Added illegal-encoding traps (`fence.i`, reserved RVC/RV32 encodings) in `spike_rv32imc_stub.cc`, added `rs1`/`rs2`/load-data/trap-side-effect/Zicntr monotonicity checks in `picorv32_scoreboard.sv`, and added reset-idle + forward-progress SVAs.

---

## Quickstart (Ubuntu / WSL2)

Prerequisites: `verilator >= 5.032`, `g++`, `python3`, `make`.

```bash
# Generate directed RV32IMC, trap, and IRQ .hex tests + run 12-test smoke suite
make smoke

# Run full 120-test regression (directed + 100 constrained-random seeds)
make regress
```

---

## Core-only directories

```text
├── rtl/picorv32.v                  # Upstream PicoRV32 RTL (unmodified)
├── tb/
│   ├── tb_top.sv                   # Parameterized top (ENABLE_IRQ_DUT, +MID_RESET_CYCLE)
│   ├── picorv32_{mem,rvfi,irq}_if.sv # Interfaces + SVA protocol & liveness checks
│   ├── dpi/                        # Spike DPI-C package & C++17 RV32IMC ISS
│   ├── verilator/                  # Lightweight UVM 1.2 shim for Verilator
│   ├── uvm_env/                    # Mem/IRQ agents, RVFI monitor, scoreboard, IRQ checker, coverage
│   └── tests/                      # Constrained-random generator + 18 directed/stress/trap/IRQ tests
├── sim/
│   ├── files.f                     # Standard SV/UVM filelist
│   ├── files_verilator.f           # Verilator filelist
│   └── directed_hex/               # 12 directed .hex programs built by build_directed_hex.py
├── scripts/
│   ├── build_directed_hex.py       # Pure-Python RV32IMC + IRQ assembler
│   └── regression.py               # Smoke & full parallel Verilator regression runner
└── Makefile
```
