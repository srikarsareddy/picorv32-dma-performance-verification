# PicoRV32 under DMA load

How long does a CPU load wait when a DMA copy uses the same SRAM port? Start with the smallest failure. The CPU wants one word at address `0x1000`. A two-word DMA copy gets there first.

## Replay one load

From Linux or WSL, with Verilator (tested on 5.032), Python 3, Make and a C++ compiler:

```sh
make soc-replay
```

Look at three numbers in the output: **request 23, grant 32, completion 34**. The load took 11 cycles against a target of six. Nine cycles went into waiting for the port. SRAM took the remaining two. The two-word copy (8 bytes) was the smallest failure across the tested releases. [Minimum search](soc/README.md#minimum-reproducer)

![CPU waiting for two DMA words](soc/results/minimum-waveform.svg)

## Change the arbiter

```sh
make soc-uvm
```

This runs the same 512-load loop twice. With fixed DMA priority, DMA wins every tie. With round-robin, the CPU gets the next contested grant after DMA completes a transfer. Instruction fetches share the port too. Only data loads enter the latency statistics.

| 112 bursts of 12 words | Fixed DMA | Round-robin |
|---|---:|---:|
| Median load latency | 1 cycle | 3 cycles |
| p99 load latency | 57 cycles | 3 cycles |
| Loads over six cycles | 41 of 512 | 0 of 512 |
| Cycles through the checksum store | 20,527 | 16,159 |

Round-robin helped the slowest loads, though the median went up. Both runs copied all 5,376 bytes in 40,000 cycles (0.1344 bytes/cycle). A continuously busy DMA engine would be a different experiment. [Full measurements](soc/results/runs.csv)

## Follow it in the code

```mermaid
flowchart LR
    CPU[PicoRV32] -->|fetch or data| A[Arbiter]
    DMA[DMA copy] -->|read then write| A
    A -->|one transfer| RAM[Single-port SRAM]
```

- **Who wins?** Find `select_dma` in [the SoC RTL](soc/soc.sv). The arbiter latches the winner and holds the transfer through stalls.
- **How is that checked?** The two master monitors publish their observations to `checker_sb.tick` in [the UVM bench](soc/uvm/top.sv). It predicts the owner and checks responses against a separate memory image.
- **Why two benches?** The [C++ bench](soc/bench.cpp) timestamps every read for the [Python sweep](soc/study.py). The UVM run checks its directed load timestamps against that archive. The sweep and minimum search run with `make soc-sweep`.

To see both policies on the same time axis, run `make soc-waves` and open the [GTKWave comparison](soc/README.md#watch-the-matched-uvm-runs-in-gtkwave). The [experiment notes](soc/README.md) cover the stall assumptions, latency plots and two RTL faults used to test the checkers. The underlying CPU has its own [core verification notes](docs/core-verification.md).
