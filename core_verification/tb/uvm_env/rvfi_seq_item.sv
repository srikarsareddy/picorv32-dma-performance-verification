// =============================================================================
// rvfi_seq_item.sv
//   One retired instruction as reported by the RVFI port (NRET = 1).
//   Produced by rvfi_monitor; consumed by the scoreboard / coverage.
//
//   Fields are 4-state (logic) on purpose: an X leaking out of the DUT must
//   surface as a miscompare instead of being silently converted to 0.
// =============================================================================
`ifndef RVFI_SEQ_ITEM_SV
`define RVFI_SEQ_ITEM_SV

class rvfi_seq_item extends uvm_sequence_item;

  // ---------------------------------------------------------------------------
  // Retirement metadata
  // ---------------------------------------------------------------------------
  logic [63:0] order;        // retirement index, 0-based after reset
  logic [31:0] insn;         // 16-bit compressed insns are zero-extended
  logic        trap;
  logic        halt;
  logic        intr;
  logic [ 1:0] mode;
  logic [ 1:0] ixl;

  // ---------------------------------------------------------------------------
  // Program counter
  // ---------------------------------------------------------------------------
  logic [31:0] pc_rdata;     // PC of this instruction
  logic [31:0] pc_wdata;     // PC of the next instruction

  // ---------------------------------------------------------------------------
  // Integer register file
  // ---------------------------------------------------------------------------
  logic [ 4:0] rs1_addr;
  logic [ 4:0] rs2_addr;
  logic [31:0] rs1_rdata;
  logic [31:0] rs2_rdata;
  logic [ 4:0] rd_addr;      // 0 => no architectural register write
  logic [31:0] rd_wdata;

  // ---------------------------------------------------------------------------
  // Data memory access (picorv32: word-aligned addr + byte-lane masks)
  // ---------------------------------------------------------------------------
  logic [31:0] mem_addr;
  logic [ 3:0] mem_rmask;
  logic [ 3:0] mem_wmask;
  logic [31:0] mem_rdata;
  logic [31:0] mem_wdata;

  // ---------------------------------------------------------------------------
  // Counter CSRs (used to sync non-deterministic rdcycle/rdinstret into Spike)
  // ---------------------------------------------------------------------------
  logic [63:0] csr_mcycle_rmask;
  logic [63:0] csr_mcycle_rdata;
  logic [63:0] csr_minstret_rmask;
  logic [63:0] csr_minstret_rdata;

  // ---------------------------------------------------------------------------
  // Debug
  // ---------------------------------------------------------------------------
  time         sample_time;

  `uvm_object_utils(rvfi_seq_item)

  function new(string name = "rvfi_seq_item");
    super.new(name);
  endfunction

  // ---------------------------------------------------------------------------
  // Decode helpers
  // ---------------------------------------------------------------------------
  function bit is_compressed();
    return (insn[1:0] != 2'b11);
  endfunction

  function int unsigned insn_len();
    return is_compressed() ? 2 : 4;
  endfunction

  function bit writes_rd();
    return (rd_addr != 5'd0);
  endfunction

  function bit is_load();
    return (mem_rmask != 4'b0);
  endfunction

  function bit is_store();
    return (mem_wmask != 4'b0);
  endfunction

  function bit reads_counter();
    return (csr_mcycle_rmask != 64'd0) || (csr_minstret_rmask != 64'd0);
  endfunction

  // Store data with disabled byte lanes forced to zero (lane-accurate compare).
  function logic [31:0] masked_mem_wdata();
    for (int b = 0; b < 4; b++)
      masked_mem_wdata[8*b +: 8] = mem_wmask[b] ? mem_wdata[8*b +: 8] : 8'h00;
  endfunction

  // ---------------------------------------------------------------------------
  // Standard UVM hooks
  // ---------------------------------------------------------------------------
  virtual function void do_copy(uvm_object rhs);
    rvfi_seq_item rhs_;
    if (!$cast(rhs_, rhs))
      `uvm_fatal("RVFI_ITEM", "do_copy: type mismatch")
    super.do_copy(rhs);
    order              = rhs_.order;
    insn               = rhs_.insn;
    trap               = rhs_.trap;
    halt               = rhs_.halt;
    intr               = rhs_.intr;
    mode               = rhs_.mode;
    ixl                = rhs_.ixl;
    pc_rdata           = rhs_.pc_rdata;
    pc_wdata           = rhs_.pc_wdata;
    rs1_addr           = rhs_.rs1_addr;
    rs2_addr           = rhs_.rs2_addr;
    rs1_rdata          = rhs_.rs1_rdata;
    rs2_rdata          = rhs_.rs2_rdata;
    rd_addr            = rhs_.rd_addr;
    rd_wdata           = rhs_.rd_wdata;
    mem_addr           = rhs_.mem_addr;
    mem_rmask          = rhs_.mem_rmask;
    mem_wmask          = rhs_.mem_wmask;
    mem_rdata          = rhs_.mem_rdata;
    mem_wdata          = rhs_.mem_wdata;
    csr_mcycle_rmask   = rhs_.csr_mcycle_rmask;
    csr_mcycle_rdata   = rhs_.csr_mcycle_rdata;
    csr_minstret_rmask = rhs_.csr_minstret_rmask;
    csr_minstret_rdata = rhs_.csr_minstret_rdata;
    sample_time        = rhs_.sample_time;
  endfunction

  // Architectural compare: only the state a golden ISS can predict.
  //   PC, instruction, trap, rd write (if any), memory write (if any).
  //   rs*_rdata / counters are intentionally excluded here.
  //   NOTE: the reference item must use the same memory convention
  //   (word-aligned mem_addr + byte-lane wmask); the scoreboard normalises it.
  virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
    rvfi_seq_item rhs_;
    bit ok = 1;
    if (!$cast(rhs_, rhs)) return 0;

    ok &= comparer.compare_field("pc_rdata", pc_rdata, rhs_.pc_rdata, 32);
    ok &= comparer.compare_field("insn",     insn,     rhs_.insn,     32);
    ok &= comparer.compare_field("trap",     trap,     rhs_.trap,      1);
    if (!trap)
      ok &= comparer.compare_field("pc_wdata", pc_wdata, rhs_.pc_wdata, 32);

    ok &= comparer.compare_field("rd_addr",  rd_addr,  rhs_.rd_addr,   5);
    if (writes_rd())
      ok &= comparer.compare_field("rd_wdata", rd_wdata, rhs_.rd_wdata, 32);

    ok &= comparer.compare_field("mem_wmask", mem_wmask, rhs_.mem_wmask, 4);
    if (is_store()) begin
      ok &= comparer.compare_field("mem_addr",  mem_addr, rhs_.mem_addr, 32);
      ok &= comparer.compare_field("mem_wdata", masked_mem_wdata(),
                                   rhs_.masked_mem_wdata(), 32);
    end
    return ok;
  endfunction

  // Spike-commit-log-like one-liner, easy to diff against `spike --log-commits`.
  virtual function string convert2string();
    string s;
    s = $sformatf("[%0d] pc=0x%08h insn=0x%s",
                  order, pc_rdata,
                  is_compressed() ? $sformatf("%04h    ", insn[15:0])
                                  : $sformatf("%08h", insn));
    if (writes_rd())
      s = {s, $sformatf(" x%0d=0x%08h", rd_addr, rd_wdata)};
    if (is_load())
      s = {s, $sformatf(" LD[0x%08h/%04b]=0x%08h", mem_addr, mem_rmask, mem_rdata)};
    if (is_store())
      s = {s, $sformatf(" ST[0x%08h/%04b]=0x%08h", mem_addr, mem_wmask, mem_wdata)};
    if (trap) s = {s, " TRAP"};
    if (halt) s = {s, " HALT"};
    if (intr) s = {s, " INTR"};
    s = {s, $sformatf(" -> 0x%08h", pc_wdata)};
    return s;
  endfunction

  virtual function void do_print(uvm_printer printer);
    super.do_print(printer);
    printer.print_field("order",     order,     64, UVM_DEC);
    printer.print_field("pc_rdata",  pc_rdata,  32, UVM_HEX);
    printer.print_field("pc_wdata",  pc_wdata,  32, UVM_HEX);
    printer.print_field("insn",      insn,      32, UVM_HEX);
    printer.print_field("trap",      trap,       1, UVM_BIN);
    printer.print_field("rd_addr",   rd_addr,    5, UVM_DEC);
    printer.print_field("rd_wdata",  rd_wdata,  32, UVM_HEX);
    printer.print_field("mem_addr",  mem_addr,  32, UVM_HEX);
    printer.print_field("mem_rmask", mem_rmask,  4, UVM_BIN);
    printer.print_field("mem_wmask", mem_wmask,  4, UVM_BIN);
    printer.print_field("mem_rdata", mem_rdata, 32, UVM_HEX);
    printer.print_field("mem_wdata", mem_wdata, 32, UVM_HEX);
  endfunction

endclass : rvfi_seq_item

`endif // RVFI_SEQ_ITEM_SV
