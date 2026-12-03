// =============================================================================
// picorv32_env_pkg.sv
//   Compiles all UVM environment classes. Interfaces and spike_dpi_pkg must be
//   compiled first.
// =============================================================================
`ifndef PICORV32_ENV_PKG_SV
`define PICORV32_ENV_PKG_SV

package picorv32_env_pkg;

  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import spike_dpi_pkg::*;

  // Helpers & transactions
  `include "rv32_decode.sv"
  `include "rvfi_seq_item.sv"
  `include "mem_seq_item.sv"
  `include "irq_seq_item.sv"

  // Memory agent
  `include "mem_model.sv"
  `include "mem_agent_cfg.sv"
  `include "mem_driver.sv"
  `include "mem_monitor.sv"
  `include "mem_agent.sv"

  // Interrupt agent
  `include "irq_agent_cfg.sv"
  `include "irq_driver.sv"
  `include "irq_monitor.sv"
  `include "irq_agent.sv"

  // RVFI & functional coverage
  `include "rvfi_monitor.sv"
  `include "rvfi_cov_subscriber.sv"

  // Environment & Scoreboard
  `include "picorv32_env_cfg.sv"
  `include "picorv32_irq_checker.sv"
  `include "picorv32_scoreboard.sv"
  `include "picorv32_env.sv"

endpackage : picorv32_env_pkg

`endif // PICORV32_ENV_PKG_SV
