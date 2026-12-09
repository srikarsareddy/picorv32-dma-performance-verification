// =============================================================================
// picorv32_test_pkg.sv
//   UVM test package (base_test + directed & constrained-random tests).
// =============================================================================
`ifndef PICORV32_TEST_PKG_SV
`define PICORV32_TEST_PKG_SV

package picorv32_test_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import spike_dpi_pkg::*;
  import picorv32_env_pkg::*;

  `include "base_test.sv"
  `include "irq_sequences.sv"
  `include "picorv32_tests.sv"

endpackage : picorv32_test_pkg

`endif // PICORV32_TEST_PKG_SV
