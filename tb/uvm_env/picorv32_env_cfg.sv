// =============================================================================
// picorv32_env_cfg.sv
//   Top-level environment configuration (memory agent, interrupt agent,
//   RVFI monitor, functional coverage, and Spike DPI-C lockstep scoreboard).
// =============================================================================
`ifndef PICORV32_ENV_CFG_SV
`define PICORV32_ENV_CFG_SV

class picorv32_env_cfg extends uvm_object;

  `uvm_object_utils(picorv32_env_cfg)

  mem_agent_cfg             mem_cfg;
  irq_agent_cfg             irq_cfg;
  virtual picorv32_rvfi_if  rvfi_vif;
  bit [31:0]                progaddr_reset = 32'h8000_0000;

  // ---------------------------------------------------------------------------
  // Co-simulation / Scoreboard / Coverage knobs
  // ---------------------------------------------------------------------------
  bit          cosim_enable         = 1'b1;
  bit          cov_enable           = 1'b1;
  bit          irq_mode             = 1'b0; // 1 when DUT built with ENABLE_IRQ_DUT=1
  string       hex_file             = "";
  string       spike_isa            = SPIKE_DEFAULT_ISA;
  string       spike_log            = "";
  int unsigned cosim_max_mismatches = 10;   // 0 = unlimited
  bit          check_full_regfile   = 1'b1; // verify all 32 GPRs each step
  bit          check_load_addr      = 1'b1; // verify load word address
  int unsigned history_depth        = 16;   // instructions kept for error context

  function new(string name = "picorv32_env_cfg");
    super.new(name);
    mem_cfg = mem_agent_cfg::type_id::create("mem_cfg");
    irq_cfg = irq_agent_cfg::type_id::create("irq_cfg");
  endfunction

  // Parse command-line plusargs (+HEX_FILE=, +SPIKE_ISA=, +SPIKE_LOG=, etc.)
  function void apply_plusargs();
    string s;
    int    d;
    if ($test$plusargs("COSIM_OFF"))
      cosim_enable = 1'b0;
    if ($test$plusargs("COV_OFF"))
      cov_enable = 1'b0;
    if ($test$plusargs("IRQ_MODE"))
      irq_mode = 1'b1;
    if ($value$plusargs("HEX_FILE=%s", s))
      hex_file = s;
    if ($value$plusargs("SPIKE_ISA=%s", s))
      spike_isa = s;
    if ($value$plusargs("SPIKE_LOG=%s", s))
      spike_log = s;
    if ($value$plusargs("COSIM_MAX_ERRORS=%d", d) && d >= 0)
      cosim_max_mismatches = d;
  endfunction

  // Shortcut used by tests / loaders for backdoor access.
  function mem_model get_mem();
    return mem_cfg.mem;
  endfunction

endclass : picorv32_env_cfg

`endif // PICORV32_ENV_CFG_SV
