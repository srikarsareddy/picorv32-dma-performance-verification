# Technical Report: PicoRV32 Shared-SRAM Arbitration & Verification Trade-Offs

[Repository overview](../README.md) · [SoC study details](../soc/README.md) · [Core RVFI verification notes](core-verification.md)

---

## 1. Problem Statement & Design Objective

When a low-area RISC-V processor (`PicoRV32`) shares a single-port SRAM with a burst-capable DMA copy engine, arbitration policy directly governs tail memory latency. This project quantifies two questions on pinned upstream RTL (`ef203c2b0a3fb793280f5114941416c425c5b461`):

1. **Failure threshold:** What is the smallest DMA copy that forces a CPU data load past a **6-cycle** latency target under fixed DMA priority?
2. **Mitigation trade-off:** What does replacing fixed DMA priority with **round-robin arbitration** cost in median latency, DMA throughput, and hardware complexity?

Exhaustive bounded replay establishes **8 payload bytes** (a 2-word copy) as the minimum failing workload for the first load (`0x1000`, delayed to **11 cycles** vs. 6-cycle target). On the matched 512-load / 5,376-byte workload, round-robin cuts **p99 load latency from 57 to 3 cycles (`-94.7%`)** and eliminates all **41/512 deadline misses** while completing the same DMA payload (`0.1344 bytes/cycle`) in the 40,000-cycle window.

---

## 2. Architectural Trade-Offs

### 2.1 Fixed DMA Priority (Baseline) vs. Round-Robin (Proposed)

| Dimension | Baseline: Fixed DMA Priority | Proposed: Round-Robin | Engineering Trade-Off |
|---|---|---|---|
| **Median CPU load latency (p50)** | **1 cycle** | 3 cycles (`+2`) | Round-robin occasionally yields the port on a single-cycle contention tie, raising the common-case median by 2 cycles. |
| **Tail CPU load latency (p99 / max)** | 57 / 57 cycles | **3 / 4 cycles** (`-94.7%` / `-93.0%`) | Fixed priority starves the CPU across an entire multi-word DMA burst; round-robin caps starvation to one competing transfer. |
| **Deadline misses (`> 6` cycles)** | 41 / 512 (`8.008%`) | **0 / 512 (`0%`)** | Meets the 6-cycle design objective across the entire matched workload. |
| **Achieved DMA bandwidth (40k window)** | `0.1344 B/cyc` | `0.1344 B/cyc` (`0%` delta) | Because both policies drain all 5,376 bytes inside the 40,000-cycle window, finite-workload DMA throughput is unchanged. |
| **CPU loop completion (reset -> checksum)** | 20,527 cycles | **16,159 cycles (`-21.3%`)** | Eliminating burst stalls lets the CPU finish 4,368 cycles earlier, improving system-level responsiveness. |
| **Arbiter state & area** | Stateless priority mux | +1 bit (`last_owner`) | Negligible logic overhead; requires holding `last_owner` strictly on transfer completion (mutated and verified via `advance_rr`). |

### 2.2 Single-Port Latched Arbiter vs. Zero-Cycle Combinational Handoff

In [`soc/soc.sv`](../soc/soc.sv), the idle arbiter latches a grant on rising edge `G` and holds address, write strobes, write data, and owner steady through SRAM stalls (`0..2` consecutive unavailable cycles) until completion `C >= G + 1`. No same-edge handoff occurs.
- **Why latched:** Breaks combinational request-to-SRAM timing paths and guarantees bus stability under backpressure without adding a full crossbar or dual-port SRAM.
- **Latency bound consequence:** With at most 2 consecutive SRAM stall cycles, one transfer takes at most 3 cycles (`G -> C`). Under round-robin, a continuously requesting master can wait through one competing transfer plus its own (up to **7 cycles** from visibility). Thus, the **6-cycle** latency target is intentionally tighter than the 7-cycle worst-case protocol bound — verifying that typical contention stays below the worst-case envelope rather than assuming immunity.

### 2.3 Dual Verification Harness Trade-Offs (C++ Bench vs. SystemVerilog/UVM + Core RVFI)

Rather than relying on one monolithic testbench, verification is split by what each layer does best:

1. **Cycle-level C++ harness ([`soc/bench.cpp`](../soc/bench.cpp), [`soc/study.py`](../soc/study.py)):** High-throughput sweep & minimization across **126 reset-started simulations** (including 54 matched grid runs and exhaustive 40-case lower-cost replay below 8 bytes).
2. **SystemVerilog/UVM SoC bench ([`soc/uvm/top.sv`](../soc/uvm/top.sv), [`soc/uvm/run.py`](../soc/uvm/run.py)):** Passive monitors + ownership predictor + byte-addressable shadow SRAM cross-checking every single one of the 512 load timestamps against the independent C++ archive, plus RTL fault injection (`advance_rr` caught at edge 8, `wrong_route` caught at edge 3).
3. **Core-only RVFI + DPI-C Lockstep UVM bench ([`tb/`](../tb/)):** Verifies unmodified `rtl/picorv32.v` (`RV32IMC` + `Zicntr` + Custom IRQ) across **120 tests / 62,144 retired instructions** (`0` mismatches, `99.55%` functional coverage, `91.09%` RTL line coverage, `34` SVA assertions).

**Why separate core RVFI from SoC contention?** Running full DPI-C ISA lockstep + 100 random instruction seeds directly on the core isolates ISA/microarchitectural correctness (ALU corners, compressed encodings, misaligned traps, Zicntr, IRQ), while the SoC UVM bench isolates bus arbitration, response routing, and SRAM stall timing without confounding ISA bugs with fabric bugs.

---

## 3. Root-Cause Analysis of Real Bring-Up Bugs

| Layer | Symptom | Root Cause | Resolution |
|---|---|---|---|
| **SoC UVM Bench** | Clean directed run failed `response_owner` at edge 11 | Availability driver and passive monitor observed different delta-cycle stages of the same signal update | Drive stimulus 1 time unit after negedge; sample 1 time unit later before active posedge (`soc/uvm/top.sv`). |
| **Core Random Gen** | `GEN_RVC_ALU` emitted `c.li` instead of `c.sub`/`c.xor`/`c.or`/`c.and` | Packed concatenation summed to 15 bits instead of 16 below `16'h0`, shifting bits `[15:13]` | Fixed to exact 16-bit Q0/Q1/Q2 encodings and added `rv32c_compressed_test` (`tb/tests/picorv32_tests.sv`). |
| **Core Verilator Port** | `a_ready_only_with_valid` failed at `145 ns` | Verilator 5.032 `clocking` `#1step`/`#1` skewed `mem_ready` by 1 cycle | Added `` `ifdef VERILATOR `` direct-edge sampling in drivers/monitors while keeping clocking blocks under `` `ifndef VERILATOR ``. |
| **Core IRQ Checker** | False `[IRQ_CHK_MASK]` errors on valid ISR entry | PicoRV32 updates `irq_mask` in execute a few cycles before RVFI broadcasts `maskirq` retirement and holds `eoi` high across the ISR | Added rising-edge EOI tracking (`eoi & ~prev_eoi`) and a bounded 50-cycle RVFI grace queue (`tb/uvm_env/picorv32_irq_checker.sv`). |
| **Core Stress Tests** | `[MEM_UNINIT]` at `PC_ebreak + 4` under 0-wait & long stalls | Speculative prefetch fetches one word past terminating `ebreak` before trap halts fetch | Appended 4 sentinel `ebreak` words in `scripts/build_directed_hex.py`. |

---

## 4. Scope & Limitations

- **Bounded minimality:** The 8-byte minimum is proved for load 0 (`PC 12`, `0x1000`), aligned word copies, 3 release slots, phase offsets `-6..+6`, and the declared SRAM stall trace (`seed 3`, `stalls 2`). It is not a universal worst-case bound over arbitrary firmware or saturated continuous DMA traffic.
- **Tooling scope:** All runs execute on open-source **Verilator 5.032** with `tb/verilator/uvm_pkg_verilator.sv`. Verilator does not emit condition/expression coverage (`NOT_SUPPORTED`).
- **Microarchitectural waivers:** `c_retire_b2b` (0 hits) is unreachable because PicoRV32 is a non-pipelined multi-cycle FSM ($\text{CPI} \ge 2$); `cpu_state_ld_rs2` and `cpu_state_shift` (`6/8` FSM states) are tied off by `ENABLE_REGS_DUALPORT=1` and `BARREL_SHIFTER=1`; `v2.hazard.waw_d1.branch` (`221/222` bins) is impossible because branches never write `rd`.
