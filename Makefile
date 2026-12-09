# =============================================================================
# Makefile - PicoRV32 (RV32IMC) UVM + DPI-C Lockstep Verification
# =============================================================================
PYTHON ?= python3

.PHONY: help directed-hex build smoke regress clean verify verify-all

help:
	@echo "Targets:"
	@echo "  make verify         - One-command full-stack check (soc-smoke, soc-replay, soc-uvm, core smoke)"
	@echo "  make verify-all     - Full regression across SoC policies, UVM suite, and 120-run core closure"
	@echo "  make soc-replay     - Replay the 8-byte DMA failure and compare every CPU load"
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
	$(PYTHON) scripts/build_directed_hex.py

build: directed-hex
	$(PYTHON) -c "import sys; sys.path.insert(0, 'scripts'); import regression; regression.build_binaries(rebuild=True)"

smoke: directed-hex
	$(PYTHON) scripts/regression.py --tier smoke

regress: directed-hex
	$(PYTHON) scripts/regression.py --tier closure

clean:
	rm -rf sim/work sim/csrc sim/simv* sim/*.daidir sim/*.log sim/*.vcd \
	       sim/*.wlf sim/*.ucdb sim/*.fsdb sim/regress_logs sim/libspike_dpi.so reports

.PHONY: soc-smoke soc-regression soc-sweep soc-replay
soc-smoke soc-regression soc-sweep soc-replay:
	$(PYTHON) soc/study.py $(patsubst soc-%,%,$@)

.PHONY: soc-uvm
soc-uvm:
	$(PYTHON) soc/uvm/run.py $(ARGS)

.PHONY: soc-waves
soc-waves:
	$(PYTHON) soc/uvm/run.py --waves

verify: soc-smoke soc-replay soc-uvm smoke

verify-all: soc-regression soc-uvm regress
