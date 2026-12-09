// =============================================================================
// rvfi_monitor.sv
//   Passive monitor on picorv32_rvfi_if. On every rising clk edge where
//   rvfi_valid is sampled high, packs the retirement into an rvfi_seq_item and
//   broadcasts it on `ap`.
//
//   Plusargs:
//     +RVFI_TRACE[=<file>]   write a one-line-per-instruction commit trace
//                            (default file: rvfi_trace.log)
// =============================================================================
`ifndef RVFI_MONITOR_SV
`define RVFI_MONITOR_SV

class rvfi_monitor extends uvm_monitor;

  `uvm_component_utils(rvfi_monitor)

  virtual picorv32_rvfi_if              vif;
  uvm_analysis_port #(rvfi_seq_item)    ap;

  // Status visible to tests / env (end-of-test detection in a later phase)
  int unsigned n_retired;
  bit          halted;
  event        halt_e;

  // Commit trace
  protected int    trace_fd;
  protected string trace_file;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // ---------------------------------------------------------------------------
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    // The env may assign vif directly; otherwise fall back to config_db.
    if (vif == null &&
        !uvm_config_db#(virtual picorv32_rvfi_if)::get(this, "", "rvfi_vif", vif))
      `uvm_fatal("NOVIF", "rvfi_monitor: virtual picorv32_rvfi_if not set")
  endfunction

  // ---------------------------------------------------------------------------
  function void start_of_simulation_phase(uvm_phase phase);
    super.start_of_simulation_phase(phase);
    if ($test$plusargs("RVFI_TRACE")) begin
      if (!$value$plusargs("RVFI_TRACE=%s", trace_file)) trace_file = "rvfi_trace.log";
      trace_fd = $fopen(trace_file, "w");
      if (trace_fd == 0)
        `uvm_error("RVFI_TRACE", $sformatf("cannot open %s", trace_file))
      else
        `uvm_info("RVFI_TRACE", $sformatf("writing commit trace to %s", trace_file), UVM_LOW)
    end
  endfunction

  // ---------------------------------------------------------------------------
  task run_phase(uvm_phase phase);
    rvfi_seq_item item;
    forever begin
`ifdef VERILATOR
      @(posedge vif.clk);

      if (vif.resetn !== 1'b1) begin
        n_retired = 0;
        halted    = 0;
        continue;
      end

      if (vif.rvfi_valid === 1'b1) begin
`else
      @(vif.mon_cb);

      if (vif.mon_cb.resetn !== 1'b1) begin
        n_retired = 0;
        halted    = 0;
        continue;
      end

      if (vif.mon_cb.rvfi_valid === 1'b1) begin
`endif
        item = rvfi_seq_item::type_id::create("rvfi_item");
        sample(item);
        n_retired++;

        `uvm_info("RVFI_MON", item.convert2string(), UVM_HIGH)
        if (trace_fd) $fdisplay(trace_fd, "%s", item.convert2string());

        ap.write(item);

        if (item.halt && !halted) begin
          halted = 1;
          `uvm_info("RVFI_MON", $sformatf("core halted at pc=0x%08h after %0d instructions",
                                          item.pc_rdata, n_retired), UVM_LOW)
          -> halt_e;
        end
      end
    end
  endtask

  // ---------------------------------------------------------------------------
  // Copy one cycle of RVFI signals (clocking-block sampled) into the item.
  // ---------------------------------------------------------------------------
  protected function void sample(rvfi_seq_item t);
`ifdef VERILATOR
    t.order              = vif.rvfi_order;
    t.insn               = vif.rvfi_insn;
    t.trap               = vif.rvfi_trap;
    t.halt               = vif.rvfi_halt;
    t.intr               = vif.rvfi_intr;
    t.mode               = vif.rvfi_mode;
    t.ixl                = vif.rvfi_ixl;
    t.pc_rdata           = vif.rvfi_pc_rdata;
    t.pc_wdata           = vif.rvfi_pc_wdata;
    t.rs1_addr           = vif.rvfi_rs1_addr;
    t.rs2_addr           = vif.rvfi_rs2_addr;
    t.rs1_rdata          = vif.rvfi_rs1_rdata;
    t.rs2_rdata          = vif.rvfi_rs2_rdata;
    t.rd_addr            = vif.rvfi_rd_addr;
    t.rd_wdata           = vif.rvfi_rd_wdata;
    t.mem_addr           = vif.rvfi_mem_addr;
    t.mem_rmask          = vif.rvfi_mem_rmask;
    t.mem_wmask          = vif.rvfi_mem_wmask;
    t.mem_rdata          = vif.rvfi_mem_rdata;
    t.mem_wdata          = vif.rvfi_mem_wdata;
    t.csr_mcycle_rmask   = vif.rvfi_csr_mcycle_rmask;
    t.csr_mcycle_rdata   = vif.rvfi_csr_mcycle_rdata;
    t.csr_minstret_rmask = vif.rvfi_csr_minstret_rmask;
    t.csr_minstret_rdata = vif.rvfi_csr_minstret_rdata;
`else
    t.order              = vif.mon_cb.rvfi_order;
    t.insn               = vif.mon_cb.rvfi_insn;
    t.trap               = vif.mon_cb.rvfi_trap;
    t.halt               = vif.mon_cb.rvfi_halt;
    t.intr               = vif.mon_cb.rvfi_intr;
    t.mode               = vif.mon_cb.rvfi_mode;
    t.ixl                = vif.mon_cb.rvfi_ixl;
    t.pc_rdata           = vif.mon_cb.rvfi_pc_rdata;
    t.pc_wdata           = vif.mon_cb.rvfi_pc_wdata;
    t.rs1_addr           = vif.mon_cb.rvfi_rs1_addr;
    t.rs2_addr           = vif.mon_cb.rvfi_rs2_addr;
    t.rs1_rdata          = vif.mon_cb.rvfi_rs1_rdata;
    t.rs2_rdata          = vif.mon_cb.rvfi_rs2_rdata;
    t.rd_addr            = vif.mon_cb.rvfi_rd_addr;
    t.rd_wdata           = vif.mon_cb.rvfi_rd_wdata;
    t.mem_addr           = vif.mon_cb.rvfi_mem_addr;
    t.mem_rmask          = vif.mon_cb.rvfi_mem_rmask;
    t.mem_wmask          = vif.mon_cb.rvfi_mem_wmask;
    t.mem_rdata          = vif.mon_cb.rvfi_mem_rdata;
    t.mem_wdata          = vif.mon_cb.rvfi_mem_wdata;
    t.csr_mcycle_rmask   = vif.mon_cb.rvfi_csr_mcycle_rmask;
    t.csr_mcycle_rdata   = vif.mon_cb.rvfi_csr_mcycle_rdata;
    t.csr_minstret_rmask = vif.mon_cb.rvfi_csr_minstret_rmask;
    t.csr_minstret_rdata = vif.mon_cb.rvfi_csr_minstret_rdata;
`endif
    t.sample_time        = $time;
  endfunction

  // ---------------------------------------------------------------------------
  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info("RVFI_MON", $sformatf("instructions retired: %0d%s",
                                    n_retired, halted ? " (halted)" : ""), UVM_LOW)
  endfunction

  function void final_phase(uvm_phase phase);
    super.final_phase(phase);
    if (trace_fd) $fclose(trace_fd);
  endfunction

endclass : rvfi_monitor

`endif // RVFI_MONITOR_SV
