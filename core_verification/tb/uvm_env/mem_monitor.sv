// =============================================================================
// mem_monitor.sv
//   Passive monitor for the native memory bus. Emits one mem_seq_item per
//   completed handshake (mem_valid && mem_ready at a rising edge), including
//   the number of wait states the transfer took.
// =============================================================================
`ifndef MEM_MONITOR_SV
`define MEM_MONITOR_SV

class mem_monitor extends uvm_monitor;

  `uvm_component_utils(mem_monitor)

  mem_agent_cfg                      cfg;    // set by mem_agent before build
  virtual picorv32_mem_if            vif;
  uvm_analysis_port #(mem_seq_item)  ap;

  int unsigned n_xfers;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (cfg == null || cfg.vif == null)
      `uvm_fatal("NOVIF", "mem_monitor: cfg / cfg.vif not set by agent")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    mem_seq_item t;
    int unsigned wait_cnt = 0;

    forever begin
`ifdef VERILATOR
      @(posedge vif.clk);

      if (vif.resetn !== 1'b1) begin
        wait_cnt = 0;
        continue;
      end

      if (vif.mem_valid === 1'b1) begin
        if (vif.mem_ready === 1'b1) begin
          t = mem_seq_item::type_id::create("mem_item");
          t.addr        = vif.mem_addr;
          t.wstrb       = vif.mem_wstrb;
          t.wdata       = vif.mem_wdata;
          t.rdata       = vif.mem_rdata;
          t.kind        = (vif.mem_wstrb != 4'b0) ? MEM_STORE :
                          (vif.mem_instr === 1'b1) ? MEM_FETCH : MEM_LOAD;
          t.wait_cycles = wait_cnt;
          t.sample_time = $time;
          n_xfers++;
          `uvm_info("MEM_MON", t.convert2string(), UVM_HIGH)
          ap.write(t);
          wait_cnt = 0;
        end
        else begin
          wait_cnt++;
        end
      end
`else
      @(vif.mon_cb);

      if (vif.mon_cb.resetn !== 1'b1) begin
        wait_cnt = 0;
        continue;
      end

      if (vif.mon_cb.mem_valid === 1'b1) begin
        if (vif.mon_cb.mem_ready === 1'b1) begin
          t = mem_seq_item::type_id::create("mem_item");
          t.addr        = vif.mon_cb.mem_addr;
          t.wstrb       = vif.mon_cb.mem_wstrb;
          t.wdata       = vif.mon_cb.mem_wdata;
          t.rdata       = vif.mon_cb.mem_rdata;
          t.kind        = (vif.mon_cb.mem_wstrb != 4'b0) ? MEM_STORE :
                          (vif.mon_cb.mem_instr === 1'b1) ? MEM_FETCH : MEM_LOAD;
          t.wait_cycles = wait_cnt;
          t.sample_time = $time;
          n_xfers++;
          `uvm_info("MEM_MON", t.convert2string(), UVM_HIGH)
          ap.write(t);
          wait_cnt = 0;
        end
        else begin
          wait_cnt++;
        end
      end
`endif
    end
  endtask

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info("MEM_MON", $sformatf("memory transfers observed: %0d", n_xfers), UVM_LOW)
  endfunction

endclass : mem_monitor

`endif // MEM_MONITOR_SV
