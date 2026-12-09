// =============================================================================
// irq_sequences.sv
//   UVM sequences for PicoRV32 external interrupt injection.
// =============================================================================
`ifndef IRQ_SEQUENCES_SV
`define IRQ_SEQUENCES_SV

class irq_pulse_seq extends uvm_sequence #(irq_seq_item);

  `uvm_object_utils(irq_pulse_seq)

  bit [31:0]   irq_mask     = 32'h0000_0008;
  int unsigned delay_cycles = 25;
  int unsigned hold_cycles  = 16;
  bit          wait_for_eoi = 1'b1;

  function new(string name = "irq_pulse_seq");
    super.new(name);
  endfunction

  virtual task body();
    irq_seq_item item = irq_seq_item::type_id::create("irq_pulse");
    start_item(item);
    item.irq_mask     = irq_mask;
    item.delay_cycles = delay_cycles;
    item.hold_cycles  = hold_cycles;
    item.wait_for_eoi = wait_for_eoi;
    finish_item(item);
  endtask

endclass : irq_pulse_seq

class irq_storm_seq extends uvm_sequence #(irq_seq_item);

  `uvm_object_utils(irq_storm_seq)

  int unsigned num_pulses = 4;

  function new(string name = "irq_storm_seq");
    super.new(name);
  endfunction

  virtual task body();
    for (int unsigned i = 0; i < num_pulses; i++) begin
      irq_seq_item item = irq_seq_item::type_id::create($sformatf("irq_burst_%0d", i));
      start_item(item);
      item.irq_mask     = (32'h1 << (4 + (i % 4)));
      item.delay_cycles = 12 + (i * 5);
      item.hold_cycles  = 12;
      item.wait_for_eoi = 1'b1;
      finish_item(item);
    end
  endtask

endclass : irq_storm_seq

`endif // IRQ_SEQUENCES_SV
