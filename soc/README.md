# Finding the smallest DMA workload that breaks a PicoRV32 load-latency target

**Eight payload bytes were sufficient and minimal in the declared search space.** A two-word DMA copy delayed the first CPU load to 11 cycles against a six-cycle target. On a separate 512-load workload, round-robin reduced p99 from 57 to 3 cycles and completed the same 5,376 DMA payload bytes in the measurement window.

## Read the project in four files

| Start here | Question to answer |
|---|---|
| [soc.sv](soc.sv) | Who owns the port when both masters request it? |
| [uvm/top.sv](uvm/top.sv) | How does the bench predict the winner and catch a wrong response? |
| [uvm/run.py](uvm/run.py) | How are matched runs, mutations, and percentiles checked? |
| [study.py](study.py) | How is the smallest failing workload found and replayed? |

For a worked trace, a hands-on verification lab and interview revision, see the [project study guide](interview-guide.pdf). The published evidence includes the archived performance CSVs, suite summaries and two mutation logs. Running the UVM suite regenerates its individual load CSVs locally.

## Reproduce

Run from the repository root under Linux or WSL with Verilator, GNU Make, a C++ compiler and Python 3. The study uses the existing pinned PicoRV32 RTL and a separate SystemVerilog SoC and C++ bench. This installation has Verilator and the original regression's UVM compatibility subset. The existing core regression retains its own build and test targets.

| Purpose | Command in Linux or WSL |
|---|---|
| CPU controls, directed timing and timeout smoke | `make soc-smoke` |
| Smoke plus overlapping-release and arbitration regression | `make soc-regression` |
| Rebuild the dataset, minimum search and plot | `make soc-sweep` |
| Replay from reset and compare every read to the archive | `make soc-replay` |

From Windows PowerShell, prefix each command with `wsl -e`. The sweep archived 126 reset-started simulations, including 54 runs in 27 matched grid pairs. [Per-run CSV](results/runs.csv) · [Per-read CSV archive](results/per-read.zip) · [Run configs and seeds](results/configs.json) · [Compiler versions and source hashes](results/versions.txt).

## Target and measurement contract

- **Design target, fixed before the sweep.** A CPU data read should complete within six cycles of first visibility. SRAM can block at most two consecutive completion edges, so grant-to-completion takes one to three cycles. The service requirement budgets another three cycles for arbitration. This is a latency objective under contention. An implementation can exceed the arbitration budget.
- **Clock convention.** Edge 0 is the first active rising edge after four reset edges. A request starts on the first edge with native CPU valid, read strobes zero and the instruction flag clear. The idle arbiter latches a grant on edge G. The earliest handshake is G+1. Completion C requires the latched owner and available SRAM. Wait = G−R, service = C−G and total = C−R. The monitor keeps the request open until its handshake, including all consecutive valid edges.
- **Policies.** A gives DMA every contested grant. B chooses the opposite of the last completed owner when both request, with DMA winning the first tie. Every transfer gets a fresh decision on the first idle edge after completion. No same-edge handoff occurs. Address, write strobes, data and owner are latched through stalls.
- **Injected SRAM scenarios.** The port accepts completion on edge t when `(t + seed) % 7 >= stalls`, with seed 3 and stalls in {0, 1, 2}. The mask advances every clock, including idle cycles. For each A/B pair only the arbitration policy changes.
- **Traffic and window.** Each timestamped release adds a burst of words to a contiguous copy descriptor. Demand becomes visible the next edge and stays asserted while work is queued. Each word offers a source read followed by a destination write. Overlapping releases can merge into continuous demand. An offered burst has no bus-ownership guarantee. Bandwidth counts four bytes once per completed destination write over edges 0–39,999, including idle time. Each finished CPU loop stops issuing at the checksum mailbox. Loop cycles count from reset release through that store, inclusive, including startup.
- **Statistics.** p50 and p99 use sorted completed-read latencies at one-based ranks ceil(0.50n) and ceil(0.99n). With 512 reads, p99 is the 507th. A completed miss has latency >6. Miss rate divides completed misses by completed reads. The CSV separately reports unfinished reads, unfinished reads already over target, and CPU timeouts. An injected 32-edge cutoff ended with zero completed reads, one overdue open read, eight copied bytes and a timeout. Its percentiles and miss rate are blank.

## Matched A/B measurement

Both runs released 112 bursts of 12 words at edges 22 + 97i, i = 0…111, with two stalled edges per seven. Both verified all 512 ordered CPU loads and the checksum. There were zero unfinished reads. Under the same mask, both CPU-only controls completed in 14,364 cycles with p50/p99/max of 1/1/1 and zero misses. The deterministic control happened to align its loads with available SRAM.

| Metric | A · fixed DMA | B · round-robin | B − A | Relative change |
|---|---:|---:|---:|---:|
| p50 load latency, cycles | 1 | 3 | +2 | +200.0% |
| p99 load latency, cycles | 57 | 3 | −54 | −94.7% |
| Maximum load latency, cycles | 57 | 4 | −53 | −93.0% |
| Completed reads | 512 | 512 | 0 | 0% |
| Completed target misses | 41 | 0 | −41 | −100% |
| Miss rate | 8.008% | 0% | −8.008 percentage points | −100% |
| Completed DMA bytes/cycle | 0.1344 | 0.1344 | 0 | 0% |
| Reset through checksum store, cycles | 20,527 | 16,159 | −4,368 | −21.3% |

Round-robin raised the median by two cycles while lowering the tail. Both descriptors drained within the fixed window, so the measured average DMA throughput cost was zero. This experiment measures a finite workload over a common window. [Matched runs and control](results/runs.csv).

Each step below counts the percentage of the 512 loads exceeding the budget on the horizontal axis. At six cycles the rates are 8.008% for fixed DMA priority and zero for round-robin.

![Percentage of matched CPU loads exceeding each latency budget](results/deadline-misses.svg)

## Minimum reproducer

The failure predicate is load ordinal 0, instruction at byte PC 12, data address 0x1000, latency >6 under A with seed 3 and stalls 2. Every trial uses the same binary, initialized SRAM, absolute availability trace and window. Candidate workloads retain any subset of the original three release slots, shorten each retained burst to 1…12 whole words, and move each retained release by −6…+6 cycles. Payload is the sum of copied word sizes.

| Fixed-priority case | Release edges | Bursts | Payload | Request / grant / completion | Load 0 latency |
|---|---|---:|---:|---|---:|
| Original | 22, 119, 216 | 3 | 144 B | 23 / 79 / 80 | 57 cycles |
| Minimum | 20 | 1 | 8 B | 23 / 32 / 34 | 11 cycles |
| Change | | −2 (−66.7%) | −136 B (−94.4%) | | −46 (−80.7%) |

Removing the last two bursts one at a time preserved the identified miss. Shortening the remaining burst and sweeping phase produced the two-word witness. Exhaustive lower-cost replay covered the empty descriptor and all 39 single-word placements (three slots × 13 phases). None missed on load 0. These exhaust every representable payload below eight bytes. The minimum applies to this predicate, word granularity and search space. [Minimum config](results/minimized.json) · [Search outcomes](results/runs.csv).

### Read 0 timing excerpt

![Minimum failure sampled at each active edge](results/minimum-waveform.svg)

| Edge | Observed event in the minimum |
|---:|---|
| 22 | DMA receives the grant to read its first source word. |
| 23 | CPU data read at 0x1000 first appears. The first DMA read completes. |
| 24–27 | DMA wins the destination-write grant. Edges 25 and 26 stall before completion at 27. |
| 28–31 | The second DMA read and write each take a grant and a completion edge. |
| 32 | CPU wins the grant. |
| 33–34 | SRAM stalls at 33. CPU completes at 34. |

The CPU waited nine cycles for its grant and spent two in service. The smoke test independently checks the edge arithmetic with a two-word release at edge 22. Its four DMA grant/completion pairs are 23/24, 25/27, 28/29 and 30/31, followed by the CPU at 32/34. [Per-edge minimum trace](results/minimized-trace.csv).

## Bandwidth and burst shape

The grid varies burst size (1, 4, 12 words), launch phase (−2, 0, +2 edges) and stall bound (0, 1, 2). Phase zero means release one edge before the first CPU-only loop load on that trace. Larger markers represent multiple runs with the same coordinates.

![CPU p99 in cycles versus completed DMA payload bytes per cycle](results/bandwidth.svg)

A separate fixed-priority test released 256 single words every 48 cycles or 32 eight-word bursts every 384 cycles, starting at edge 22 on the two-stall trace. Each offered 1,024 bytes and completed exactly 1,024 bytes in 40,000 cycles.

| Traffic | Achieved B/cycle | CPU reads | p99 cycles | Maximum cycles | Misses |
|---|---:|---:|---:|---:|---:|
| 1 word per release | 0.0256 | 512 | 6 | 6 | 0 |
| 8 words per release | 0.0256 | 512 | 3 | 40 | 4 |

At equal achieved bandwidth, grouping the words lowered p99 by three cycles (50%) and raised the maximum by 34 (566.7%). Only four reads missed in the grouped case, too few to reach rank 507. The miss rate rose by 0.781 percentage points from zero (relative change N/A).

## Root causes and limits

**Performance failure.** Under fixed priority, each new grant can go to DMA while the CPU keeps its request asserted. In the minimum trace the first destination write stalls at edges 25 and 26. The following DMA read and write win again. The CPU waits nine edges to win its grant, then needs two more edges to complete. Round-robin changes who wins the next contested grant after a DMA completion. In the larger matched test this reduces the tail while the median rises.

**Bench bring-up bug.** During UVM integration the clean directed run initially reported a response-owner mismatch at edge 11. The availability driver and the monitor could observe different stages of the same signal update. The bench now applies stimulus one time unit after the falling edge and samples one unit later, before the active rising edge. The directed UVM regression compares every load timestamp against the independent performance archive. The two deliberately injected RTL faults and their first failing checkers are documented below.

**Scope.** The eight-byte minimum applies to the identified first load, aligned word copies, three retained-or-dropped release slots and the declared phase range on one memory trace. The six-cycle deadline is a design objective. Results are simulation cycles for one firmware loop, and the finite DMA workloads measure achieved bandwidth over a 40,000-cycle window. Saturated DMA throughput, silicon timing and a worst-case guarantee over all firmware remain outside the experiment.

## Implementation and checks

The bare-metal RV32I loop sums 512 words initialized to 17i+7 and writes 2,227,456 to 0x3000. Code starts at zero, the CPU array at 0x1000, DMA source at 0x4000 and destination at 0x8000 in a 64 KiB shared word-addressed SRAM. Instruction fetches traverse the same arbiter. The bench checks CPU load order and values, checksum, DMA address progression and data, grant/handshake accounting, owner stability, response routing, and all SRAM words against a shadow memory after each run. Every full-window run also checks that all offered payload completed.

PicoRV32 is pinned to revision `ef203c2b0a3fb793280f5114941416c425c5b461`. The build verifies the RTL hash and little-endian firmware binary hash and checks the simulated hex image against the binary. [Firmware generator](firmware.py) · [Program binary](loop.bin) · [SoC RTL](soc.sv) · [Scoreboard](bench.cpp) · [Experiment driver](study.py).

**Résumé bullet:** Built a PicoRV32 shared-SRAM verification bench, proved an 8-byte DMA minimum for a six-cycle load-target miss in a bounded search, and measured a 94.7% p99 reduction with round-robin at 0.1344 completed DMA bytes/cycle.

Replay the minimum from Windows PowerShell at the repository root with `wsl -e make soc-replay`.

## SystemVerilog/UVM SoC verification

### Build flow

```mermaid
flowchart TD
  C["wsl -e make soc-uvm"] -->|invokes| M["Makefile · soc-uvm"]
  M -->|invokes| P["soc/uvm/run.py"]
  P -->|compiles with Verilator --binary --timing --assert| F["soc/uvm/files.f"]
  F -->|includes| U["tb/verilator/uvm_pkg_verilator.sv"]
  F -->|elaborates| T["soc/uvm/top.sv · fabric_top"]
  F -->|compiles| D["soc/soc.sv + rtl/picorv32.v"]
  T -->|links generated C++ and Verilator runtime| E["soc/build/uvm/Vfabric_top"]
  P -->|runs with seed and policy| E
```

### One test at runtime

```mermaid
flowchart TD
  V["soc/uvm/top.sv · scenario.body"] -->|starts firmware after reset| C["soc/loop.hex · lw at PC 12 on rtl/picorv32.v"]
  V -->|program_words| D["soc/soc.sv · DMA read/write engine"]
  V -->|sram_agent.respond| S["soc/soc.sv · SRAM available"]
  C -->|requests| A["soc/soc.sv · select_dma, busy, owner"]
  D -->|requests| A
  A -->|holds transfer until available| S
  C -->|sample CPU port| M["soc/uvm/top.sv · master_monitor.sample"]
  D -->|sample DMA port| M
  M -->|publishes via analysis ports| B["soc/uvm/top.sv · checker_sb.tick"]
  S -->|returns read data and completion| B
  B -->|writes timestamps| R["soc/uvm/logs/p0_s3_r0_clean.csv"]
  R -->|reads CSV| P["soc/uvm/run.py · run"]
```

Replay this directed pair with the suite command `wsl -e make soc-uvm`. The existing minimized C++-bench replay is `wsl -e make soc-replay`.

1. The directed virtual sequence holds reset for four edges. It programs 12 DMA words at edge 22 and drives a common availability mask for 40,000 edges.
2. The CPU issues the first data load for address 0x1000. Both masters' monitors publish the pre-edge samples. Instruction fetches use the same arbitration path.
3. The scoreboard latches the request time, predicts grants from the previous completed owner, and retains the winning payload until a predicted response. It checks returned data against a byte-addressable shadow initialized from the firmware and array formulas.
4. At completion it records request, grant, completion and their differences. Python sorts all completed data loads for the nearest-rank percentiles. C++ DPI retirement checking remains in the existing core-only target; the SoC UVM run uses the repo's SystemVerilog UVM compatibility package and native fabric observations.

The reactive SRAM agent owns the availability input; the existing RTL SRAM owns data storage and read responses. Both seeded policies consume the same cycle-indexed pseudorandom stream, with at most two consecutive unavailable edges. After a grant, completion takes at most three edges. A continuously requesting round-robin master can wait through one competing grant and completion, then its own grant and completion (at most seven cycles from visibility). The six-cycle performance deadline is tighter than this protocol bound.

### UVM measurements and bench validation

For load 0 in the walkthrough, the fixed-priority CSV records **23 → 79 → 80** (56 cycles arbitration + 1 service). Round-robin records **23 → 25 → 27** (2 + 2). The driver checks every timestamp and latency field for all 512 loads per policy against the independently collected C++ performance archive.

| Directed seed 3, 40,000 edges | Fixed DMA | Round-robin | Change |
|---|---:|---:|---:|
| CPU p50 / p99 / max, cycles | 1 / 57 / 57 | 3 / 3 / 4 | +2 / −54 / −53 |
| Misses above 6 cycles / eligible loads | 41 / 512 | 0 / 512 | −41 misses, −8.008 percentage points |
| Completed DMA payload bytes/cycle | 0.1344 | 0.1344 | 0 |
| Reset release through checksum completion, cycles | 20,527 | 16,159 | −4,368 |
| Functional failures / timeouts | 0 / 0 | 0 / 0 | 0 / 0 |

p99 uses sorted latency at one-based rank 507. Both policies also passed random seeds 19 and 43 with zero timeouts or functional failures. Across these six clean tests the policy × simultaneous-request × active-stall cross hit **8/8** bins. The winner cross after a completed DMA transfer with both requesting hit **2/2 reachable** bins. Fixed priority must choose DMA and round-robin must choose CPU; the opposite two outcomes violate the grant rule. The scoreboard checks that rule at every grant.

| Isolated RTL fault, round-robin seed 19 | First checker | Active edge | PowerShell replay |
|---|---|---:|---|
| Advance RR history during a stall | rr_history | 8 | `wsl -e make soc-uvm "ARGS=--fault advance_rr --seed 19"` |
| Swap CPU/DMA response routing | response_owner | 3 | `wsl -e make soc-uvm "ARGS=--fault wrong_route --seed 19"` |

Detected **2/2**, survivors **0**. Replay the identical clean schedule with `wsl -e make soc-uvm "ARGS=--fault clean --seed 19"`. Mutations are gated by the UVM filelist define and selected one at a time. The first mutation is detected by direct observation of arbitration history before the next transfer can overwrite it.

The logged clean core regression passed **120/120** with zero retirement mismatches. The existing C++ performance harness runs the minimization and replay; the SystemVerilog/UVM harness produced the directed and random measurements in this section. [UVM and performance validation log](uvm/logs/validation.log) · [Core regression log](uvm/logs/core-regression.log) · [Per-test logs and load CSVs](uvm/logs).

### Watch the matched UVM runs in GTKWave

From WSL in the repository root:

```bash
make soc-waves
gtkwave soc/build/waves/compare.vcd soc/build/waves/compare.gtkw
```

The upper signal group is fixed priority and the lower group is round-robin. The comparison contains the first microsecond of two actual Verilator VCD captures. The full runs are in the same directory as `fixed.vcd` and `round-robin.vcd`. Each run checks all 512 load timestamps against the archived workload.

Follow the first CPU data load at address 0x1000. Read the handshake levels **immediately before** each rising clock edge. Edge 0 is at 45 ns and the period is 10 ns.

| Event | Fixed DMA priority | Round-robin |
|---|---:|---:|
| First visible request sampled | 275 ns (edge 23) | 275 ns (edge 23) |
| Load grant sampled | 835 ns (edge 79) | 295 ns (edge 25) |
| Load completion sampled | 845 ns (edge 80) | 315 ns (edge 27) |

Watch `cpu_load` stay high in the fixed-priority group while `dma_request` is asserted. Round-robin grants the CPU during continuing DMA demand. Measuring between the request and completion clock edges gives 570 ns versus 40 ns, or 57 versus 4 cycles for this load. The p99 result summarizes all 512 loads separately.
