# =============================================================================
# Makefile - PicoRV32 (RV32IMC) UVM + DPI-C Lockstep Verification
# =============================================================================
PYTHON ?= python3

.PHONY: help directed-hex build smoke regress clean

help:
	@echo "Targets:"
	@echo "  make compare       - Compare fixed priority and round-robin on the same workload"
	@echo "  make soc-replay    - Replay the 8-byte DMA failure and compare every CPU load"
	@echo "  make soc-smoke     - Check the SoC controls, timing monitor and timeout"
	@echo "  make soc-regression - Run both policies across three SRAM stall traces"
	@echo "  make soc-sweep     - Rebuild the matched grid, minimum search and figures"
	@echo "  make soc-uvm       - Run directed, seeded and RTL mutation tests"
	@echo "  make soc-waves     - Capture the matched UVM workloads for GTKWave"
	@echo "  make directed-hex  - Generate directed RV32IMC, trap, and IRQ .hex tests"
	@echo "  make build         - Compile Vtb_top and Vtb_top_irq with Verilator"
	@echo "  make smoke         - Run fast 12-test smoke suite"
	@echo "  make regress       - Run full 120-test regression (directed + 100 random seeds)"
	@echo "  make clean         - Remove temporary logs and waveforms"

directed-hex:
	$(PYTHON) core_verification/scripts/build_directed_hex.py

build: directed-hex
	$(PYTHON) -c "import sys; sys.path.insert(0, 'core_verification/scripts'); import regression; regression.build_binaries(rebuild=True)"

smoke: directed-hex
	$(PYTHON) core_verification/scripts/regression.py --tier smoke

regress: directed-hex
	$(PYTHON) core_verification/scripts/regression.py --tier closure

clean:
	rm -rf core_verification/sim/work core_verification/sim/csrc core_verification/sim/simv* core_verification/sim/*.daidir core_verification/sim/*.log core_verification/sim/*.vcd \
	       core_verification/sim/*.wlf core_verification/sim/*.ucdb core_verification/sim/*.fsdb core_verification/sim/regress_logs core_verification/sim/libspike_dpi.so core_verification/reports build

.PHONY: soc-smoke soc-regression soc-sweep soc-replay
soc-smoke soc-regression soc-sweep soc-replay:
	$(PYTHON) verification/perf/study.py $(patsubst soc-%,%,$@)

.PHONY: compare soc-uvm
compare:
	@$(PYTHON) verification/uvm/run.py --compare

soc-uvm:
	$(PYTHON) verification/uvm/run.py $(ARGS)

.PHONY: soc-waves
soc-waves:
	$(PYTHON) verification/uvm/run.py --waves
