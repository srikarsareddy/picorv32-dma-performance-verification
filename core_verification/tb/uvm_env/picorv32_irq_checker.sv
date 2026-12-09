// =============================================================================
// picorv32_irq_checker.sv
//   Architectural & protocol checker for PicoRV32 custom interrupt controller
//   (active when cfg.irq_mode == 1'b1, i.e., ENABLE_IRQ_DUT = 1).
//
//   Verifies:
//     1. First ISR instruction (rvfi_intr == 1) enters at PROGADDR_IRQ (0x8000_0010).
//     2. Nested interrupt entry is forbidden while already inside ISR.
//     3. EOI assertions only acknowledge unmasked IRQ bits ((eoi & irq_mask) == 0).
//     4. retirq restores exact pre-interrupt next PC and exits ISR cleanly.
//     5. maskirq returns previous shadow irq_mask and updates shadow mask.
// =============================================================================
`ifndef PICORV32_IRQ_CHECKER_SV
`define PICORV32_IRQ_CHECKER_SV

`uvm_analysis_imp_decl(_rvfi_irqchk)
`uvm_analysis_imp_decl(_irq_evt)

class picorv32_irq_checker extends uvm_component;

  `uvm_component_utils(picorv32_irq_checker)

  picorv32_env_cfg cfg;

  uvm_analysis_imp_rvfi_irqchk #(rvfi_seq_item, picorv32_irq_checker) rvfi_imp;
  uvm_analysis_imp_irq_evt     #(irq_seq_item,  picorv32_irq_checker) irq_imp;

  // Shadow architectural IRQ state
  bit [31:0] shadow_irq_mask = 32'hFFFF_FFFF;
  bit        in_isr          = 1'b0;
  bit        has_prev_pc     = 1'b0;
  bit [31:0] last_pc_wdata   = 32'h0;
  bit [31:0] expected_ret_pc = 32'h0;
  bit [31:0] progaddr_irq    = 32'h8000_0010;

  // Counters
  int unsigned n_rvfi_seen     = 0;
  int unsigned n_irq_entries   = 0;
  int unsigned n_retirqs       = 0;
  int unsigned n_maskirqs      = 0;
  int unsigned n_waitirqs      = 0;
  int unsigned n_timers        = 0;
  int unsigned n_getq_setq     = 0;
  int unsigned n_eoi_pulses    = 0;
  bit [31:0]   eoi_bits_seen   = 32'h0;
  int unsigned n_errors        = 0;

  // Deferred EOI/mask checking (RVFI lags DUT-internal irq_mask update)
  bit [31:0]   prev_eoi        = 32'h0;
  bit [31:0]   suspect_bits [$];
  time         suspect_time [$];
  localparam time MASK_GRACE   = 500ns;  // 50 cycles @ 10 ns

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rvfi_imp = new("rvfi_imp", this);
    irq_imp  = new("irq_imp",  this);
    if (cfg == null &&
        !uvm_config_db#(picorv32_env_cfg)::get(this, "", "env_cfg", cfg))
      `uvm_fatal("IRQ_CHK", "picorv32_irq_checker: missing env_cfg")
  endfunction

  function void reset_state();
    shadow_irq_mask = 32'hFFFF_FFFF;
    in_isr          = 1'b0;
    has_prev_pc     = 1'b0;
    last_pc_wdata   = 32'h0;
    expected_ret_pc = 32'h0;
  endfunction

  function void write_irq_evt(irq_seq_item t);
    bit [31:0] new_bits;
    if (!cfg.irq_mode) return;
    if ($isunknown(t.eoi_seen)) return;
    // Count rising EOI bits only (eoi stays asserted for the whole ISR).
    new_bits = t.eoi_seen & ~prev_eoi;
    prev_eoi = t.eoi_seen;
    if (new_bits != 32'h0) begin
      n_eoi_pulses++;
      eoi_bits_seen |= new_bits;
      // PicoRV32 updates irq_mask inside maskirq's execute state, a few cycles
      // before RVFI reports the retirement. Defer the mask check until RVFI
      // catches up instead of flagging a false error.
      if ((new_bits & shadow_irq_mask) != 32'h0) begin
        suspect_bits.push_back(new_bits);
        suspect_time.push_back($time);
      end
    end
  endfunction

  // Re-evaluate deferred EOI-vs-mask suspects against the RVFI-visible mask.
  protected function void resolve_suspects(time now, bit final_check);
    for (int i = suspect_bits.size() - 1; i >= 0; i--) begin
      if ((suspect_bits[i] & shadow_irq_mask) == 32'h0) begin
        suspect_bits.delete(i);
        suspect_time.delete(i);
      end else if (final_check || (now > suspect_time[i] + MASK_GRACE)) begin
        n_errors++;
        `uvm_error("IRQ_CHK_MASK",
                   $sformatf("EOI acknowledged masked IRQ bit(s): eoi=0x%08h mask=0x%08h (eoi @ %0t)",
                             suspect_bits[i], shadow_irq_mask, suspect_time[i]))
        suspect_bits.delete(i);
        suspect_time.delete(i);
      end
    end
  endfunction

  function void write_rvfi_irqchk(rvfi_seq_item t);
    logic [31:0] insn;
    bit is_custom0, is_getq, is_setq, is_retirq, is_maskirq, is_waitirq, is_timer;

    if (!cfg.irq_mode) return;
    n_rvfi_seen++;

    insn = t.insn;
    is_custom0 = (insn[6:0] == 7'b0001011);
    is_getq    = is_custom0 && (insn[31:25] == 7'b0000000);
    is_setq    = is_custom0 && (insn[31:25] == 7'b0000001);
    is_retirq  = is_custom0 && (insn[31:25] == 7'b0000010);
    is_maskirq = is_custom0 && (insn[31:25] == 7'b0000011);
    is_waitirq = is_custom0 && (insn[31:25] == 7'b0000100);
    is_timer   = is_custom0 && (insn[31:25] == 7'b0000101);

    // 1. Check interrupt entry semantics
    if (t.intr === 1'b1) begin
      n_irq_entries++;
      if (in_isr) begin
        n_errors++;
        `uvm_error("IRQ_CHK_NESTED", "Nested rvfi_intr observed while already inside ISR")
      end
      if (t.pc_rdata !== progaddr_irq) begin
        n_errors++;
        `uvm_error("IRQ_CHK_VEC",
                   $sformatf("rvfi_intr entered at 0x%08h, expected PROGADDR_IRQ 0x%08h",
                             t.pc_rdata, progaddr_irq))
      end
      if (!has_prev_pc) begin
        n_errors++;
        `uvm_error("IRQ_CHK_CTX", "rvfi_intr fired before any prior instruction/maskirq")
      end else begin
        expected_ret_pc = last_pc_wdata;
      end
      in_isr = 1'b1;
    end

    // 2. Check custom-0 IRQ instruction semantics
    if (is_getq || is_setq) n_getq_setq++;
    if (is_waitirq)           n_waitirqs++;
    if (is_timer)             n_timers++;

    if (is_maskirq && !t.trap) begin
      n_maskirqs++;
      if (t.rd_addr != 5'd0 && t.rd_wdata !== shadow_irq_mask) begin
        n_errors++;
        `uvm_error("IRQ_CHK_MASKRD",
                   $sformatf("maskirq returned 0x%08h, expected previous mask 0x%08h",
                             t.rd_wdata, shadow_irq_mask))
      end
      // Update shadow_irq_mask from rs1 value executed by DUT
      // Note: PicoRV32 sets dbg_rs1val even for maskirq; rs1=x0 yields 0.
      shadow_irq_mask = (insn[19:15] == 5'd0) ? 32'h0 : t.rs1_rdata;
    end

    if (is_retirq && !t.trap) begin
      n_retirqs++;
      if (!in_isr) begin
        n_errors++;
        `uvm_error("IRQ_CHK_RET", "retirq retired when not inside ISR")
      end else if (t.pc_wdata !== (expected_ret_pc & 32'hFFFF_FFFE)) begin
        n_errors++;
        `uvm_error("IRQ_CHK_RETPC",
                   $sformatf("retirq jumped to 0x%08h, expected saved return PC 0x%08h",
                             t.pc_wdata, expected_ret_pc & 32'hFFFF_FFFE))
      end
      in_isr = 1'b0;
    end

    last_pc_wdata = t.pc_wdata;
    has_prev_pc   = 1'b1;
    resolve_suspects($time, 1'b0);
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (!cfg.irq_mode) return;
    resolve_suspects($time, 1'b1);
    if (n_irq_entries == 0) begin
      n_errors++;
      `uvm_error("IRQ_CHK_VACUOUS", "IRQ mode enabled but zero interrupt entries (rvfi_intr=1) observed")
    end
    if (n_retirqs == 0) begin
      n_errors++;
      `uvm_error("IRQ_CHK_NORET", "IRQ mode enabled but zero retirq returns observed")
    end
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    if (!cfg.irq_mode) return;
    `uvm_info("IRQ_CHK",
              $sformatf("IRQ checker summary: status=%s entries=%0d retirqs=%0d maskirqs=%0d waitirqs=%0d timers=%0d getq/setq=%0d eoi_pulses=%0d eoi_bits=0x%08h errors=%0d",
                        (n_errors == 0) ? "PASSED" : "FAILED",
                        n_irq_entries, n_retirqs, n_maskirqs, n_waitirqs,
                        n_timers, n_getq_setq, n_eoi_pulses, eoi_bits_seen, n_errors),
              UVM_LOW)
  endfunction

endclass : picorv32_irq_checker

`endif // PICORV32_IRQ_CHECKER_SV
