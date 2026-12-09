// =============================================================================
// mem_model.sv
//   Sparse memory shared by the memory driver (frontdoor, DUT accesses), the
//   test/hex loader (backdoor) and the scoreboard.
//
//   Storage: logic [31:0] mem [logic [31:0]]
//     key   = word-aligned byte address ({addr[31:2], 2'b00})
//     value = 32-bit little-endian word
//   Unwritten locations read as `default_word` (0 - matches Spike's zeroed RAM).
// =============================================================================
`ifndef MEM_MODEL_SV
`define MEM_MODEL_SV

class mem_model extends uvm_object;

  `uvm_object_utils(mem_model)

  logic [31:0] mem [logic [31:0]];
  logic [31:0] default_word = 32'h0000_0000;

  function new(string name = "mem_model");
    super.new(name);
  endfunction

  static function logic [31:0] align(logic [31:0] addr);
    return {addr[31:2], 2'b00};
  endfunction

  function bit exists(logic [31:0] addr);
    return mem.exists(align(addr));
  endfunction

  function logic [31:0] read_word(logic [31:0] addr);
    logic [31:0] a;
    a = align(addr);
    return mem.exists(a) ? mem[a] : default_word;
  endfunction

  // Byte-lane write; lanes with strb[b]==0 keep their previous contents.
  function void write_word(logic [31:0] addr, logic [31:0] data, logic [3:0] strb = 4'hF);
    logic [31:0] a, cur;
    a   = align(addr);
    cur = read_word(a);
    for (int b = 0; b < 4; b++)
      if (strb[b]) cur[8*b +: 8] = data[8*b +: 8];
    mem[a] = cur;
  endfunction

  function logic [7:0] read_byte(logic [31:0] addr);
    logic [31:0] w;
    w = read_word(addr);
    return w[8*addr[1:0] +: 8];
  endfunction

  function void write_byte(logic [31:0] addr, logic [7:0] data);
    write_word(addr, {4{data}}, 4'b0001 << addr[1:0]);
  endfunction

  function void clear();
    mem.delete();
  endfunction

  function int unsigned num_words();
    return mem.num();
  endfunction

  // ---------------------------------------------------------------------------
  // Hex file loader (stream-based via $fgetc for 100% simulator portability)
  //   Parses standard Verilog $readmemh / objcopy -O verilog format identical
  //   to spike_wrapper.cc::load_hex():
  //     @80000000            <- BYTE address
  //     97 11 00 00 93 81    <- 2, 4, or 8 hex digits (little-endian)
  //   Supports //, #, and /* ... */ comments and underscores in tokens.
  // ---------------------------------------------------------------------------
  function bit load_hex(string path, bit [31:0] default_base_addr = 32'h8000_0000);
    int          fd, c, nib, n_digits;
    bit          is_addr;
    bit [31:0]   addr, lo, hi, val;
    int unsigned nbytes;

    fd = $fopen(path, "r");
    if (fd == 0) begin
      `uvm_error("MEM_HEX", $sformatf("Cannot open hex file '%s'", path))
      return 0;
    end

    addr   = default_base_addr;
    lo     = 32'hFFFF_FFFF;
    hi     = 32'h0000_0000;
    nbytes = 0;

    c = $fgetc(fd);
    while (c != -1) begin
      // 1. Skip whitespace and control chars (spaces, tabs, \r, \n)
      if (c <= 32) begin
        c = $fgetc(fd);
        continue;
      end

      // 2. Skip '#' single-line comments
      if (c == "#") begin
        while (c != -1 && c != "\n") c = $fgetc(fd);
        continue;
      end

      // 3. Skip '//' and '/* ... */' comments
      if (c == "/") begin
        c = $fgetc(fd);
        if (c == "/") begin
          while (c != -1 && c != "\n") c = $fgetc(fd);
          continue;
        end else if (c == "*") begin
          int prev = 0;
          c = $fgetc(fd);
          while (c != -1 && !(prev == "*" && c == "/")) begin
            prev = c;
            c = $fgetc(fd);
          end
          c = $fgetc(fd);
          continue;
        end
      end

      // 4. Parse '@<hex_addr>' or '<hex_data>' token
      is_addr = (c == "@");
      if (is_addr) c = $fgetc(fd);

      val      = 0;
      n_digits = 0;
      while (c != -1) begin
        if (c == "_") begin
          c = $fgetc(fd);
          continue;
        end
        nib = hex_nib(c);
        if (nib < 0) break;
        val = (val << 4) | nib[3:0];
        n_digits++;
        c = $fgetc(fd);
      end

      if (n_digits == 0) begin
        `uvm_error("MEM_HEX", $sformatf("Unexpected character '%c' (0x%02x) in '%s'", c, c, path))
        $fclose(fd);
        return 0;
      end

      if (is_addr) begin
        addr = val;
      end else begin
        for (int b = 0; b < n_digits / 2; b++) begin
          write_byte(addr + b, val[8*b +: 8]);
        end
        if (addr < lo) lo = addr;
        if (addr + (n_digits / 2) - 1 > hi) hi = addr + (n_digits / 2) - 1;
        addr   += n_digits / 2;
        nbytes += n_digits / 2;
      end
    end

    $fclose(fd);

    if (nbytes == 0)
      `uvm_warning("MEM_HEX", $sformatf("Hex file '%s' contained no data", path))
    else
      `uvm_info("MEM_HEX", $sformatf("Loaded %0d bytes (%0d words) from '%s' [0x%08h .. 0x%08h]",
                                     nbytes, num_words(), path, lo, hi), UVM_LOW)
    return 1;
  endfunction

  protected static function int hex_nib(int ch);
    if (ch >= "0" && ch <= "9") return ch - "0";
    if (ch >= "a" && ch <= "f") return ch - "a" + 10;
    if (ch >= "A" && ch <= "F") return ch - "A" + 10;
    return -1;
  endfunction

endclass : mem_model

`endif // MEM_MODEL_SV
