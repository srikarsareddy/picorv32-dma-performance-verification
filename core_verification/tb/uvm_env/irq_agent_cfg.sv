// =============================================================================
// irq_agent_cfg.sv
//   Configuration object for the PicoRV32 interrupt agent.
// =============================================================================
`ifndef IRQ_AGENT_CFG_SV
`define IRQ_AGENT_CFG_SV

class irq_agent_cfg extends uvm_object;

  `uvm_object_utils(irq_agent_cfg)

  virtual picorv32_irq_if  vif;
  uvm_active_passive_enum  is_active = UVM_ACTIVE;

  function new(string name = "irq_agent_cfg");
    super.new(name);
  endfunction

endclass : irq_agent_cfg

`endif // IRQ_AGENT_CFG_SV
