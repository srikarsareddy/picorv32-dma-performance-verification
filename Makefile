# =============================================================================
# Makefile - PicoRV32 (RV32IMC) UVM + DPI-C Lockstep Verification
# =============================================================================
PYTHON ?= python3

.PHONY: help directed-hex build smoke regress clean

help:
	@echo "Targets:"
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
