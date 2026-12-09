// =============================================================================
// picorv32_irq_if.sv
//   SystemVerilog interface for the PicoRV32 32-line interrupt interface
//   (irq[31:0] input to core, eoi[31:0] output from core).
//   Includes driver/monitor clocking blocks and SVA properties.
// =============================================================================
`ifndef PICORV32_IRQ_IF_SV
`define PICORV32_IRQ_IF_SV

interface picorv32_irq_if (
  input logic clk,
  input logic resetn
);
  timeunit      1ns;
  timeprecision 1ps;

  logic [31:0] irq;   // TB (master) -> DUT
  logic [31:0] eoi;   // DUT         -> TB
  bit          chk_en = 1'b1;

  initial begin
    irq = 32'h0000_0000;
  end

  // ---------------------------------------------------------------------------
  // Clocking blocks
  // ---------------------------------------------------------------------------
  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    input  resetn, eoi;
    output irq;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input resetn, irq, eoi;
  endclocking

  modport dut (input clk, resetn, irq, output eoi);
`ifndef VERILATOR
  modport drv (clocking drv_cb, input clk, resetn);
  modport mon (clocking mon_cb, input clk, resetn);
`endif

  // ---------------------------------------------------------------------------
  // Protocol assertions (SVA)
  // ---------------------------------------------------------------------------
  default clocking sva_cb @(posedge clk); endclocking
  default disable iff (!resetn || !chk_en);

  a_irq_known: assert property (
    !$isunknown(irq)
  ) else $error("[%m] irq contains X/Z");

  a_eoi_known: assert property (
    !$isunknown(eoi)
  ) else $error("[%m] eoi contains X/Z");

  // Coverage
  c_irq_asserted: cover property (irq != 32'h0);
  c_eoi_pulsed:   cover property (eoi != 32'h0);

endinterface : picorv32_irq_if

`endif // PICORV32_IRQ_IF_SV
