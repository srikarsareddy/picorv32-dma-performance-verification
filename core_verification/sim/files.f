// =============================================================================
// files.f - compile filelist (run from sim/)
//   Add the simulator's UVM 1.2 switch, e.g.
//     Questa : vlog -sv -f files.f  (+ -L uvm / mtiUvm)
//     VCS    : vcs -sverilog -ntb_opts uvm-1.2 -f files.f
//     Xcelium: xrun -uvm -uvmhome CDNS-1.2 -f files.f
// =============================================================================
+define+RISCV_FORMAL

+incdir+../tb
+incdir+../tb/uvm_env
+incdir+../tb/dpi
+incdir+../tb/tests

// DUT (pristine)
../../rtl/picorv32.v

// Interfaces
../tb/picorv32_mem_if.sv
../tb/picorv32_rvfi_if.sv
../tb/picorv32_irq_if.sv

// Spike DPI-C imports (C side: sim/libspike_dpi.so via scripts/build_spike_dpi.sh,
// loaded with -sv_lib ../sim/libspike_dpi)
../tb/dpi/spike_dpi_pkg.sv

// UVM environment & tests
../tb/uvm_env/picorv32_env_pkg.sv
../tb/tests/picorv32_test_pkg.sv

// Top
../tb/tb_top.sv
