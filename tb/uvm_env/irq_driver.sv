// =============================================================================
// irq_driver.sv
//   UVM driver for the PicoRV32 interrupt lines (irq[31:0]).
//   Pulls irq_seq_item transactions from the sequencer and drives irq pulses.
// =============================================================================
`ifndef IRQ_DRIVER_SV
`define IRQ_DRIVER_SV

class irq_driver extends uvm_driver #(irq_seq_item);

  `uvm_component_utils(irq_driver)

  irq_agent_cfg            cfg;
  virtual picorv32_irq_if  vif;
  int unsigned             n_driven;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (cfg == null || cfg.vif == null)
      `uvm_fatal("NOVIF", "irq_driver: cfg or cfg.vif is null")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    irq_seq_item req;
`ifdef VERILATOR
    vif.irq <= 32'h0;
`else
    vif.drv_cb.irq <= 32'h0;
`endif
    wait (vif.resetn === 1'b1);

    forever begin
      seq_item_port.get_next_item(req);
      drive_item(req);
      n_driven++;
      seq_item_port.item_done();
    end
  endtask

  protected task drive_item(irq_seq_item req);
`ifdef VERILATOR
    repeat (req.delay_cycles) @(negedge vif.clk);

    vif.irq <= req.irq_mask;
    `uvm_info("IRQ_DRV", $sformatf("Asserting IRQ: %s", req.convert2string()), UVM_MEDIUM)

    for (int unsigned c = 0; c < req.hold_cycles; c++) begin
      @(posedge vif.clk);
      if (vif.eoi != 32'h0) begin
        req.eoi_seen = vif.eoi;
        if (req.wait_for_eoi) break;
      end
    end

    @(negedge vif.clk);
    vif.irq <= 32'h0;
`else
    repeat (req.delay_cycles) @(vif.drv_cb);

    vif.drv_cb.irq <= req.irq_mask;
    `uvm_info("IRQ_DRV", $sformatf("Asserting IRQ: %s", req.convert2string()), UVM_MEDIUM)

    for (int unsigned c = 0; c < req.hold_cycles; c++) begin
      @(vif.drv_cb);
      if (vif.drv_cb.eoi != 32'h0) begin
        req.eoi_seen = vif.drv_cb.eoi;
        if (req.wait_for_eoi) break;
      end
    end

    vif.drv_cb.irq <= 32'h0;
`endif
  endtask

endclass : irq_driver

`endif // IRQ_DRIVER_SV
