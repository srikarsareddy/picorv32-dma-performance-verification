// =============================================================================
// picorv32_mem_if.sv
//   Native PicoRV32 memory interface (valid/ready handshake, single outstanding).
//
//   Protocol summary (from the PicoRV32 spec):
//     * Core asserts mem_valid and holds mem_instr/mem_addr/mem_wdata/mem_wstrb
//       stable until the slave asserts mem_ready.
//     * A transfer happens on a rising clk edge where mem_valid && mem_ready.
//     * mem_wstrb == 0 -> read  (instruction fetch if mem_instr == 1)
//       mem_wstrb != 0 -> write (mem_instr is always 0)
//     * mem_addr is always word-aligned; sub-word accesses use mem_wstrb.
//
//   The UVM memory agent acts as the SLAVE: it drives mem_ready / mem_rdata.
// =============================================================================
`ifndef PICORV32_MEM_IF_SV
`define PICORV32_MEM_IF_SV

interface picorv32_mem_if (
  input logic clk,
  input logic resetn
);
  timeunit      1ns;
  timeprecision 1ps;

  // ---------------------------------------------------------------------------
  // Signals
  // ---------------------------------------------------------------------------
  // Core (master) -> memory (slave)
  logic        mem_valid;
  logic        mem_instr;
  logic [31:0] mem_addr;
  logic [31:0] mem_wdata;
  logic [ 3:0] mem_wstrb;

  // Memory (slave) -> core (master)
  logic        mem_ready;
  logic [31:0] mem_rdata;

  // Checker enable - tests that deliberately violate protocol can clear this.
  bit          chk_en = 1'b1;

  // Defined slave outputs before the UVM driver takes control.
  initial begin
    mem_ready = 1'b0;
    mem_rdata = '0;
  end

  // ---------------------------------------------------------------------------
  // Clocking blocks
  // ---------------------------------------------------------------------------
  // Slave driver: clocked on the FALLING edge.
  //   All picorv32 memory outputs are registers updated at posedge. Sampling at
  //   negedge sees the request in the same cycle it is issued, and driving at
  //   negedge (+skew) makes mem_ready visible at the very next posedge. This is
  //   what enables TRUE zero-wait-state responses (mem_valid high for exactly
  //   one cycle). Requires a ~50% duty-cycle clock (provided by tb_top).
  clocking drv_cb @(negedge clk);
    default input #1step output #1;
    input  resetn;
    input  mem_valid, mem_instr, mem_addr, mem_wdata, mem_wstrb;
    output mem_ready, mem_rdata;
  endclocking

  // Passive monitor: samples everything at the DUT's active (rising) edge.
  clocking mon_cb @(posedge clk);
    default input #1step;
    input resetn;
    input mem_valid, mem_instr, mem_addr, mem_wdata, mem_wstrb;
    input mem_ready, mem_rdata;
  endclocking

  // ---------------------------------------------------------------------------
  // Modports
  // ---------------------------------------------------------------------------
  modport dut (
    input  clk, resetn, mem_ready, mem_rdata,
    output mem_valid, mem_instr, mem_addr, mem_wdata, mem_wstrb
  );

`ifndef VERILATOR
  modport drv (clocking drv_cb, input clk, resetn);
  modport mon (clocking mon_cb, input clk, resetn);
`endif

  // ---------------------------------------------------------------------------
  // Protocol assertions (SVA)
  // ---------------------------------------------------------------------------
  default clocking sva_cb @(posedge clk); endclocking
  default disable iff (!resetn || !chk_en);

  // Reset invariant: while reset is asserted, bus outputs must stay idle.
  a_reset_mem_idle: assert property (
    @(posedge clk) disable iff (!chk_en)
    (!resetn && $past(!resetn)) |-> (!mem_valid && (mem_wstrb == 4'b0000))
  ) else $error("[%m] mem_valid or mem_wstrb active during reset");

  // [Required] Slave may only assert mem_ready while a request is pending.
  a_ready_only_with_valid: assert property (
    mem_ready |-> mem_valid
  ) else $error("[%m] mem_ready asserted while mem_valid is low");

  // Master must hold mem_valid until the handshake completes.
  a_valid_held_until_ready: assert property (
    (mem_valid && !mem_ready) |=> mem_valid
  ) else $error("[%m] mem_valid dropped before mem_ready");

  // Master must hold the request stable while waiting.
  a_req_stable: assert property (
    (mem_valid && !mem_ready) |=> $stable({mem_instr, mem_addr, mem_wstrb})
  ) else $error("[%m] request changed while waiting for mem_ready");

  a_wdata_stable: assert property (
    (mem_valid && !mem_ready && (mem_wstrb != 4'b0)) |=> $stable(mem_wdata)
  ) else $error("[%m] mem_wdata changed while waiting for mem_ready");

  // Instruction fetches are never writes.
  a_fetch_is_read: assert property (
    (mem_valid && mem_instr) |-> (mem_wstrb == 4'b0000)
  ) else $error("[%m] mem_instr asserted with non-zero mem_wstrb");

  // Address is always word-aligned on the native interface.
  a_addr_aligned: assert property (
    mem_valid |-> (mem_addr[1:0] == 2'b00)
  ) else $error("[%m] unaligned mem_addr 0x%08h", mem_addr);

  // Only byte / naturally-aligned half / word strobes are legal.
  a_legal_wstrb: assert property (
    mem_valid |-> (mem_wstrb inside {4'b0000,
                                     4'b0001, 4'b0010, 4'b0100, 4'b1000,
                                     4'b0011, 4'b1100,
                                     4'b1111})
  ) else $error("[%m] illegal mem_wstrb 4'b%04b", mem_wstrb);

  // X-checks on control signals.
  a_valid_known: assert property (
    !$isunknown(mem_valid)
  ) else $error("[%m] mem_valid is X/Z");

  a_ready_known: assert property (
    !$isunknown(mem_ready)
  ) else $error("[%m] mem_ready is X/Z (TB slave bug)");

  a_req_known: assert property (
    mem_valid |-> !$isunknown({mem_instr, mem_addr, mem_wstrb})
  ) else $error("[%m] request fields X/Z while mem_valid");

  a_rdata_known: assert property (
    (mem_valid && mem_ready && (mem_wstrb == 4'b0)) |-> !$isunknown(mem_rdata)
  ) else $error("[%m] mem_rdata X/Z on read handshake (TB slave bug)");

  // Enabled write bytes must carry known data.
  for (genvar b = 0; b < 4; b++) begin : g_wdata_known
    a_wbyte_known: assert property (
      (mem_valid && mem_wstrb[b]) |-> !$isunknown(mem_wdata[8*b +: 8])
    ) else $error("[%m] mem_wdata byte %0d X/Z with strobe set", b);
  end

  // ---------------------------------------------------------------------------
  // Protocol coverage
  // ---------------------------------------------------------------------------
  c_fetch:          cover property (mem_valid && mem_ready &&  mem_instr);
  c_load:           cover property (mem_valid && mem_ready && !mem_instr && (mem_wstrb == 0));
  c_store:          cover property (mem_valid && mem_ready && (mem_wstrb != 0));
`ifndef VERILATOR
  c_zero_wait:      cover property (!mem_valid ##1 (mem_valid && mem_ready));
  c_long_wait:      cover property ((mem_valid && !mem_ready)[*8] ##1 (mem_valid && mem_ready));
  c_back_to_back:   cover property ((mem_valid && mem_ready) ##1 !mem_valid ##1 (mem_valid && mem_ready));
`else
  int unsigned _wait_run_cnt;
  bit          _prev_xfer;
  always_ff @(posedge clk) begin
    if (!resetn) begin
      _wait_run_cnt <= 0;
      _prev_xfer    <= 0;
    end else begin
      _prev_xfer <= (mem_valid && mem_ready);
      if (mem_valid && !mem_ready) _wait_run_cnt <= _wait_run_cnt + 1;
      else                         _wait_run_cnt <= 0;
    end
  end
  c_zero_wait:      cover property (mem_valid && mem_ready && (_wait_run_cnt == 0));
  c_long_wait:      cover property (mem_valid && mem_ready && (_wait_run_cnt >= 8));
  c_back_to_back:   cover property (mem_valid && mem_ready && _prev_xfer);
`endif

endinterface : picorv32_mem_if

`endif // PICORV32_MEM_IF_SV
