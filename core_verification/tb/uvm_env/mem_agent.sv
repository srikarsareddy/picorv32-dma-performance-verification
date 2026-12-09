// =============================================================================
// mem_agent.sv
//   PicoRV32 native memory agent.
//     ACTIVE : mem_driver (reactive slave) + mem_monitor
//     PASSIVE: mem_monitor only
//   The agent owns the configuration hand-off and creates the shared
//   mem_model if none was supplied.
// =============================================================================
`ifndef MEM_AGENT_SV
`define MEM_AGENT_SV

class mem_agent extends uvm_agent;

  `uvm_component_utils(mem_agent)

  mem_agent_cfg                      cfg;
  mem_driver                         driver;
  mem_monitor                        monitor;
  uvm_analysis_port #(mem_seq_item)  ap;      // re-export of monitor.ap

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // ---------------------------------------------------------------------------
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    if (!uvm_config_db#(mem_agent_cfg)::get(this, "", "cfg", cfg)) begin
      `uvm_info("MEM_AGT", "no mem_agent_cfg in config_db - using defaults", UVM_MEDIUM)
      cfg = mem_agent_cfg::type_id::create("cfg");
    end

    if (cfg.vif == null &&
        !uvm_config_db#(virtual picorv32_mem_if)::get(this, "", "mem_vif", cfg.vif))
      `uvm_fatal("NOVIF", "mem_agent: virtual picorv32_mem_if not set")

    if (cfg.mem == null)
      cfg.mem = mem_model::type_id::create("mem");

    is_active = cfg.is_active;

    ap      = new("ap", this);
    monitor = mem_monitor::type_id::create("monitor", this);
    monitor.cfg = cfg;

    if (get_is_active() == UVM_ACTIVE) begin
      driver     = mem_driver::type_id::create("driver", this);
      driver.cfg = cfg;
    end

    `uvm_info("MEM_AGT", cfg.convert2string(), UVM_MEDIUM)
  endfunction

  // ---------------------------------------------------------------------------
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    monitor.ap.connect(ap);
  endfunction

endclass : mem_agent

`endif // MEM_AGENT_SV
