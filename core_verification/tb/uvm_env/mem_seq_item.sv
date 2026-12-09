// =============================================================================
// mem_seq_item.sv
//   One completed native-memory transfer, as observed by mem_monitor.
// =============================================================================
`ifndef MEM_SEQ_ITEM_SV
`define MEM_SEQ_ITEM_SV

typedef enum bit [1:0] {
  MEM_FETCH = 2'd0,   // instruction fetch (mem_instr=1, wstrb=0)
  MEM_LOAD  = 2'd1,   // data read         (mem_instr=0, wstrb=0)
  MEM_STORE = 2'd2    // data write        (wstrb!=0)
} mem_access_e;

class mem_seq_item extends uvm_sequence_item;

  `uvm_object_utils(mem_seq_item)

  mem_access_e  kind;
  logic [31:0]  addr;
  logic [31:0]  wdata;
  logic [ 3:0]  wstrb;
  logic [31:0]  rdata;
  int unsigned  wait_cycles;   // cycles mem_valid was high before mem_ready
  time          sample_time;

  function new(string name = "mem_seq_item");
    super.new(name);
  endfunction

  virtual function void do_copy(uvm_object rhs);
    mem_seq_item rhs_;
    if (!$cast(rhs_, rhs)) `uvm_fatal("MEM_ITEM", "do_copy: type mismatch")
    super.do_copy(rhs);
    kind        = rhs_.kind;
    addr        = rhs_.addr;
    wdata       = rhs_.wdata;
    wstrb       = rhs_.wstrb;
    rdata       = rhs_.rdata;
    wait_cycles = rhs_.wait_cycles;
    sample_time = rhs_.sample_time;
  endfunction

  virtual function string convert2string();
    case (kind)
      MEM_STORE: return $sformatf("%-5s addr=0x%08h wdata=0x%08h wstrb=%04b wait=%0d",
                                  kind.name(), addr, wdata, wstrb, wait_cycles);
      default:   return $sformatf("%-5s addr=0x%08h rdata=0x%08h wait=%0d",
                                  kind.name(), addr, rdata, wait_cycles);
    endcase
  endfunction

endclass : mem_seq_item

`endif // MEM_SEQ_ITEM_SV
