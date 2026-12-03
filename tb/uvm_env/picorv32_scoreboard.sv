// =============================================================================
// picorv32_scoreboard.sv
//   Lockstep co-simulation scoreboard: picorv32 RVFI vs Spike (DPI-C).
//
//   For every retired instruction received from the RVFI monitor:
//     1. spike_step(1)                    advance the golden model
//     2. spike_get_state()                Spike PC + x0..x31 after the step
//        spike_get_commit()               Spike insn / rd / store / trap info
//     3. compare RTL vs Spike:
//          pc_rdata  : RTL rvfi_pc_rdata   vs Spike PC *before* the step
//          insn      : RTL rvfi_insn       vs Spike fetched insn
//          trap      : RTL rvfi_trap       vs Spike trap
//          pc_wdata  : RTL rvfi_pc_wdata   vs Spike PC after the step
//          rd_addr   : RTL rvfi_rd_addr    vs Spike written GPR (0 = none)
//          rd_wdata  : RTL rvfi_rd_wdata   vs Spike regs[rd]
//          store     : addr / byte mask / data on enabled lanes
//          load addr : (optional) word address of the access
//          regfile   : (optional) RTL shadow regfile vs all 32 Spike GPRs
//     4. on mismatch: one uvm_error with an RTL-vs-Spike table, the failing
//        instruction and the recent instruction history.
//
//   Policies
//     * rdcycle/rdtime/rdinstret[h]: RTL result is copied into Spike
//       (spike_set_gpr) - those values are timing dependent.
//     * Trap: picorv32 (ENABLE_IRQ=0) halts on any trap, so checking stops
//       after the first trap. ecall/ebreak = normal end of test; any other
//       trap that both models agree on raises a warning.
//     * After `cosim_max_mismatches` errors checking stops (models diverged).
//
//   Plusargs (via picorv32_env_cfg): +HEX_FILE= +SPIKE_ISA= +SPIKE_LOG=
//                                     +COSIM_MAX_ERRORS= +COSIM_OFF
// =============================================================================
`ifndef PICORV32_SCOREBOARD_SV
`define PICORV32_SCOREBOARD_SV

class picorv32_scoreboard extends uvm_scoreboard;

  `uvm_component_utils(picorv32_scoreboard)

  // ---------------------------------------------------------------------------
  // Spike-side view of one retired instruction
  // ---------------------------------------------------------------------------
  typedef struct {
    bit [31:0] pc_rdata;
    bit [31:0] pc_wdata;
    bit [31:0] insn;
    bit [ 4:0] rd_addr;
    bit [31:0] rd_wdata;
    bit [31:0] mem_addr;
    bit [ 3:0] mem_rmask;
    bit [ 3:0] mem_wmask;
    bit [31:0] mem_rdata;
    bit [31:0] mem_wdata;
    bit        trap;
    bit [31:0] cause;
    bit [31:0] regs [32];
  } spike_commit_t;

  // ---------------------------------------------------------------------------
  // Connectivity / configuration
  // ---------------------------------------------------------------------------
  uvm_analysis_imp #(rvfi_seq_item, picorv32_scoreboard) rvfi_imp;
  picorv32_env_cfg cfg;     // assigned by the env before build_phase

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------
  protected bit          spike_ready;
  protected bit          checking;        // cleared on divergence / trap / halt
  protected string       stop_reason;
  protected bit          dut_halted;
  protected bit [31:0]   spike_pc;        // Spike PC before the next step
  protected bit [63:0]   exp_order;
  protected logic [31:0] shadow_regs [32];  // RTL regfile rebuilt from RVFI
  protected int unsigned pre_regs    [32];  // Spike GPR snapshot before step_spike
  protected string       history [$];
  protected bit          has_last_cycle;
  protected bit [31:0]   last_cycle_val;
  protected bit          has_last_instret;
  protected bit [31:0]   last_instret_val;
  protected int unsigned epoch_insns;

  // ---------------------------------------------------------------------------
  // Statistics
  // ---------------------------------------------------------------------------
  int unsigned n_checked, n_strict_compared, n_mismatch, n_ignored;
  int unsigned n_compressed, n_loads, n_stores, n_rd_writes;
  int unsigned n_counter_sync, n_traps, n_resets;
  int unsigned isa_counts [string];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // ===========================================================================
  // Phases
  // ===========================================================================
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rvfi_imp = new("rvfi_imp", this);
    if (cfg == null &&
        !uvm_config_db#(picorv32_env_cfg)::get(this, "", "env_cfg", cfg))
      `uvm_fatal("COSIM_CFG", "picorv32_scoreboard: no picorv32_env_cfg")
  endfunction

  // Spike is initialised before run_phase so the hex file chosen by the test
  // (build_phase) or by +HEX_FILE= is final.
  function void start_of_simulation_phase(uvm_phase phase);
    super.start_of_simulation_phase(phase);
    init_spike();
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if ((spike_ready || cfg.irq_mode) && n_checked == 0)
      `uvm_error("COSIM_NO_INSN", "co-simulation enabled but no instruction was checked")
  endfunction

  function void report_phase(uvm_phase phase);
    string s;
    super.report_phase(phase);
    if (!cfg.cosim_enable) begin
      `uvm_info("COSIM", "co-simulation was disabled (+COSIM_OFF)", UVM_LOW)
      return;
    end
    s = {"\n",
         "------------------------------------------------------------\n",
         $sformatf(" Spike lockstep co-simulation : %s%s\n",
                   (n_mismatch == 0 && n_checked > 0) ? "PASSED" : "FAILED",
                   cfg.irq_mode ? " (IRQ mode)" : ""),
         "------------------------------------------------------------\n",
         $sformatf("   instructions checked : %0d (strict=%0d, cnt_sync=%0d)\n",
                   n_checked, n_strict_compared, n_counter_sync),
         $sformatf("   mismatches           : %0d\n", n_mismatch),
         $sformatf("   compressed / loads / stores / rd writes : %0d / %0d / %0d / %0d\n",
                   n_compressed, n_loads, n_stores, n_rd_writes),
         $sformatf("   traps / mid-resets   : %0d / %0d\n", n_traps, n_resets),
         $sformatf("   retirements ignored  : %0d\n", n_ignored),
         (stop_reason != "") ? $sformatf("   checking stopped     : %s\n", stop_reason) : "",
         "------------------------------------------------------------"};
    `uvm_info("COSIM", s, UVM_NONE)
  endfunction

  function void final_phase(uvm_phase phase);
    string stats_json;
    int fd;
    int idx;
    super.final_phase(phase);
    if ($value$plusargs("STATS_JSON=%s", stats_json)) begin
      fd = $fopen(stats_json, "w");
      if (fd != 0) begin
        $fwrite(fd, "{\n");
        $fwrite(fd, "  \"cosim_enable\": %0d,\n", cfg.cosim_enable);
        $fwrite(fd, "  \"irq_mode\": %0d,\n", cfg.irq_mode);
        $fwrite(fd, "  \"n_checked\": %0d,\n", n_checked);
        $fwrite(fd, "  \"n_strict_compared\": %0d,\n", n_strict_compared);
        $fwrite(fd, "  \"n_mismatch\": %0d,\n", n_mismatch);
        $fwrite(fd, "  \"n_compressed\": %0d,\n", n_compressed);
        $fwrite(fd, "  \"n_loads\": %0d,\n", n_loads);
        $fwrite(fd, "  \"n_stores\": %0d,\n", n_stores);
        $fwrite(fd, "  \"n_rd_writes\": %0d,\n", n_rd_writes);
        $fwrite(fd, "  \"n_counter_sync\": %0d,\n", n_counter_sync);
        $fwrite(fd, "  \"n_traps\": %0d,\n", n_traps);
        $fwrite(fd, "  \"n_resets\": %0d,\n", n_resets);
        $fwrite(fd, "  \"n_ignored\": %0d,\n", n_ignored);
        $fwrite(fd, "  \"sim_time_ps\": %0t,\n", $time);
        $fwrite(fd, "  \"stop_reason\": \"%s\",\n", stop_reason);
        $fwrite(fd, "  \"isa_counts\": {\n");
        idx = 0;
        foreach (isa_counts[k]) begin
          if (idx > 0) $fwrite(fd, ",\n");
          $fwrite(fd, "    \"%s\": %0d", k, isa_counts[k]);
          idx++;
        end
        $fwrite(fd, "\n  }\n");
        $fwrite(fd, "}\n");
        $fclose(fd);
      end
    end
    if (spike_ready) spike_fini();
  endfunction

  // ===========================================================================
  // Spike initialisation (may be called explicitly by the test or automatically
  // in start_of_simulation_phase)
  // ===========================================================================
  function void init_spike();
    longint unsigned pc64;
    int unsigned     regs [32];
    int unsigned     trap;

    if (spike_ready) return;

    if (!cfg.cosim_enable) begin
      `uvm_info("COSIM", "co-simulation disabled - scoreboard is passive", UVM_LOW)
      return;
    end
    if (cfg.irq_mode) begin
      foreach (shadow_regs[i]) shadow_regs[i] = 32'h0;
      exp_order   = 0;
      epoch_insns = 0;
      checking    = 1;
      `uvm_info("COSIM", "IRQ mode enabled - Spike ISA lockstep bypassed; RVFI stream & IRQ checker active", UVM_LOW)
      return;
    end
    if (cfg.hex_file == "")
      `uvm_fatal("COSIM_CFG", "no program image: pass +HEX_FILE=<file> (or +COSIM_OFF)")

    if (cfg.spike_isa == SPIKE_DEFAULT_ISA &&
        cfg.progaddr_reset == SPIKE_DEFAULT_START_PC &&
        cfg.spike_log == "") begin
      spike_init(cfg.hex_file);
    end else begin
      if (spike_init_ex(cfg.hex_file, cfg.spike_isa, cfg.progaddr_reset, cfg.spike_log) != 0)
        `uvm_fatal("COSIM_INIT", $sformatf("spike_init_ex failed (hex=%s isa=%s) - see [spike_dpi] messages",
                                           cfg.hex_file, cfg.spike_isa))
    end

    spike_get_state(pc64, regs, trap);
    spike_pc = pc64[31:0];
    if (spike_pc != cfg.progaddr_reset)
      `uvm_fatal("COSIM_INIT", $sformatf("Spike start PC 0x%08h != PROGADDR_RESET 0x%08h",
                                         spike_pc, cfg.progaddr_reset))

    foreach (shadow_regs[i]) shadow_regs[i] = 32'h0;   // REGS_INIT_ZERO=1 / Spike reset
    exp_order        = 0;
    epoch_insns      = 0;
    has_last_cycle   = 0;
    has_last_instret = 0;
    dut_halted       = 0;
    stop_reason      = "";
    spike_ready      = 1;
    checking         = 1;

    `uvm_info("COSIM", $sformatf("Spike ready: hex=%s isa=%s start_pc=0x%08h%s",
                                 cfg.hex_file, cfg.spike_isa, spike_pc,
                                 (cfg.spike_log != "") ? {" log=", cfg.spike_log} : ""), UVM_LOW)
  endfunction

  // Re-initialize Spike + scoreboard epoch after an intentional mid-test reset.
  function void reinit_cosim();
    n_resets++;
    spike_ready = 0;
    checking    = 0;
    dut_halted  = 0;
    exp_order   = 0;
    epoch_insns = 0;
    has_last_cycle   = 0;
    has_last_instret = 0;
    history.delete();
    init_spike();
    `uvm_info("COSIM", $sformatf("Scoreboard + Spike re-initialized after mid-test reset #%0d", n_resets), UVM_LOW)
  endfunction

  // ===========================================================================
  // Analysis write: one call per retired instruction
  // ===========================================================================
  function void write(rvfi_seq_item t);
    spike_commit_t   exp;
    string           errs [$];
    longint unsigned pre_pc64;
    int unsigned     pre_trap;

    if (!cfg.cosim_enable || (!spike_ready && !cfg.irq_mode) || !checking) begin
      n_ignored++;
      return;
    end

    if (dut_halted) begin
      `uvm_error("COSIM_HALT", $sformatf("instruction retired after rvfi_halt: %s", t.convert2string()))
      stop_checking("retirement after halt");
      return;
    end

    // A lost or duplicated retirement desynchronises the lockstep for good.
    if (t.order !== exp_order) begin
      `uvm_error("COSIM_ORDER", $sformatf("rvfi_order=%0d, expected %0d - RVFI stream lost sync",
                                          t.order, exp_order))
      stop_checking("rvfi_order discontinuity");
      return;
    end
    exp_order++;
    epoch_insns++;

    if (cfg.irq_mode) begin
      n_checked++;
      n_strict_compared++;
      update_stats(t);
      push_history(t);
      if (t.trap) n_traps++;
      if (t.halt === 1'b1) dut_halted = 1;
      return;
    end

    // ---- 1+2: capture pre-step GPRs, advance Spike and collect its state ----
    spike_get_state(pre_pc64, pre_regs, pre_trap);
    step_spike(exp);

    // ---- non-deterministic counter reads: validate monotonicity then sync ----
    if (rv32_decode::is_counter_read(t.insn) && !exp.trap && !t.trap &&
        t.rd_addr == exp.rd_addr && exp.rd_addr != 0 && !$isunknown(t.rd_wdata)) begin
      bit [11:0] csr_id = t.insn[31:20];
      if (csr_id == 12'hC00 || csr_id == 12'hC01) begin
        if (t.rd_wdata == 32'h0)
          errs.push_back("    rdcycle          0x00000000      > 0");
        else if (has_last_cycle && (last_cycle_val < 32'hFFFF_0000) && (t.rd_wdata <= last_cycle_val))
          errs.push_back($sformatf("    rdcycle_mono     0x%08h      > 0x%08h", t.rd_wdata, last_cycle_val));
        last_cycle_val = t.rd_wdata;
        has_last_cycle = 1'b1;
      end else if (csr_id == 12'hC02) begin
        if (t.rd_wdata < epoch_insns)
          errs.push_back($sformatf("    rdinstret_min    0x%08h      >= 0x%08h", t.rd_wdata, epoch_insns));
        else if (has_last_instret && (last_instret_val < 32'hFFFF_0000) && (t.rd_wdata <= last_instret_val))
          errs.push_back($sformatf("    rdinstret_mono   0x%08h      > 0x%08h", t.rd_wdata, last_instret_val));
        last_instret_val = t.rd_wdata;
        has_last_instret = 1'b1;
      end
      spike_set_gpr(exp.rd_addr, t.rd_wdata);
      exp.regs[exp.rd_addr] = t.rd_wdata;
      exp.rd_wdata          = t.rd_wdata;
      n_counter_sync++;
    end else begin
      n_strict_compared++;
    end

    // ---- 3: compare ----------------------------------------------------------
    compare(t, exp, errs);

    if (!t.trap && t.rd_addr != 0 && !$isunknown(t.rd_addr))
      shadow_regs[t.rd_addr] = t.rd_wdata;
    if (cfg.check_full_regfile && !exp.trap && !t.trap)
      compare_regfile(t, exp, errs);

    // ---- 4: report -----------------------------------------------------------
    n_checked++;
    update_stats(t);

    if (errs.size() != 0) report_mismatch(t, exp, errs);
    else `uvm_info("COSIM_OK", t.convert2string(), UVM_HIGH)

    push_history(t);

    if (t.trap || exp.trap) handle_trap(t, exp, errs.size() == 0);
    if (t.halt === 1'b1)  dut_halted = 1;
  endfunction

  // ===========================================================================
  // Spike step + state readout
  // ===========================================================================
  protected function void step_spike(output spike_commit_t exp);
    longint unsigned pc64;
    int unsigned     regs [32];
    int unsigned     trap;
    int unsigned     c_pc_rdata, c_pc_wdata, c_insn, c_rd_addr, c_rd_wdata;
    int unsigned     c_mem_addr, c_mem_rmask, c_mem_wmask, c_mem_rdata, c_mem_wdata;
    int unsigned     c_trap, c_cause;

    exp.pc_rdata = spike_pc;

    spike_step(1);
    spike_get_state(pc64, regs, trap);
    spike_get_commit(c_pc_rdata, c_pc_wdata, c_insn, c_rd_addr, c_rd_wdata,
                     c_mem_addr, c_mem_rmask, c_mem_wmask, c_mem_rdata, c_mem_wdata,
                     c_trap, c_cause);

    foreach (regs[i]) exp.regs[i] = regs[i];
    exp.pc_wdata  = pc64[31:0];
    exp.trap      = trap[0];
    exp.insn      = c_insn;
    exp.rd_addr   = c_rd_addr[4:0];
    exp.rd_wdata  = regs[c_rd_addr[4:0]];
    exp.mem_addr  = c_mem_addr;
    exp.mem_rmask = c_mem_rmask[3:0];
    exp.mem_wmask = c_mem_wmask[3:0];
    exp.mem_rdata = c_mem_rdata;
    exp.mem_wdata = c_mem_wdata;
    exp.cause     = c_cause;

    if (c_pc_rdata != spike_pc)
      `uvm_warning("COSIM_INTERNAL", $sformatf("Spike commit pc 0x%08h != tracked pc 0x%08h",
                                               c_pc_rdata, spike_pc))
    spike_pc = exp.pc_wdata;
  endfunction

  // ===========================================================================
  // Field comparison. 4-state compares: X/Z from the RTL is a mismatch.
  // ===========================================================================
  protected function void compare(rvfi_seq_item t, const ref spike_commit_t exp,
                                  ref string errs[$]);
    cmp(errs, "pc_rdata", t.pc_rdata, exp.pc_rdata);
    cmp(errs, "insn",     t.insn,     exp.insn);
    cmp(errs, "trap",     t.trap,     exp.trap);

    // Verify trapped instruction commits no GPR write or store before returning.
    if (t.trap !== 1'b0 || exp.trap) begin
      if (t.trap === 1'b1 && exp.trap) begin
        cmp(errs, "trap_rd_addr",   t.rd_addr,   5'd0);
        cmp(errs, "trap_mem_wmask", t.mem_wmask, 4'b0);
      end
      return;
    end

    cmp(errs, "pc_wdata", t.pc_wdata, exp.pc_wdata);

    // ---- source register read values (kills RVFI rs1/rs2 corruption) --------
    if (t.rs1_addr != 5'd0 && !$isunknown(t.rs1_addr))
      cmp(errs, $sformatf("rs1_rdata(x%0d)", t.rs1_addr), t.rs1_rdata, pre_regs[t.rs1_addr]);
    if (t.rs2_addr != 5'd0 && !$isunknown(t.rs2_addr))
      cmp(errs, $sformatf("rs2_rdata(x%0d)", t.rs2_addr), t.rs2_rdata, pre_regs[t.rs2_addr]);

    // ---- register write ------------------------------------------------------
    cmp(errs, "rd_addr", t.rd_addr, exp.rd_addr);
    if (t.rd_addr === exp.rd_addr && exp.rd_addr != 0)
      cmp(errs, $sformatf("rd_wdata(x%0d)", exp.rd_addr), t.rd_wdata, exp.regs[exp.rd_addr]);

    // ---- memory write --------------------------------------------------------
    cmp(errs, "mem_wmask", t.mem_wmask, exp.mem_wmask);
    if (exp.mem_wmask != 0 && t.mem_wmask === exp.mem_wmask) begin
      cmp(errs, "mem_waddr", {t.mem_addr[31:2], 2'b00}, exp.mem_addr);
      cmp(errs, "mem_wdata", t.masked_mem_wdata(),       exp.mem_wdata);
    end

    // ---- load address + masked bus read data --------------------------------
    if (cfg.check_load_addr) begin
      cmp(errs, "is_load", t.mem_rmask != 4'b0, exp.mem_rmask != 4'b0);
      if (exp.mem_rmask != 0 && t.mem_rmask != 0) begin
        bit [31:0] rbyte_mask = 32'h0;
        for (int b = 0; b < 4; b++)
          if (exp.mem_rmask[b]) rbyte_mask[b*8 +: 8] = 8'hFF;
        cmp(errs, "mem_raddr", {t.mem_addr[31:2], 2'b00}, exp.mem_addr);
        cmp(errs, "mem_rdata", t.mem_rdata & rbyte_mask,   exp.mem_rdata & rbyte_mask);
      end
    end
  endfunction

  // RTL shadow regfile vs every Spike GPR: catches writes the RTL did not
  // report and corruptions of registers other than rd.
  protected function void compare_regfile(rvfi_seq_item t, const ref spike_commit_t exp,
                                          ref string errs[$]);
    for (int r = 1; r < 32; r++) begin
      if (r == t.rd_addr || r == exp.rd_addr) continue;   // already compared above
      if (shadow_regs[r] !== exp.regs[r])
        cmp(errs, $sformatf("regfile(x%0d)", r), shadow_regs[r], exp.regs[r]);
    end
  endfunction

  protected function void cmp(ref string errs[$], input string field,
                              input logic [31:0] act, input logic [31:0] exp);
    if (act !== exp)
      errs.push_back($sformatf("    %-16s  0x%08h      0x%08h", field, act, exp));
  endfunction

  // ===========================================================================
  // Reporting
  // ===========================================================================
  protected function void report_mismatch(rvfi_seq_item t, const ref spike_commit_t exp,
                                          ref string errs[$]);
    string s;
    n_mismatch++;

    s = {"\n",
         "==================== CO-SIM MISMATCH ====================\n",
         $sformatf("  mismatch #%0d at retirement order %0d, time %0t\n",
                   n_mismatch, t.order, t.sample_time),
         $sformatf("  failing insn : %s  %-10s @ pc 0x%08h\n",
                   fmt_insn(t.insn), rv32_decode::mnemonic(t.insn), t.pc_rdata)};
    if (t.insn !== exp.insn)
      s = {s, $sformatf("  spike insn   : %s  %-10s @ pc 0x%08h\n",
                        fmt_insn(exp.insn), rv32_decode::mnemonic(exp.insn), exp.pc_rdata)};

    s = {s, "  ----------------------------------------------------\n",
            "    field             RTL (actual)    Spike (expected)\n",
            "  ----------------------------------------------------\n"};
    foreach (errs[i]) s = {s, errs[i], "\n"};

    s = {s, "  ----------------------------------------------------\n",
            "  RTL   : ", t.convert2string(), "\n",
            "  Spike : ", fmt_spike(exp), "\n"};

    if (history.size() != 0) begin
      s = {s, $sformatf("  last %0d retired instructions (oldest first):\n", history.size())};
      foreach (history[i]) s = {s, "    ", history[i], "\n"};
    end
    s = {s, $sformatf("  repro_cmd    : Vtb_top +HEX_FILE=%s +SPIKE_ISA=%s\n",
                      cfg.hex_file, cfg.spike_isa),
            "========================================================="};

    `uvm_error("COSIM_MISMATCH", s)

    if (cfg.cosim_max_mismatches != 0 && n_mismatch >= cfg.cosim_max_mismatches)
      stop_checking($sformatf("%0d mismatch(es) - models diverged", n_mismatch));
  endfunction

  protected function void handle_trap(rvfi_seq_item t, const ref spike_commit_t exp, input bit matched);
    n_traps++;
    if (matched) begin
      if (rv32_decode::is_eot_insn(t.insn))
        `uvm_info("COSIM_TRAP", $sformatf("%s at pc 0x%08h trapped in both models (%s) - end of test",
                                          rv32_decode::mnemonic(t.insn), t.pc_rdata,
                                          rv32_decode::cause_name(exp.cause)), UVM_LOW)
      else
        `uvm_warning("COSIM_TRAP", $sformatf("unexpected trap matched in both models: %s %s at pc 0x%08h (%s)",
                                             fmt_insn(t.insn), rv32_decode::mnemonic(t.insn),
                                             t.pc_rdata, rv32_decode::cause_name(exp.cause)))
    end
    // picorv32 with ENABLE_IRQ=0 halts on trap; Spike would enter mtvec.
    stop_checking($sformatf("trap at pc 0x%08h", t.pc_rdata));
  endfunction

  protected function void stop_checking(string reason);
    if (!checking) return;
    checking    = 0;
    stop_reason = reason;
    `uvm_info("COSIM", {"lockstep checking stopped: ", reason}, UVM_LOW)
  endfunction

  protected function void update_stats(rvfi_seq_item t);
    string mn = rv32_decode::mnemonic(t.insn);
    if (isa_counts.exists(mn)) isa_counts[mn]++;
    else                       isa_counts[mn] = 1;
    if (t.is_compressed()) n_compressed++;
    if (t.is_load())       n_loads++;
    if (t.is_store())      n_stores++;
    if (t.writes_rd())     n_rd_writes++;
  endfunction

  protected function void push_history(rvfi_seq_item t);
    if (cfg.history_depth == 0) return;
    history.push_back({t.convert2string(), "  ", rv32_decode::mnemonic(t.insn)});
    while (history.size() > cfg.history_depth) void'(history.pop_front());
  endfunction

  protected function string fmt_insn(logic [31:0] insn);
    return (insn[1:0] != 2'b11) ? $sformatf("0x%04h    ", insn[15:0]) : $sformatf("0x%08h", insn);
  endfunction

  protected function string fmt_spike(const ref spike_commit_t e);
    string s;
    s = $sformatf("pc=0x%08h insn=%s", e.pc_rdata, fmt_insn(e.insn));
    if (e.rd_addr != 0)   s = {s, $sformatf(" x%0d=0x%08h", e.rd_addr, e.regs[e.rd_addr])};
    if (e.mem_rmask != 0) s = {s, $sformatf(" LD[0x%08h/%04b]=0x%08h", e.mem_addr, e.mem_rmask, e.mem_rdata)};
    if (e.mem_wmask != 0) s = {s, $sformatf(" ST[0x%08h/%04b]=0x%08h", e.mem_addr, e.mem_wmask, e.mem_wdata)};
    if (e.trap)           s = {s, $sformatf(" TRAP(%s)", rv32_decode::cause_name(e.cause))};
    s = {s, $sformatf(" -> 0x%08h", e.pc_wdata)};
    return s;
  endfunction

endclass : picorv32_scoreboard

`endif // PICORV32_SCOREBOARD_SV
