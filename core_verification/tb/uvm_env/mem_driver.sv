// =============================================================================
// mem_driver.sv
//   Reactive slave driver for the PicoRV32 native memory interface.
//
//   The core is the master, so there is no sequence traffic: the driver
//   watches for mem_valid, services the request against the shared mem_model,
//   and answers with mem_ready/mem_rdata after a random number of wait states.
//   (Extends uvm_driver for convention; seq_item_port is intentionally unused.)
//
//   Timing (drv_cb is clocked on negedge - see picorv32_mem_if.sv):
//
//     posedge E0 : core raises mem_valid (registered output)
//     negedge N0 : driver samples request, picks delay D
//     negedge N0..N(D-1) : mem_ready held low (wait states)
//     negedge ND : mem_ready=1, mem_rdata=data          (memory updated here)
//     posedge E(D+1) : handshake (mem_valid && mem_ready)
//     negedge N(D+1) : mem_ready dropped unless a new request is already up
//
//   D = 0 gives a true zero-wait response (mem_valid high for one cycle).
// =============================================================================
`ifndef MEM_DRIVER_SV
`define MEM_DRIVER_SV

class mem_driver extends uvm_driver #(mem_seq_item);

  `uvm_component_utils(mem_driver)

  mem_agent_cfg            cfg;    // set by mem_agent before build
  virtual picorv32_mem_if  vif;

  // Statistics
  int unsigned n_fetch, n_load, n_store, n_uninit;
  int unsigned total_wait;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // ---------------------------------------------------------------------------
  function void build_phase(uvm_phase phase);
    string msg;
    super.build_phase(phase);
    if (cfg == null)       `uvm_fatal("NOCFG", "mem_driver: cfg handle not set by agent")
    if (cfg.vif == null)   `uvm_fatal("NOVIF", "mem_driver: cfg.vif is null")
    if (cfg.mem == null)   `uvm_fatal("NOMEM", "mem_driver: cfg.mem is null")
    if (!cfg.is_valid(msg)) `uvm_fatal("BADCFG", msg)
    vif = cfg.vif;
  endfunction

  // ---------------------------------------------------------------------------
  // Top-level loop with reset awareness: any reset assertion aborts the
  // in-flight response and returns the bus to idle.
  // ---------------------------------------------------------------------------
  task run_phase(uvm_phase phase);
    forever begin
      drive_idle();
      wait (vif.resetn === 1'b1);
      fork
        begin : guard
          fork
            respond_loop();
            @(negedge vif.resetn);
          join_any
          disable fork;
        end
      join
      `uvm_info("MEM_DRV", "reset asserted - memory slave returned to idle", UVM_MEDIUM)
    end
  endtask

  // ---------------------------------------------------------------------------
  protected task drive_idle();
`ifdef VERILATOR
    vif.mem_ready <= 1'b0;
    vif.mem_rdata <= idle_rdata();
`else
    vif.drv_cb.mem_ready <= 1'b0;
    vif.drv_cb.mem_rdata <= idle_rdata();
`endif
  endtask

  protected function logic [31:0] idle_rdata();
    return cfg.randomize_idle_rdata ? 32'($urandom) : 32'h0;
  endfunction

  // ---------------------------------------------------------------------------
  protected task respond_loop();
    forever begin
`ifdef VERILATOR
      @(negedge vif.clk);
      if (vif.mem_valid === 1'b1)
        service_request();
      else
        drive_idle();
`else
      @(vif.drv_cb);
      if (vif.drv_cb.mem_valid === 1'b1)
        service_request();
      else
        drive_idle();
`endif
    end
  endtask

  // ---------------------------------------------------------------------------
  // Called at the negedge where a pending request is first seen (or still
  // pending right after a previous handshake = back-to-back request).
  // ---------------------------------------------------------------------------
  protected task service_request();
    logic        instr;
    logic [31:0] addr, wdata, rdata;
    logic [ 3:0] wstrb;
    int unsigned delay;

    // Request is stable until handshake (enforced by SVA in the interface).
`ifdef VERILATOR
    instr = vif.mem_instr;
    addr  = vif.mem_addr;
    wdata = vif.mem_wdata;
    wstrb = vif.mem_wstrb;
`else
    instr = vif.drv_cb.mem_instr;
    addr  = vif.drv_cb.mem_addr;
    wdata = vif.drv_cb.mem_wdata;
    wstrb = vif.drv_cb.mem_wstrb;
`endif

    delay = pick_delay(instr);

    // ---- wait states --------------------------------------------------------
    repeat (delay) begin
      drive_idle();
`ifdef VERILATOR
      @(negedge vif.clk);
      if (vif.mem_valid !== 1'b1) begin
`else
      @(vif.drv_cb);
      if (vif.drv_cb.mem_valid !== 1'b1) begin
`endif
        `uvm_error("MEM_DRV", $sformatf("mem_valid dropped during wait states (addr=0x%08h)", addr))
        return;
      end
    end

    // ---- perform the access -------------------------------------------------
    if (wstrb != 4'b0000) begin
      cfg.mem.write_word(addr, wdata, wstrb);
      rdata = idle_rdata();                       // don't-care for writes
      n_store++;
      `uvm_info("MEM_DRV", $sformatf("STORE addr=0x%08h data=0x%08h strb=%04b wait=%0d",
                                     addr, wdata, wstrb, delay), UVM_DEBUG)
    end
    else begin
      check_uninit(addr, instr);
      rdata = cfg.mem.read_word(addr);
      if (instr) n_fetch++; else n_load++;
      `uvm_info("MEM_DRV", $sformatf("%s addr=0x%08h data=0x%08h wait=%0d",
                                     instr ? "FETCH" : "LOAD ", addr, rdata, delay), UVM_DEBUG)
    end
    total_wait += delay;

    // ---- respond: handshake happens at the following posedge ----------------
`ifdef VERILATOR
    vif.mem_ready <= 1'b1;
    vif.mem_rdata <= rdata;
`else
    vif.drv_cb.mem_ready <= 1'b1;
    vif.drv_cb.mem_rdata <= rdata;
`endif
  endtask

  // ---------------------------------------------------------------------------
  protected function int unsigned pick_delay(logic instr);
    return instr ? $urandom_range(cfg.ifetch_max_delay, cfg.ifetch_min_delay)
                 : $urandom_range(cfg.data_max_delay,   cfg.data_min_delay);
  endfunction

  protected function void check_uninit(logic [31:0] addr, logic instr);
    if (cfg.mem.exists(addr)) return;
    n_uninit++;
    if (instr && cfg.uninit_fetch_is_error)
      `uvm_error("MEM_UNINIT", $sformatf("instruction fetch from uninitialised address 0x%08h", addr))
    else if (!instr && cfg.uninit_load_warn)
      `uvm_warning("MEM_UNINIT", $sformatf("load from uninitialised address 0x%08h (returns 0x%08h)",
                                           addr, cfg.mem.default_word))
  endfunction

  // ---------------------------------------------------------------------------
  function void report_phase(uvm_phase phase);
    int unsigned n_total;
    super.report_phase(phase);
    n_total = n_fetch + n_load + n_store;
    `uvm_info("MEM_DRV", $sformatf("served: fetch=%0d load=%0d store=%0d uninit=%0d avg_wait=%0.2f",
                                   n_fetch, n_load, n_store, n_uninit,
                                   n_total ? real'(total_wait) / n_total : 0.0), UVM_LOW)
  endfunction

endclass : mem_driver

`endif // MEM_DRIVER_SV
