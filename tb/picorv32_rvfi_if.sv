// =============================================================================
// picorv32_rvfi_if.sv
//   RISC-V Formal Interface (RVFI) - NRET = 1, XLEN = 32, ILEN = 32.
//   Driven only by the DUT (picorv32 compiled with `define RISCV_FORMAL).
//   Consumed passively by the UVM RVFI monitor.
//
//   Besides the requested RVFI ports, this interface also carries:
//     * rvfi_ixl                 - part of the picorv32 RVFI port list
//     * rvfi_csr_mcycle_* /
//       rvfi_csr_minstret_*      - needed later to sync non-deterministic
//                                  counter reads (rdcycle/rdinstret) into Spike
//     * trap                     - core trap/halt status pin (end-of-test)
// =============================================================================
`ifndef PICORV32_RVFI_IF_SV
`define PICORV32_RVFI_IF_SV

interface picorv32_rvfi_if (
  input logic clk,
  input logic resetn
);
  timeunit      1ns;
  timeprecision 1ps;

  // ---------------------------------------------------------------------------
  // RVFI signals
  // ---------------------------------------------------------------------------
  logic        rvfi_valid;
  logic [63:0] rvfi_order;
  logic [31:0] rvfi_insn;
  logic        rvfi_trap;
  logic        rvfi_halt;
  logic        rvfi_intr;
  logic [ 1:0] rvfi_mode;
  logic [ 1:0] rvfi_ixl;

  logic [ 4:0] rvfi_rs1_addr;
  logic [ 4:0] rvfi_rs2_addr;
  logic [31:0] rvfi_rs1_rdata;
  logic [31:0] rvfi_rs2_rdata;
  logic [ 4:0] rvfi_rd_addr;
  logic [31:0] rvfi_rd_wdata;

  logic [31:0] rvfi_pc_rdata;
  logic [31:0] rvfi_pc_wdata;

  logic [31:0] rvfi_mem_addr;
  logic [ 3:0] rvfi_mem_rmask;
  logic [ 3:0] rvfi_mem_wmask;
  logic [31:0] rvfi_mem_rdata;
  logic [31:0] rvfi_mem_wdata;

  // CSR extension (counters)
  logic [63:0] rvfi_csr_mcycle_rmask;
  logic [63:0] rvfi_csr_mcycle_wmask;
  logic [63:0] rvfi_csr_mcycle_rdata;
  logic [63:0] rvfi_csr_mcycle_wdata;
  logic [63:0] rvfi_csr_minstret_rmask;
  logic [63:0] rvfi_csr_minstret_wmask;
  logic [63:0] rvfi_csr_minstret_rdata;
  logic [63:0] rvfi_csr_minstret_wdata;

  // Core status
  logic        trap;

  bit          chk_en = 1'b1;

  // ---------------------------------------------------------------------------
  // Clocking block (monitor only - this interface is never driven by the TB)
  // ---------------------------------------------------------------------------
  clocking mon_cb @(posedge clk);
    default input #1step;
    input resetn;
    input rvfi_valid, rvfi_order, rvfi_insn, rvfi_trap, rvfi_halt, rvfi_intr,
          rvfi_mode, rvfi_ixl,
          rvfi_rs1_addr, rvfi_rs2_addr, rvfi_rs1_rdata, rvfi_rs2_rdata,
          rvfi_rd_addr, rvfi_rd_wdata,
          rvfi_pc_rdata, rvfi_pc_wdata,
          rvfi_mem_addr, rvfi_mem_rmask, rvfi_mem_wmask,
          rvfi_mem_rdata, rvfi_mem_wdata,
          rvfi_csr_mcycle_rmask,   rvfi_csr_mcycle_wmask,
          rvfi_csr_mcycle_rdata,   rvfi_csr_mcycle_wdata,
          rvfi_csr_minstret_rmask, rvfi_csr_minstret_wmask,
          rvfi_csr_minstret_rdata, rvfi_csr_minstret_wdata,
          trap;
  endclocking

  // ---------------------------------------------------------------------------
  // Modports
  // ---------------------------------------------------------------------------
  modport dut (
    input  clk, resetn,
    output rvfi_valid, rvfi_order, rvfi_insn, rvfi_trap, rvfi_halt, rvfi_intr,
           rvfi_mode, rvfi_ixl,
           rvfi_rs1_addr, rvfi_rs2_addr, rvfi_rs1_rdata, rvfi_rs2_rdata,
           rvfi_rd_addr, rvfi_rd_wdata,
           rvfi_pc_rdata, rvfi_pc_wdata,
           rvfi_mem_addr, rvfi_mem_rmask, rvfi_mem_wmask,
           rvfi_mem_rdata, rvfi_mem_wdata,
           rvfi_csr_mcycle_rmask,   rvfi_csr_mcycle_wmask,
           rvfi_csr_mcycle_rdata,   rvfi_csr_mcycle_wdata,
           rvfi_csr_minstret_rmask, rvfi_csr_minstret_wmask,
           rvfi_csr_minstret_rdata, rvfi_csr_minstret_wdata,
           trap
  );

`ifndef VERILATOR
  modport mon (clocking mon_cb, input clk, resetn);
`endif

  // ---------------------------------------------------------------------------
  // RVFI sanity assertions (spec-level invariants, independent of Spike)
  // ---------------------------------------------------------------------------
  default clocking sva_cb @(posedge clk); endclocking
  default disable iff (!resetn || !chk_en);

  a_valid_known: assert property (
    !$isunknown(rvfi_valid)
  ) else $error("[%m] rvfi_valid is X/Z");

  a_fields_known: assert property (
    rvfi_valid |-> !$isunknown({rvfi_order, rvfi_insn, rvfi_trap, rvfi_halt,
                                rvfi_intr, rvfi_mode, rvfi_pc_rdata,
                                rvfi_rd_addr, rvfi_mem_rmask, rvfi_mem_wmask})
  ) else $error("[%m] RVFI control fields X/Z on retirement");

  a_rd_wdata_known: assert property (
    (rvfi_valid && (rvfi_rd_addr != 5'd0)) |-> !$isunknown(rvfi_rd_wdata)
  ) else $error("[%m] rvfi_rd_wdata X/Z for x%0d", rvfi_rd_addr);

  // RVFI spec: x0 reads/writes must report zero.
  a_rd_x0_zero: assert property (
    (rvfi_valid && (rvfi_rd_addr == 5'd0)) |-> (rvfi_rd_wdata == 32'h0)
  ) else $error("[%m] rd=x0 with non-zero rvfi_rd_wdata 0x%08h", rvfi_rd_wdata);

  a_rs1_x0_zero: assert property (
    (rvfi_valid && (rvfi_rs1_addr == 5'd0)) |-> (rvfi_rs1_rdata == 32'h0)
  ) else $error("[%m] rs1=x0 with non-zero rvfi_rs1_rdata");

  a_rs2_x0_zero: assert property (
    (rvfi_valid && (rvfi_rs2_addr == 5'd0)) |-> (rvfi_rs2_rdata == 32'h0)
  ) else $error("[%m] rs2=x0 with non-zero rvfi_rs2_rdata");

  // PicoRV32 is M-mode only, RV32.
  a_mode_m: assert property (
    rvfi_valid |-> (rvfi_mode == 2'b11)
  ) else $error("[%m] rvfi_mode=%0d, expected M-mode (3)", rvfi_mode);

  a_ixl_32: assert property (
    rvfi_valid |-> (rvfi_ixl == 2'b01)
  ) else $error("[%m] rvfi_ixl=%0d, expected 1 (XLEN=32)", rvfi_ixl);

  // With C extension: PC is at least half-word aligned.
  a_pc_rdata_aligned: assert property (
    rvfi_valid |-> (rvfi_pc_rdata[0] == 1'b0)
  ) else $error("[%m] odd rvfi_pc_rdata 0x%08h", rvfi_pc_rdata);

  a_pc_wdata_aligned: assert property (
    (rvfi_valid && !rvfi_trap) |-> (rvfi_pc_wdata[0] == 1'b0)
  ) else $error("[%m] odd rvfi_pc_wdata 0x%08h", rvfi_pc_wdata);

  // Compressed instructions are reported zero-extended in rvfi_insn.
  a_cinsn_zero_ext: assert property (
    (rvfi_valid && (rvfi_insn[1:0] != 2'b11)) |-> (rvfi_insn[31:16] == 16'h0)
  ) else $error("[%m] 16-bit insn with non-zero upper half: 0x%08h", rvfi_insn);

  // No AMOs on picorv32: an instruction is a load or a store, never both.
  a_mem_rw_exclusive: assert property (
    rvfi_valid |-> !((rvfi_mem_rmask != 4'b0) && (rvfi_mem_wmask != 4'b0))
  ) else $error("[%m] rvfi_mem_rmask and rvfi_mem_wmask both non-zero");

  // Reset invariant: no instructions retire while resetn stays low.
  a_reset_rvfi_idle: assert property (
    @(posedge clk) disable iff (!chk_en)
    (!resetn && $past(!resetn)) |-> !rvfi_valid
  ) else $error("[%m] rvfi_valid asserted during reset");

  // Trap invariant: trapped instruction cannot write a GPR or perform a store.
  a_trap_no_side_effects: assert property (
    (rvfi_valid && rvfi_trap) |-> ((rvfi_rd_addr == 5'd0) && (rvfi_mem_wmask == 4'b0000))
  ) else $error("[%m] trapped instruction modified rd=x%0d or wmask=4'b%04b", rvfi_rd_addr, rvfi_mem_wmask);

  // rvfi_order must start at 0 after reset and increment by 1 per retirement.
  logic [63:0] exp_order;
  logic        halted;
  int unsigned _stall_cycles;
  bit          irq_mode_en = 1'b0;

  always_ff @(posedge clk) begin
    if (!resetn) begin
      exp_order     <= 64'd0;
      halted        <= 1'b0;
      _stall_cycles <= 0;
    end
    else begin
      if (rvfi_valid) begin
        if (chk_en) begin
          a_order_seq: assert (rvfi_order == exp_order)
            else $error("[%m] rvfi_order=%0d, expected %0d", rvfi_order, exp_order);
          a_no_retire_after_halt: assert (!halted)
            else $error("[%m] instruction retired after rvfi_halt");
        end
        exp_order     <= rvfi_order + 64'd1;   // resync to avoid cascaded errors
        _stall_cycles <= 0;
        if (rvfi_halt) halted <= 1'b1;
      end else if (!halted && chk_en && !irq_mode_en) begin
        _stall_cycles <= _stall_cycles + 1;
        a_forward_progress: assert (_stall_cycles < 2048)
          else $error("[%m] pipeline forward-progress stall > 2048 cycles without retirement");
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Coverage
  // ---------------------------------------------------------------------------
  c_retire:      cover property (rvfi_valid);
`ifndef VERILATOR
  c_retire_b2b:  cover property (rvfi_valid ##1 rvfi_valid);
`else
  bit _prev_rvfi_valid;
  always_ff @(posedge clk) _prev_rvfi_valid <= resetn && rvfi_valid;
  c_retire_b2b:  cover property (rvfi_valid && _prev_rvfi_valid);
`endif
  c_compressed:  cover property (rvfi_valid && (rvfi_insn[1:0] != 2'b11));
  c_load:        cover property (rvfi_valid && (rvfi_mem_rmask != 0));
  c_store:       cover property (rvfi_valid && (rvfi_mem_wmask != 0));
  c_trap:        cover property (rvfi_valid && rvfi_trap);
  c_intr:        cover property (rvfi_valid && rvfi_intr);

endinterface : picorv32_rvfi_if

`endif // PICORV32_RVFI_IF_SV
