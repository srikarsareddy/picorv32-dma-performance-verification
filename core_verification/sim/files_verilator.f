// =============================================================================
// files_verilator.f - compile filelist for Verilator 5.032 (run from sim/ or build dir)
// =============================================================================
+define+RISCV_FORMAL

+incdir+../tb/verilator
+incdir+../tb
+incdir+../tb/uvm_env
+incdir+../tb/dpi
+incdir+../tb/tests

// Verilator UVM 1.2 compatibility shim
../tb/verilator/uvm_pkg_verilator.sv

// DUT (pristine)
../../rtl/picorv32.v

// Interfaces
../tb/picorv32_mem_if.sv
../tb/picorv32_rvfi_if.sv
../tb/picorv32_irq_if.sv

// Spike DPI-C imports + C++ DPI source
../tb/dpi/spike_dpi_pkg.sv
../tb/dpi/spike_rv32imc_stub.cc

// UVM environment & tests
../tb/uvm_env/picorv32_env_pkg.sv
../tb/tests/picorv32_test_pkg.sv

// Top
../tb/tb_top.sv
