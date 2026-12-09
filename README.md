# PicoRV32 SoC & Core Verification under Shared-SRAM DMA Contention

**Problem statement:** *When a PicoRV32 CPU shares a single-port SRAM with a burst DMA engine, how small a DMA copy is sufficient to push a CPU data load past a 6-cycle latency target—and how much tail latency does round-robin arbitration recover without losing achieved DMA bandwidth?*

With fixed DMA priority, an **8-byte copy** (two words) is sufficient and minimal within the declared search space to delay the first CPU load (`0x1000`) to **11 cycles**. On a matched 512-load / 5,376-byte workload, switching to **round-robin arbitration** cuts **p99 load latency from 57 to 3 cycles (`-94.7%`)**, eliminates all **41/512 deadline misses**, and completes the CPU loop **21.3% faster** at identical achieved DMA throughput (`0.1344 B/cyc`).

The repository combines two verified layers on pinned unmodified PicoRV32 RTL (`ef203c2b0a3fb793280f5114941416c425c5b461`):
1. **SoC Contention & Arbitration Verification ([`soc/`](soc/)):** Shared-SRAM arbiter (`fixed` vs. `round-robin`), DMA copy engine, cycle-level C++ minimizer (`126` archived runs), and SystemVerilog/UVM passive monitor + ownership predictor + fault-injection suite.
2. **Core RV32IMC Lockstep Verification ([`tb/`](tb/)):** UVM 1.2 + RVFI + DPI-C C++17 reference ISS (`120/120` PASS, `62,144` instructions, `0` mismatches, `99.55%` functional coverage, `91.09%` RTL line coverage, `34` SVA assertions).

---

## 1. Architecture Diagram

```mermaid
flowchart LR
    CPU["PicoRV32 CPU (RV32IMC + RVFI)"] -->|fetches and data| A["Arbiter: Fixed DMA vs. Round-Robin"]
    DMA["DMA Copy Engine"] -->|burst reads and writes| A
    A -->|one latched transfer| RAM["64 KiB Single-Port SRAM (0..2 stall mask)"]
    CPU -. CPU port samples .-> M["Passive UVM Monitors"]
    DMA -. DMA port samples .-> M
    M -->|analysis ports| SB["Ownership Predictor & Byte-Addressable Scoreboard"]
    CPU -. RVFI retirement port (core bench) .-> RVFI["UVM RVFI Monitor + 34 SVA + DPI-C ISS"]
```

---

## 2. Baseline vs. Proposed Implementation

Matched 40,000-cycle experiment: identical bare-metal RV32I loop (512 CPU loads + checksum store), 112 DMA bursts of 12 words (`5,376` payload bytes), and identical SRAM stall trace (`seed 3`, `2` stalled edges per `7`).

| Metric | Baseline: Fixed DMA Priority | Proposed: Round-Robin | Delta |
|---|---:|---:|---:|
| **p50 CPU load latency** | 1 cycle | 3 cycles | `+2 cycles` |
| **p99 CPU load latency** | 57 cycles | **3 cycles** | **`-54 cycles (-94.7%)`** |
| **Maximum CPU load latency** | 57 cycles | **4 cycles** | **`-53 cycles (-93.0%)`** |
| **Loads exceeding 6-cycle deadline** | 41 / 512 (`8.008%`) | **0 / 512 (`0%`)** | **`-41 misses (-100%)`** |
| **Completed DMA payload bandwidth** | `0.1344 B/cyc` | `0.1344 B/cyc` | `0%` (equal achieved) |
| **Reset through checksum store** | 20,527 cycles | **16,159 cycles** | **`-4,368 cycles (-21.3%)`** |
| **Functional / data-integrity errors** | 0 | **0** | Verified by C++ & UVM scoreboards |

**Underlying Core Verification (`make regress`):** `120 / 120` PASS · `62,144` retired instructions (`60,944` strict + `1,200` Zicntr validated) · `0` architectural mismatches · `99.55%` (`221/222`) functional coverage (`100%` reachable) · `91.09%` (`1309/1437`) RTL line coverage · `88.12%` branch coverage · `34` SVA assertions (`0` failures).

---

## 3. Quantitative Performance Graphs

| Latency Deadline Miss Curve (512 Matched Loads) | Achieved DMA Bandwidth vs. CPU p99 (54 Grid Runs) |
|---|---|
| ![Percentage of matched CPU loads exceeding each latency budget](soc/results/deadline-misses.svg) | ![Bandwidth versus p99 latency across 54 grid runs](soc/results/bandwidth.svg) |

*Raw datasets:* [`soc/results/runs.csv`](soc/results/runs.csv) · [`soc/results/configs.json`](soc/results/configs.json) · [`soc/results/per-read.zip`](soc/results/per-read.zip)

---

## 4. Annotated Failure Waveform (8-Byte Minimum Reproducer)

Replaying `make soc-replay` isolates the smallest failing DMA workload (**8 payload bytes** at release edge `20`). Load 0 (`0x1000`) requests at edge **23**, waits 9 cycles while the two-word DMA copy holds the fixed-priority arbiter (including SRAM stalls at edges 25–26), wins grant at edge **32**, and completes at edge **34** (**11 cycles total** vs. 6-cycle target):

![Measured minimum-case waveform with request, grant and completion marked](soc/results/minimum-waveform.svg)

To inspect the matched **Fixed Priority vs. Round-Robin** waveforms side by side in GTKWave (`275 ns -> 835 ns -> 845 ns` vs. `275 ns -> 295 ns -> 315 ns` on Load 0):

```bash
make soc-waves
gtkwave soc/build/waves/compare.vcd soc/build/waves/compare.gtkw
```

---

## 5. Verification Plan & Experimental Methodology

- **SoC Measurement Contract ([`soc/README.md#target-and-measurement-contract`](soc/README.md#target-and-measurement-contract)):**
  - *Design target:* CPU data loads should complete within `<= 6` cycles of first visibility; SRAM blocks at most 2 consecutive edges (`(t + seed) % 7 >= stalls`).
  - *Checkers:* Independent C++ scoreboard ([`soc/bench.cpp`](soc/bench.cpp)) and SystemVerilog/UVM passive monitors + ownership predictor + byte-addressable shadow SRAM ([`soc/uvm/top.sv`](soc/uvm/top.sv)) cross-verify all 512 load timestamps, DMA progression, checksum (`2,227,456` at `0x3000`), and full SRAM image.
  - *Coverage & fault injection:* `8/8` policy × simultaneous-request × stall bins, `2/2` reachable post-DMA winner bins, and `2/2` injected RTL arbitration/routing faults killed (`advance_rr` at edge 8, `wrong_route` at edge 3).
- **Core RV32IMC Verification Plan ([`docs/core-verification.md`](docs/core-verification.md)):**
  - Instruction-by-instruction RVFI lockstep against C++17 RV32IMC ISS (`tb/dpi/spike_rv32imc_stub.cc`) checking PC, insn, `rs1`/`rs2`, `rd`, 32-GPR shadow regfile, load/store data, traps, and Zicntr monotonicity, plus `34` protocol/reset/liveness SVA assertions and dedicated custom-0 IRQ verification (`picorv32_irq_checker.sv`).

---

## 6. One-Command Execution & Reproducible Experiments

Run from the repository root under **Linux or WSL** (`Verilator 5.032`, `g++`, `Python 3`, `GNU Make`; from Windows PowerShell prefix with `wsl -e`):

```bash
# One-command full-stack verification (SoC smoke + 8-byte replay + SoC UVM + Core smoke)
make verify
```

| Target | What It Runs | Evidence / Log |
|---|---|---|
| `make verify` | **One-command fast regression:** `soc-smoke`, `soc-replay`, `soc-uvm`, and core `smoke` | End-to-end SoC + Core pass check |
| `make verify-all` | **Full regression:** `soc-regression` (all stall traces), `soc-uvm`, and 120-run core `regress` | Full 62k-insn + SoC closure |
| `make soc-replay` | Replays the 8-byte minimum failure from reset and matches every CPU load to archive | [`soc/results/minimized.json`](soc/results/minimized.json) |
| `make soc-sweep` | Rebuilds all 126 simulations, 54-run matched grid, exhaustive minimum search, and SVGs | [`soc/results/runs.csv`](soc/results/runs.csv) |
| `make soc-uvm` | Runs directed + seeded UVM tests and `2/2` RTL fault-injection checks | [`soc/uvm/logs/validation.log`](soc/uvm/logs/validation.log) |
| `make soc-waves` | Captures synchronized fixed vs. round-robin VCDs (`compare.vcd` + `compare.gtkw`) | [`soc/README.md#watch-the-matched-uvm-runs-in-gtkwave`](soc/README.md#watch-the-matched-uvm-runs-in-gtkwave) |
| `make regress` | Runs 120 core RV32IMC/trap/reset/IRQ + 100-seed random tests (`62,144` insns) | [`soc/uvm/logs/core-regression.log`](soc/uvm/logs/core-regression.log) |

---

## 7. Documented Bugs, Limitations & Root-Cause Analysis

- **Bring-up bugs caught and resolved:**
  1. *SoC UVM delta-cycle race (edge 11):* Availability driver and monitor sampled different stages of the same update, causing a false `response_owner` mismatch; resolved by driving 1 time unit after negedge and sampling 1 unit later before posedge ([`soc/uvm/top.sv`](soc/uvm/top.sv)).
  2. *Core 15-bit RVC packing bug (`GEN_RVC_ALU`):* Bit-width underflow silently encoded Quadrant-1 `c.sub/xor/or/and` as `c.li`; fixed to exact 16-bit Q0/Q1/Q2 encodings ([`tb/tests/picorv32_tests.sv`](tb/tests/picorv32_tests.sv)).
  3. *Verilator clocking skew (`145 ns`):* `clocking` `#1step`/`#1` shifted `mem_ready` by 1 cycle, tripping `a_ready_only_with_valid`; resolved with `` `ifdef VERILATOR `` direct-edge sampling.
  4. *RVFI-vs-EOI lag in `picorv32_irq_checker.sv`:* `maskirq` updates internal `irq_mask` before RVFI broadcasts retirement; resolved with rising-edge EOI tracking and a bounded 50-cycle grace queue.
  5. *Speculative prefetch past `ebreak`:* Extreme stall/zero-wait tests fetched `PC_ebreak + 4`; padded directed images with trailing `ebreak` sentinels ([`scripts/build_directed_hex.py`](scripts/build_directed_hex.py)).
- **Explicit limitations:**
  - The 8-byte minimum applies to Load 0 (`PC 12`, `0x1000`), aligned word copies, and the declared 3-slot / `±6`-cycle search space on one stall trace (not a universal bound over all firmware or saturated continuous DMA).
  - The 6-cycle deadline is tighter than the 7-cycle worst-case round-robin protocol bound (`2` stalls + competing transfer + own transfer).
  - Executed on Verilator 5.032 with `tb/verilator/uvm_pkg_verilator.sv`; condition/expression coverage is `NOT_SUPPORTED` by Verilator, `c_retire_b2b` is unreachable on PicoRV32's multi-cycle FSM ($\text{CPI} \ge 2$), and `cpu_state_ld_rs2`/`cpu_state_shift` are tied off by configuration.

---

## 8. Technical Report & Repository Map

- **Concise Technical Report (Architectural Trade-Offs):** [`docs/technical-report.md`](docs/technical-report.md)
- **SoC Arbitration Study & UVM Deep Dive:** [`soc/README.md`](soc/README.md) · [`soc/interview-guide.pdf`](soc/interview-guide.pdf)
- **Core RVFI / SVA Verification Notes:** [`docs/core-verification.md`](docs/core-verification.md)

```text
├── rtl/picorv32.v                  # Pinned upstream PicoRV32 RTL (ef203c2b, unmodified)
├── soc/                            # Shared-SRAM arbiter RTL, C++ bench, UVM bench, CSV/SVG results
├── tb/                             # Core UVM env, 34 SVA assertions, DPI-C ISS, Verilator UVM shim, 18 tests
├── sim/                            # Filelists and 12 directed RV32IMC/trap/IRQ .hex programs
├── scripts/                        # Directed RV32IMC assembler & parallel core regression runner
├── docs/                           # technical-report.md, core-verification.md
└── Makefile                        # One-command verify / verify-all + granular SoC & core targets
```
