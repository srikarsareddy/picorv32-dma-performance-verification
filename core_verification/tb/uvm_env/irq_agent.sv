// =============================================================================
// irq_agent.sv
//   UVM interrupt agent (sequencer + driver + monitor) for PicoRV32 irq/eoi.
// =============================================================================
`ifndef IRQ_AGENT_SV
`define IRQ_AGENT_SV

class irq_sequencer extends uvm_sequencer #(irq_seq_item);
  `uvm_component_utils(irq_sequencer)
  function new(string name = "irq_sequencer", uvm_component parent = null);
    super.new(name, parent);
  endfunction
endclass

class irq_agent extends uvm_agent;

  `uvm_component_utils(irq_agent)

  irq_agent_cfg                      cfg;
  irq_sequencer                      sequencer;
  irq_driver                         driver;
  irq_monitor                        monitor;
  uvm_analysis_port #(irq_seq_item)  ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    if (!uvm_config_db#(irq_agent_cfg)::get(this, "", "cfg", cfg)) begin
      cfg = irq_agent_cfg::type_id::create("cfg");
    end

    if (cfg.vif == null &&
        !uvm_config_db#(virtual picorv32_irq_if)::get(this, "", "irq_vif", cfg.vif))
      `uvm_fatal("NOVIF", "irq_agent: virtual picorv32_irq_if not set")

    is_active = cfg.is_active;

    ap      = new("ap", this);
    monitor = irq_monitor::type_id::create("monitor", this);
    monitor.cfg = cfg;

    if (get_is_active() == UVM_ACTIVE) begin
      sequencer  = irq_sequencer::type_id::create("sequencer", this);
      driver     = irq_driver   ::type_id::create("driver",    this);
      driver.cfg = cfg;
    end
  endfunction

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    monitor.ap.connect(ap);
    if (get_is_active() == UVM_ACTIVE)
      driver.seq_item_port.connect(sequencer.seq_item_export);
  endfunction

endclass : irq_agent

`endif // IRQ_AGENT_SV
