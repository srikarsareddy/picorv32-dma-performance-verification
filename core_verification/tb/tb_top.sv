// =============================================================================
// tb_top.sv
//   Top-level testbench for picorv32 (RV32IMC) UVM verification.
//
//   Required compile defines:
//     +define+RISCV_FORMAL         exposes the RVFI ports on picorv32 (no RTL edits)
//   Must NOT be defined:
//     RISCV_FORMAL_ALTOPS          replaces MUL/DIV with formal-friendly
//                                  alternate ops -> would never match Spike
// =============================================================================
`timescale 1ns/1ps

module tb_top;

  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import picorv32_env_pkg::*;   // ensures env classes are elaborated / factory-registered
  import picorv32_test_pkg::*;  // registers UVM tests (base_test, etc.)

  // ---------------------------------------------------------------------------
  // TB / DUT configuration
  // ---------------------------------------------------------------------------
  parameter real         CLK_PERIOD_NS  = 10.0;          // 100 MHz
  parameter int unsigned RESET_CYCLES   = 10;

  // Reset vector aligned with Spike's DRAM base and the riscv-dv default linker.
  parameter logic [31:0] PROGADDR_RESET = 32'h8000_0000;
  parameter logic [31:0] PROGADDR_IRQ   = 32'h8000_0010;  // unused (IRQ disabled)
  // 0xFFFF_FFFF = core does NOT initialise sp at reset. Must stay this way:
  // a hidden reset-time write to x2 would never be seen by Spike.
  parameter logic [31:0] STACKADDR      = 32'hFFFF_FFFF;

  parameter bit ENABLE_FAST_MUL = 1'b0;  // 0: sequential pcpi_mul, 1: pcpi_fast_mul
  parameter bit ENABLE_IRQ_DUT  = 1'b0;  // 0: Spike lockstep, 1: IRQ controller mode

  // ---------------------------------------------------------------------------
  // Compile-time guards
  // ---------------------------------------------------------------------------
`ifndef RISCV_FORMAL
  initial $fatal(1, "tb_top: compile with +define+RISCV_FORMAL to enable RVFI ports");
`endif
`ifdef RISCV_FORMAL_ALTOPS
  initial $fatal(1, "tb_top: RISCV_FORMAL_ALTOPS must not be defined (breaks MUL/DIV vs Spike)");
`endif

  // ---------------------------------------------------------------------------
  // Clock and reset
  // ---------------------------------------------------------------------------
  logic clk;
  logic resetn;

  initial begin
    clk = 1'b0;
    forever #(CLK_PERIOD_NS/2.0) clk = ~clk;
  end

  // Synchronous active-low reset (picorv32 samples resetn on posedge clk).
  // Supports +MID_RESET_CYCLE=<N> (or defaults to 80 for reset_mid_exec_test).
  initial begin
    int unsigned mid_reset_cycle = 0;
    string tname = "";
    resetn = 1'b0;
    repeat (RESET_CYCLES) @(posedge clk);
    resetn <= 1'b1;
    if (!$value$plusargs("MID_RESET_CYCLE=%d", mid_reset_cycle)) begin
      if ($value$plusargs("UVM_TESTNAME=%s", tname) && tname == "reset_mid_exec_test")
        mid_reset_cycle = 80;
    end
    if (mid_reset_cycle > 0) begin
      repeat (mid_reset_cycle) @(posedge clk);
      resetn <= 1'b0;
      repeat (8) @(posedge clk);
      resetn <= 1'b1;
    end
  end

  // ---------------------------------------------------------------------------
  // Interfaces
  // ---------------------------------------------------------------------------
  picorv32_mem_if  mem_if  (.clk(clk), .resetn(resetn));
  picorv32_rvfi_if rvfi_if (.clk(clk), .resetn(resetn));
  picorv32_irq_if  irq_if  (.clk(clk), .resetn(resetn));

  // ---------------------------------------------------------------------------
  // DUT: picorv32 configured as RV32IMC
  // ---------------------------------------------------------------------------
  picorv32 #(
    .ENABLE_COUNTERS      (1),
    .ENABLE_COUNTERS64    (1),
    .ENABLE_REGS_16_31    (1),            // full RV32I register file (not RV32E)
    .ENABLE_REGS_DUALPORT (1),
    .LATCHED_MEM_RDATA    (0),
    .TWO_STAGE_SHIFT      (1),
    .BARREL_SHIFTER       (1),
    .TWO_CYCLE_COMPARE    (0),
    .TWO_CYCLE_ALU        (0),
    .COMPRESSED_ISA       (1),            // C
    .CATCH_MISALIGN       (1),
    .CATCH_ILLINSN        (1),
    .ENABLE_PCPI          (0),            // no external co-processor
    .ENABLE_MUL           (!ENABLE_FAST_MUL), // M: MUL/MULH/MULHSU/MULHU
    .ENABLE_FAST_MUL      (ENABLE_FAST_MUL),
    .ENABLE_DIV           (1),            // M: DIV/DIVU/REM/REMU
    .ENABLE_IRQ           (ENABLE_IRQ_DUT),
    .ENABLE_IRQ_QREGS     (ENABLE_IRQ_DUT),
    .ENABLE_IRQ_TIMER     (ENABLE_IRQ_DUT),
    .ENABLE_TRACE         (0),
    .REGS_INIT_ZERO       (1),            // match Spike's zeroed reset GPR state
    .MASKED_IRQ           (32'h0000_0000),
    .LATCHED_IRQ          (32'hFFFF_FFFF),
    .PROGADDR_RESET       (PROGADDR_RESET),
    .PROGADDR_IRQ         (PROGADDR_IRQ),
    .STACKADDR            (STACKADDR)
  ) u_dut (
    .clk          (clk),
    .resetn       (resetn),
    .trap         (rvfi_if.trap),

    // Native memory interface
    .mem_valid    (mem_if.mem_valid),
    .mem_instr    (mem_if.mem_instr),
    .mem_ready    (mem_if.mem_ready),
    .mem_addr     (mem_if.mem_addr),
    .mem_wdata    (mem_if.mem_wdata),
    .mem_wstrb    (mem_if.mem_wstrb),
    .mem_rdata    (mem_if.mem_rdata),

    // Look-ahead interface (unused)
    .mem_la_read  (),
    .mem_la_write (),
    .mem_la_addr  (),
    .mem_la_wdata (),
    .mem_la_wstrb (),

    // External PCPI (unused; internal MUL/DIV PCPI cores still enabled)
    .pcpi_valid   (),
    .pcpi_insn    (),
    .pcpi_rs1     (),
    .pcpi_rs2     (),
    .pcpi_wr      (1'b0),
    .pcpi_rd      (32'h0),
    .pcpi_wait    (1'b0),
    .pcpi_ready   (1'b0),

    // IRQ interface (driven/monitored by UVM irq_agent)
    .irq          (irq_if.irq),
    .eoi          (irq_if.eoi),

`ifdef RISCV_FORMAL
    // RVFI
    .rvfi_valid              (rvfi_if.rvfi_valid),
    .rvfi_order              (rvfi_if.rvfi_order),
    .rvfi_insn               (rvfi_if.rvfi_insn),
    .rvfi_trap               (rvfi_if.rvfi_trap),
    .rvfi_halt               (rvfi_if.rvfi_halt),
    .rvfi_intr               (rvfi_if.rvfi_intr),
    .rvfi_mode               (rvfi_if.rvfi_mode),
    .rvfi_ixl                (rvfi_if.rvfi_ixl),
    .rvfi_rs1_addr           (rvfi_if.rvfi_rs1_addr),
    .rvfi_rs2_addr           (rvfi_if.rvfi_rs2_addr),
    .rvfi_rs1_rdata          (rvfi_if.rvfi_rs1_rdata),
    .rvfi_rs2_rdata          (rvfi_if.rvfi_rs2_rdata),
    .rvfi_rd_addr            (rvfi_if.rvfi_rd_addr),
    .rvfi_rd_wdata           (rvfi_if.rvfi_rd_wdata),
    .rvfi_pc_rdata           (rvfi_if.rvfi_pc_rdata),
    .rvfi_pc_wdata           (rvfi_if.rvfi_pc_wdata),
    .rvfi_mem_addr           (rvfi_if.rvfi_mem_addr),
    .rvfi_mem_rmask          (rvfi_if.rvfi_mem_rmask),
    .rvfi_mem_wmask          (rvfi_if.rvfi_mem_wmask),
    .rvfi_mem_rdata          (rvfi_if.rvfi_mem_rdata),
    .rvfi_mem_wdata          (rvfi_if.rvfi_mem_wdata),
    .rvfi_csr_mcycle_rmask   (rvfi_if.rvfi_csr_mcycle_rmask),
    .rvfi_csr_mcycle_wmask   (rvfi_if.rvfi_csr_mcycle_wmask),
    .rvfi_csr_mcycle_rdata   (rvfi_if.rvfi_csr_mcycle_rdata),
    .rvfi_csr_mcycle_wdata   (rvfi_if.rvfi_csr_mcycle_wdata),
    .rvfi_csr_minstret_rmask (rvfi_if.rvfi_csr_minstret_rmask),
    .rvfi_csr_minstret_wmask (rvfi_if.rvfi_csr_minstret_wmask),
    .rvfi_csr_minstret_rdata (rvfi_if.rvfi_csr_minstret_rdata),
    .rvfi_csr_minstret_wdata (rvfi_if.rvfi_csr_minstret_wdata),
`endif

    // Trace (disabled)
    .trace_valid  (),
    .trace_data   ()
  );

  // ---------------------------------------------------------------------------
  // UVM: publish virtual interfaces and start the test
  // ---------------------------------------------------------------------------
  initial begin
    uvm_config_db#(virtual picorv32_mem_if )::set(null, "uvm_test_top*", "mem_vif",  mem_if);
    uvm_config_db#(virtual picorv32_rvfi_if)::set(null, "uvm_test_top*", "rvfi_vif", rvfi_if);
    uvm_config_db#(virtual picorv32_irq_if )::set(null, "uvm_test_top*", "irq_vif",  irq_if);

    // Reset vector is shared with the Spike DPI wrapper and the memory agent.
    uvm_config_db#(bit [31:0])::set(null, "uvm_test_top*", "progaddr_reset", PROGADDR_RESET);
    uvm_config_db#(bit)::set(null, "uvm_test_top*", "irq_mode", ENABLE_IRQ_DUT);
    rvfi_if.irq_mode_en = ENABLE_IRQ_DUT;

    // Global watchdog; override with +UVM_TIMEOUT=<ns>,YES
    uvm_root::get().set_timeout(10ms, 1);

    run_test();   // test selected via +UVM_TESTNAME=<test>
  end

  // ---------------------------------------------------------------------------
  // Waveform dump (writes dump.vcd when +WAVES or +define+WAVES is enabled)
  // ---------------------------------------------------------------------------
  initial begin
`ifdef WAVES
    $dumpfile("dump.vcd");
    $dumpvars(0, tb_top.u_dut);
`else
    if ($test$plusargs("WAVES")) begin
      $dumpfile("dump.vcd");
      $dumpvars(0, tb_top.u_dut);
    end
`endif
  end

endmodule : tb_top
