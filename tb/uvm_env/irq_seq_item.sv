// =============================================================================
// irq_seq_item.sv
//   Sequence item for driving / monitoring PicoRV32 interrupt lines (irq/eoi).
// =============================================================================
`ifndef IRQ_SEQ_ITEM_SV
`define IRQ_SEQ_ITEM_SV

class irq_seq_item extends uvm_sequence_item;

  rand bit [31:0]   irq_mask;       // interrupt bitmask to assert
  rand int unsigned delay_cycles;   // idle cycles before asserting irq
  rand int unsigned hold_cycles;    // cycles to hold irq high (if not waiting for eoi)
  rand bit          wait_for_eoi;   // 1 = hold until eoi != 0 (bounded by hold_cycles)

  logic [31:0]      eoi_seen;       // populated by monitor / driver response
  time              sample_time;

`ifndef VERILATOR
  constraint c_default {
    irq_mask     != 32'h0;
    delay_cycles inside {[1:50]};
    hold_cycles  inside {[1:20]};
    wait_for_eoi == 1'b0;
  }
`else
  function void post_randomize();
    if (irq_mask == 32'h0) irq_mask = 32'h1;
    delay_cycles = $urandom_range(50, 1);
    hold_cycles  = $urandom_range(20, 1);
    wait_for_eoi = 1'b0;
  endfunction
`endif

  `uvm_object_utils(irq_seq_item)

  function new(string name = "irq_seq_item");
    super.new(name);
  endfunction

  virtual function void do_copy(uvm_object rhs);
    irq_seq_item rhs_;
    if (!$cast(rhs_, rhs)) `uvm_fatal("IRQ_ITEM", "do_copy: type mismatch")
    super.do_copy(rhs);
    irq_mask     = rhs_.irq_mask;
    delay_cycles = rhs_.delay_cycles;
    hold_cycles  = rhs_.hold_cycles;
    wait_for_eoi = rhs_.wait_for_eoi;
    eoi_seen     = rhs_.eoi_seen;
    sample_time  = rhs_.sample_time;
  endfunction

  virtual function string convert2string();
    return $sformatf("irq_mask=0x%08h delay=%0d hold=%0d wait_eoi=%0b eoi_seen=0x%08h",
                     irq_mask, delay_cycles, hold_cycles, wait_for_eoi, eoi_seen);
  endfunction

endclass : irq_seq_item

`endif // IRQ_SEQ_ITEM_SV
