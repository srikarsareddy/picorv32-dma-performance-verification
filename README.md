# PicoRV32 under DMA load

How small a DMA copy can push a CPU load past a six-cycle deadline? PicoRV32 and a DMA copy engine compete for one SRAM port. The CPU runs a loop with a known checksum while DMA copies between separate buffers. The experiment changes which master wins a tie and measures the effect on CPU data reads.

## Replay one missed deadline

From the repository root on Linux or WSL, with Python 3, GNU Make, a C++ compiler and Verilator (tested with 5.032):

```sh
make soc-replay
```

Follow the first read of `0x1000`: request **23**, grant **32**, completion **34**. Nine cycles went into waiting for the port and two into SRAM service. A two-word (8-byte) copy was enough. The empty schedule and all 39 legal one-word placements passed, making eight bytes the minimum within this search. [Search bounds and trace](docs/experiment.md#minimum-reproducer)

![First load under fixed DMA priority](results/minimum-waveform.svg)

## Compare the arbiters

```sh
make compare
```

This is a separate workload: two clean UVM runs, identical firmware, 112 DMA releases and the same SRAM availability on each clock. The command prints one table.

| 512 completed loads | Fixed DMA priority | Round-robin |
|---|---:|---:|
| Median / p99 / maximum, cycles | 1 / 57 / 57 | 3 / 3 / 4 |
| Loads over six cycles | 41 / 512 | 0 / 512 |
| Completed DMA bytes/cycle | 0.1344 | 0.1344 |
| Cycles through checksum store | 20,527 | 16,159 |

**Conclusion.** For this loop, choose round-robin when meeting the six-cycle deadline matters more than the two-cycle increase in median latency. Both policies drained the finite DMA workload within the same 40,000-cycle window. Saturated throughput remains an open measurement.

![Fraction of loads exceeding each cycle budget](results/deadline-misses.svg)

## Inspect the design

```mermaid
flowchart LR
    CPU[PicoRV32] -->|instructions and data| A[Arbiter]
    DMA[DMA copy engine] -->|source reads and destination writes| A
    A -->|one transfer at a time| RAM[Single-port SRAM]
```

| Start here | What to look for |
|---|---|
| [rtl/soc.sv](rtl/soc.sv) | `select_dma` chooses the winner. The grant latches the owner until SRAM completes the transfer. |
| [firmware/](firmware/) | The 512-load loop, the pinned binary, and the hex image loaded into SRAM. |
| [verification/perf/](verification/perf/) | The C++ bench timestamps loads. The Python sweep searches burst sizes and release phases from reset. Run `make soc-sweep` to regenerate the data. |
| [verification/uvm/scoreboard.svh](verification/uvm/scoreboard.svh) | `checker_sb.tick` independently predicts ownership and checks the data returned to each master. Run `make soc-uvm` for directed, seeded and mutation tests. |
| [results/](results/) | Raw read timestamps, workload configs, measured figures and regression evidence. |

To see where the two policies diverge on the same load, run `make soc-waves` and follow the [GTKWave walkthrough](docs/experiment.md#watch-the-matched-uvm-runs-in-gtkwave). The [experiment notes](docs/experiment.md) explain the stall model, the equal-bandwidth test and the injected faults. The [core-only regression](core_verification/README.md) checks instruction retirement separately.
