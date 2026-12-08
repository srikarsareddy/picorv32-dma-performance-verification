# PicoRV32 SoC verification under DMA contention

**How small a DMA copy can make a CPU load exceed six cycles?** With fixed DMA priority, an **8-byte copy** delayed the first load to **11 cycles**. Replaying every lower-cost candidate established the minimum for this firmware, SRAM trace and bounded release schedule.

The project adds a DMA engine, shared SRAM, selectable arbitration and two independent benches to a pinned PicoRV32 core. A C++ cycle-level bench minimizes the failing traffic. A SystemVerilog/UVM bench predicts ownership, checks data integrity and cross-checks all load timestamps on the matched workload. [RTL](soc/soc.sv) · [UVM bench](soc/uvm/top.sv) · [Experimental methodology](soc/README.md#target-and-measurement-contract)

```mermaid
flowchart LR
    CPU["PicoRV32 CPU"] -->|fetches and data| A["Arbiter: fixed or round-robin"]
    DMA["DMA copy engine"] -->|reads and writes| A
    A -->|one latched transfer| RAM["64 KiB single-port SRAM"]
    CPU -. CPU port samples .-> M["Passive UVM monitors"]
    DMA -. DMA port samples .-> M
    M -->|analysis ports| SB["Ownership predictor and byte-addressable scoreboard"]
```

## What changing the arbiter bought

Same program, initial memory, DMA schedule, SRAM stall trace and 40,000-cycle window. Each run completed 512 CPU data loads and copied 5,376 DMA payload bytes.

| Measure | Fixed DMA priority | Round-robin |
|---|---:|---:|
| Median / p99 / maximum load latency, cycles | 1 / 57 / 57 | 3 / 3 / 4 |
| Loads over the six-cycle deadline | 41 / 512 | 0 / 512 |
| Completed DMA payload, bytes/cycle | 0.1344 | 0.1344 |
| Reset through checksum store, cycles | 20,527 | 16,159 |

Round-robin cut p99 by 54 cycles and raised the median by two. Both copies drained within the window, so this experiment establishes equal **achieved** bandwidth for this workload. [Per-run measurements](soc/results/runs.csv) · [Bandwidth versus p99 across 54 grid runs](soc/results/bandwidth.svg)

## Replay the smallest failure

Run from the repo root under Linux or WSL with Python 3, GNU Make, a C++ compiler and Verilator (tested with 5.032).

```bash
make soc-replay
```

Look for load 0 at 0x1000. It requests at edge **23**, wins the grant at **32**, and completes at **34**. Nine cycles of arbitration wait plus two of SRAM service explain the miss. This two-word copy isolates one failure; the table above uses a separate 112-burst workload.

![Measured minimum-case waveform with request, grant and completion marked](soc/results/minimum-waveform.svg)

## Inspect or reproduce the evidence

| Engineering question | Run from the repository root | Evidence |
|---|---|---|
| Does the monitor time a known load and expose an unfinished read? | `make soc-smoke` | [Measurement contract](soc/README.md#target-and-measurement-contract) |
| Is eight bytes minimal within the search space? | `make soc-sweep` | [Search bounds and lower-cost cases](soc/README.md#minimum-reproducer) |
| Do the checkers detect broken RTL? | `make soc-uvm` | [Faults, first failing edges and clean controls](soc/README.md#uvm-measurements-and-bench-validation) |
| Where do the two policies diverge on the same load? | `make soc-waves` | [Open the synchronized GTKWave comparison](soc/README.md#watch-the-matched-uvm-runs-in-gtkwave) |
| Does core instruction retirement still match the reference ISS? | `make regress` | [120-run closure log](soc/uvm/logs/core-regression.log) |

The [SoC technical report](soc/README.md) includes build and runtime diagrams, assumptions, percentile definitions, the equal-bandwidth experiment and root-cause analysis. The [core-only verification notes](docs/core-verification.md) document the underlying RVFI environment and its bring-up bugs.
