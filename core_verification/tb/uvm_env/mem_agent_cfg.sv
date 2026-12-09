// =============================================================================
// mem_agent_cfg.sv
//   Configuration object for the PicoRV32 native memory agent.
// =============================================================================
`ifndef MEM_AGENT_CFG_SV
`define MEM_AGENT_CFG_SV

class mem_agent_cfg extends uvm_object;

  `uvm_object_utils(mem_agent_cfg)

  // Connectivity
  virtual picorv32_mem_if  vif;
  uvm_active_passive_enum  is_active = UVM_ACTIVE;

  // Shared backing store (created by the agent if left null)
  mem_model                mem;

  // Wait states inserted before mem_ready (0 = true zero-wait response).
  // Separate knobs for instruction fetches and data accesses.
  int unsigned ifetch_min_delay = 0;
  int unsigned ifetch_max_delay = 5;
  int unsigned data_min_delay   = 0;
  int unsigned data_max_delay   = 5;

  // Drive random garbage on mem_rdata whenever mem_ready is low, to catch the
  // core sampling read data outside the handshake.
  bit randomize_idle_rdata  = 1;

  // Reads of never-written locations: a fetch there usually means a runaway PC.
  bit uninit_fetch_is_error = 1;
  bit uninit_load_warn      = 1;

  function new(string name = "mem_agent_cfg");
    super.new(name);
  endfunction

  // Convenience: same range for fetches and data.
  function void set_delay_range(int unsigned min_d, int unsigned max_d);
    ifetch_min_delay = min_d;  ifetch_max_delay = max_d;
    data_min_delay   = min_d;  data_max_delay   = max_d;
  endfunction

  function bit is_valid(output string msg);
    if (ifetch_min_delay > ifetch_max_delay) begin
      msg = "ifetch_min_delay > ifetch_max_delay"; return 0;
    end
    if (data_min_delay > data_max_delay) begin
      msg = "data_min_delay > data_max_delay"; return 0;
    end
    return 1;
  endfunction

  virtual function string convert2string();
    return $sformatf("is_active=%s ifetch_delay=[%0d:%0d] data_delay=[%0d:%0d] idle_rdata_rand=%0b",
                     is_active.name(), ifetch_min_delay, ifetch_max_delay,
                     data_min_delay, data_max_delay, randomize_idle_rdata);
  endfunction

endclass : mem_agent_cfg

`endif // MEM_AGENT_CFG_SV
