// =============================================================================
// irq_monitor.sv
//   Passive monitor for PicoRV32 irq[31:0] and eoi[31:0] transitions.
// =============================================================================
`ifndef IRQ_MONITOR_SV
`define IRQ_MONITOR_SV

class irq_monitor extends uvm_monitor;

  `uvm_component_utils(irq_monitor)

  irq_agent_cfg                      cfg;
  virtual picorv32_irq_if            vif;
  uvm_analysis_port #(irq_seq_item)  ap;
  int unsigned                       n_events;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (cfg == null || cfg.vif == null)
      `uvm_fatal("NOVIF", "irq_monitor: cfg or cfg.vif is null")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    logic [31:0] prev_irq = 32'h0;
    irq_seq_item t;

    forever begin
`ifdef VERILATOR
      @(posedge vif.clk);
      if (vif.resetn !== 1'b1) begin
        prev_irq = 32'h0;
        continue;
      end

      if ((vif.irq != prev_irq && vif.irq != 32'h0) ||
          (vif.eoi != 32'h0)) begin
        t = irq_seq_item::type_id::create("irq_item");
        t.irq_mask    = vif.irq;
        t.eoi_seen    = vif.eoi;
        t.sample_time = $time;
        n_events++;
        `uvm_info("IRQ_MON", t.convert2string(), UVM_HIGH)
        ap.write(t);
      end
      prev_irq = vif.irq;
`else
      @(vif.mon_cb);
      if (vif.mon_cb.resetn !== 1'b1) begin
        prev_irq = 32'h0;
        continue;
      end

      if ((vif.mon_cb.irq != prev_irq && vif.mon_cb.irq != 32'h0) ||
          (vif.mon_cb.eoi != 32'h0)) begin
        t = irq_seq_item::type_id::create("irq_item");
        t.irq_mask    = vif.mon_cb.irq;
        t.eoi_seen    = vif.mon_cb.eoi;
        t.sample_time = $time;
        n_events++;
        `uvm_info("IRQ_MON", t.convert2string(), UVM_HIGH)
        ap.write(t);
      end
      prev_irq = vif.mon_cb.irq;
`endif
    end
  endtask

endclass : irq_monitor

`endif // IRQ_MONITOR_SV
