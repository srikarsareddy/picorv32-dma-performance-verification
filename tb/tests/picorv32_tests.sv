// =============================================================================
// picorv32_tests.sv
//   Directed and constrained-random UVM test suite for PicoRV32 (RV32IMC):
//
//     1. hazard_csr_test      : Runs sim/hazard_csr_test.hex (or +HEX_FILE)
//                               with aggressive memory wait-state stress to
//                               verify RAW pipeline hazards, sub-word loads &
//                               stores, and CSR counter accesses.
//     2. misaligned_trap_test : Verifies misaligned memory access exception
//                               handling in lockstep with Spike.
//     3. rand_prog_test       : On-the-fly SV constrained-random RV32IMC
//                               instruction generator that biases back-to-back
//                               RAW hazards, RV32M mul/div, RV32C compressed
//                               ops, CSR counter reads, and aligned loads/stores,
//                               loads both the UVM mem_model and Spike, and
//                               verifies lockstep execution + coverage closure.
// =============================================================================
`ifndef PICORV32_TESTS_SV
`define PICORV32_TESTS_SV

// -----------------------------------------------------------------------------
// 1. Directed RAW Hazard, Sub-word Memory & CSR Counter Test
// -----------------------------------------------------------------------------
class hazard_csr_test extends base_test;

  `uvm_component_utils(hazard_csr_test)

  function new(string name = "hazard_csr_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    if (!$test$plusargs("HEX_FILE"))
      uvm_config_db#(string)::set(this, "*", "default_hex", "hazard_csr_test.hex");
    super.build_phase(phase);
  endfunction

  virtual function void configure_mem(mem_agent_cfg mcfg);
    super.configure_mem(mcfg);
    // Stress instruction fetch vs data access overlap with 0..5 random wait states
    mcfg.ifetch_min_delay = 0;
    mcfg.ifetch_max_delay = 5;
    mcfg.data_min_delay   = 0;
    mcfg.data_max_delay   = 5;
  endfunction

endclass : hazard_csr_test

// -----------------------------------------------------------------------------
// 2. Directed Misaligned Load/Store & Illegal-Instruction Exception Test
// -----------------------------------------------------------------------------
class misaligned_trap_test extends base_test;

  `uvm_component_utils(misaligned_trap_test)

  function new(string name = "misaligned_trap_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    if (!$test$plusargs("HEX_FILE"))
      uvm_config_db#(string)::set(this, "*", "default_hex", "misaligned_trap_test.hex");
    super.build_phase(phase);
  endfunction

  virtual function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (env.m_scoreboard.n_traps == 0)
      `uvm_error("TRAP_TEST", "Expected misaligned memory trap was not observed!")
  endfunction

endclass : misaligned_trap_test

// -----------------------------------------------------------------------------
// 3. Self-Contained Constrained-Random RV32IMC Instruction Stream Generator Test
//    Generates a random program image with heavily biased RAW hazards, loads/
//    stores, RV32M mul/div, RV32C compressed instructions, and CSR reads, writes
//    it to an auto-generated .hex file, and runs full Spike lockstep co-sim.
// -----------------------------------------------------------------------------
class rand_instr_gen extends uvm_object;

  `uvm_object_utils(rand_instr_gen)

  typedef enum bit [3:0] {
    GEN_ALU_IMM    = 4'd0,
    GEN_ALU_REG    = 4'd1,
    GEN_MULDIV     = 4'd2,
    GEN_MEM_ST     = 4'd3,
    GEN_MEM_LD     = 4'd4,
    GEN_RVC_ALU    = 4'd5,
    GEN_CSR_CNT    = 4'd6,
    GEN_BRANCH_FWD = 4'd7,
    GEN_UPPER      = 4'd8,
    GEN_RVC_EXT    = 4'd9
  } gen_kind_e;

`ifdef VERILATOR
  gen_kind_e       kind;
`else
  rand gen_kind_e  kind;
`endif
  rand bit [ 4:0]  rd;
  rand bit [ 4:0]  rs1;
  rand bit [ 4:0]  rs2;
  rand bit [ 2:0]  funct3;
  rand bit         alt_funct7;
  rand bit [11:0]  imm12;
  rand bit [ 1:0]  mem_size;    // 0=byte, 1=half, 2=word
  rand bit         mem_unsigned;
  rand bit [ 5:0]  mem_word_off;
  rand bit         force_raw_d1;
  rand bit         force_raw_d2;
  rand bit         force_waw_d1;
  rand bit         use_corner_imm;

  // x10 (a0) = 0x8000_2000 data base; x2 (sp) = 0x8000_2200 stack base
  localparam bit [4:0] DATA_BASE_REG = 5'd10;
  localparam bit [4:0] STACK_PTR_REG = 5'd2;

  bit [4:0] prev_rd_1 = 5'd1;
  bit [4:0] prev_rd_2 = 5'd3;

`ifndef VERILATOR
  constraint c_dist {
    kind dist {
      GEN_ALU_IMM    := 20,
      GEN_ALU_REG    := 20,
      GEN_MULDIV     := 14,
      GEN_MEM_ST     := 10,
      GEN_MEM_LD     := 12,
      GEN_RVC_ALU    := 8,
      GEN_RVC_EXT    := 4,
      GEN_BRANCH_FWD := 6,
      GEN_UPPER      := 4,
      GEN_CSR_CNT    := 2
    };
    rd  != DATA_BASE_REG;
    rd  != STACK_PTR_REG;
    rd  inside {[5'd0 : 5'd31]};
    rs1 inside {[5'd0 : 5'd31]};
    rs2 inside {[5'd0 : 5'd31]};
    mem_size inside {2'd0, 2'd1, 2'd2};

    force_raw_d1   dist {1'b1 := 45, 1'b0 := 55};
    force_raw_d2   dist {1'b1 := 30, 1'b0 := 70};
    force_waw_d1   dist {1'b1 := 15, 1'b0 := 85};
    use_corner_imm dist {1'b1 := 25, 1'b0 := 75};
    if (force_raw_d1 && prev_rd_1 != 5'd0) rs1 == prev_rd_1;
    if (force_raw_d2 && prev_rd_2 != 5'd0) rs2 == prev_rd_2;
    if (force_waw_d1 && prev_rd_1 != 5'd0 && prev_rd_1 != DATA_BASE_REG && prev_rd_1 != STACK_PTR_REG)
      rd == prev_rd_1;
  }
`else
  function void post_randomize();
    int unsigned w = $urandom_range(99, 0);
    if      (w < 20) kind = GEN_ALU_IMM;
    else if (w < 40) kind = GEN_ALU_REG;
    else if (w < 54) kind = GEN_MULDIV;
    else if (w < 64) kind = GEN_MEM_ST;
    else if (w < 76) kind = GEN_MEM_LD;
    else if (w < 84) kind = GEN_RVC_ALU;
    else if (w < 88) kind = GEN_RVC_EXT;
    else if (w < 94) kind = GEN_BRANCH_FWD;
    else if (w < 98) kind = GEN_UPPER;
    else             kind = GEN_CSR_CNT;

    if (rd == DATA_BASE_REG || rd == STACK_PTR_REG)
      rd = 5'd11;
    if (mem_size == 2'd3)
      mem_size = 2'd2;

    force_raw_d1   = ($urandom_range(99, 0) < 45);
    force_raw_d2   = ($urandom_range(99, 0) < 30);
    force_waw_d1   = ($urandom_range(99, 0) < 15);
    use_corner_imm = ($urandom_range(99, 0) < 25);
    if (force_raw_d1 && prev_rd_1 != 5'd0) rs1 = prev_rd_1;
    if (force_raw_d2 && prev_rd_2 != 5'd0) rs2 = prev_rd_2;
    if (force_waw_d1 && prev_rd_1 != 5'd0 && prev_rd_1 != DATA_BASE_REG && prev_rd_1 != STACK_PTR_REG)
      rd = prev_rd_1;
    if (use_corner_imm) begin
      int unsigned ci = $urandom_range(5, 0);
      case (ci)
        0: imm12 = 12'h000;
        1: imm12 = 12'h001;
        2: imm12 = 12'hFFF;
        3: imm12 = 12'h7FF;
        4: imm12 = 12'h800;
        default: imm12 = 12'd20;
      endcase
    end
  endfunction
`endif

  function new(string name = "rand_instr_gen");
    super.new(name);
  endfunction

  // Returns a 32-bit or 16-bit instruction and its byte length (2 or 4)
  function void encode(output bit [31:0] insn, output int unsigned len);
    bit [11:0] byte_off;
    len = 4;

    case (kind)
      GEN_ALU_IMM: begin
        if (funct3 == 3'b001)
          insn = {7'b0000000, imm12[4:0], rs1, funct3, rd, 7'h13};
        else if (funct3 == 3'b101)
          insn = {alt_funct7 ? 7'b0100000 : 7'b0000000, imm12[4:0], rs1, funct3, rd, 7'h13};
        else
          insn = {imm12, rs1, funct3, rd, 7'h13};
      end

      GEN_ALU_REG: begin
        bit [6:0] f7 = (alt_funct7 && (funct3 inside {3'b000, 3'b101})) ? 7'b0100000 : 7'b0000000;
        insn = {f7, rs2, rs1, funct3, rd, 7'h33};
      end

      GEN_MULDIV: begin
        insn = {7'b0000001, rs2, rs1, funct3, rd, 7'h33};
      end

      GEN_MEM_ST: begin
        // Naturally aligned offset off DATA_BASE_REG (x10 = 0x8000_2000)
        byte_off = (mem_size == 2'd2) ? {4'b0, mem_word_off, 2'b00} :
                   (mem_size == 2'd1) ? {4'b0, mem_word_off, imm12[1], 1'b0} :
                                        {4'b0, mem_word_off, imm12[1:0]};
        insn = {byte_off[11:5], rs2, DATA_BASE_REG, {1'b0, mem_size}, byte_off[4:0], 7'h23};
      end

      GEN_MEM_LD: begin
        bit [2:0] lf3;
        byte_off = (mem_size == 2'd2) ? {4'b0, mem_word_off, 2'b00} :
                   (mem_size == 2'd1) ? {4'b0, mem_word_off, imm12[1], 1'b0} :
                                        {4'b0, mem_word_off, imm12[1:0]};
        lf3  = (mem_size == 2'd2) ? 3'b010 :
               (mem_size == 2'd1) ? {mem_unsigned, 2'b01} : {mem_unsigned, 2'b00};
        if (rd == 5'd0) rd = 5'd5;
        insn = {byte_off, DATA_BASE_REG, lf3, rd, 7'h03};
      end

      GEN_RVC_ALU: begin
        // Fixed RVC encodings on x8..x15 excluding x10 (data base): c.sub/c.xor/c.or/c.and
        bit [4:0] crd  = (rd  inside {[5'd8:5'd9], [5'd11:5'd15]}) ? rd  : 5'd8;
        bit [4:0] crs2 = (rs2 inside {[5'd8:5'd9], [5'd11:5'd15]}) ? rs2 : 5'd9;
        len  = 2;
        insn = {16'h0, 6'b100011, crd[2:0], funct3[1:0], crs2[2:0], 2'b01};
        rd   = crd;
      end

      GEN_RVC_EXT: begin
        bit [4:0] rsafe = (rd != 5'd0 && rd != DATA_BASE_REG && rd != STACK_PTR_REG) ? rd : 5'd11;
        bit [4:0] rs2s  = (rs2 != 5'd0) ? rs2 : 5'd5;
        bit [4:0] crd   = (rd  inside {[5'd8:5'd9], [5'd11:5'd15]}) ? rd  : 5'd12;
        len = 2;
        case (funct3[2:0])
          3'd0: insn = {16'h0, 3'b010, imm12[5], rsafe, imm12[4:0], 2'b01};                 // c.li
          3'd1: insn = {16'h0, 3'b000, imm12[5], rsafe, imm12[4:0], 2'b01};                 // c.addi
          3'd2: insn = {16'h0, 3'b000, 1'b0, rsafe, imm12[4:0], 2'b10};                     // c.slli
          3'd3: insn = {16'h0, 3'b100, 1'b0, 2'b00, crd[2:0], imm12[4:0], 2'b01};           // c.srli
          3'd4: insn = {16'h0, 3'b100, 1'b0, 2'b01, crd[2:0], imm12[4:0], 2'b01};           // c.srai
          3'd5: insn = {16'h0, 3'b100, imm12[5], 2'b10, crd[2:0], imm12[4:0], 2'b01};       // c.andi
          3'd6: insn = {16'h0, 4'b1001, rsafe, rs2s, 2'b10};                                // c.add
          default: insn = {16'h0, 4'b1000, rsafe, rs2s, 2'b10};                             // c.mv
        endcase
        rd = (funct3[2:0] inside {3'd3,3'd4,3'd5}) ? crd : rsafe;
      end

      GEN_BRANCH_FWD: begin
        // Forward branch +8 bytes over a 4-byte placeholder instruction inserted by generator
        bit [2:0] bf3 = (funct3 inside {3'd2,3'd3}) ? 3'd0 : funct3;
        bit [12:0] boff = 13'd8;
        insn = {boff[12], boff[10:5], rs2, rs1, bf3, boff[4:1], boff[11], 7'h63};
        rd   = 5'd0;
      end

      GEN_UPPER: begin
        if (rd == 5'd0 || rd == DATA_BASE_REG || rd == STACK_PTR_REG) rd = 5'd12;
        insn = {imm12, funct3, 5'h05, rd, alt_funct7 ? 7'h17 : 7'h37};
      end

      GEN_CSR_CNT: begin
        bit [11:0] csr = (funct3[1:0] == 2'd0) ? 12'hC00 :
                         (funct3[1:0] == 2'd1) ? 12'hC02 :
                         (funct3[1:0] == 2'd2) ? 12'hC01 : 12'hC82;
        if (rd == 5'd0 || rd == DATA_BASE_REG || rd == STACK_PTR_REG) rd = 5'd6;
        insn = {csr, 5'd0, 3'b010, rd, 7'h73};
      end
    endcase

    prev_rd_2 = prev_rd_1;
    prev_rd_1 = (kind inside {GEN_MEM_ST, GEN_BRANCH_FWD}) ? 5'd0 : rd;
  endfunction

endclass : rand_instr_gen

class rand_prog_test extends base_test;

  `uvm_component_utils(rand_prog_test)

  int unsigned num_rand_insns = 250;
  string       gen_hex_path   = "rand_prog_gen.hex";

  function new(string name = "rand_prog_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void build_phase(uvm_phase phase);
    void'($value$plusargs("NUM_RAND_INSNS=%d", num_rand_insns));
    void'($value$plusargs("GEN_HEX=%s", gen_hex_path));
    generate_random_hex(gen_hex_path, num_rand_insns);
    uvm_config_db#(string)::set(this, "*", "default_hex", gen_hex_path);
    super.build_phase(phase);
  endfunction

  protected function void generate_random_hex(string path, int unsigned n_insns);
    int            fd;
    rand_instr_gen gen;
    bit [7:0]      bytes [$];
    bit [31:0]     insn;
    int unsigned   len;

    // Prologue: x10=0x8000_2000 (data), x2=0x8000_2200 (sp), plus corner operands
    push_word(bytes, 32'h8000_2537); // lui  x10, 0x80002
    push_word(bytes, 32'h8000_2137); // lui  x2,  0x80002
    push_word(bytes, 32'h2001_0113); // addi x2,  x2, 0x200
    push_word(bytes, 32'h0000_0093); // addi x1,  x0, 0
    push_word(bytes, 32'h7fff_f1b7); // lui  x3,  0x7ffff
    push_word(bytes, 32'hfff1_8193); // addi x3,  x3, -1  (-> 0x7fffefff; use 0x80000 -1 below)
    push_word(bytes, 32'h8000_01b7); // lui  x3,  0x80000
    push_word(bytes, 32'hfff1_8193); // addi x3,  x3, -1  (x3 = 0x7fffffff)
    push_word(bytes, 32'h8000_0237); // lui  x4,  0x80000 (x4 = 0x80000000)
    push_word(bytes, 32'hfff0_0293); // addi x5,  x0, -1  (x5 = 0xffffffff)
    push_word(bytes, 32'h0010_0313); // addi x6,  x0, 1   (x6 = 1)

    gen = rand_instr_gen::type_id::create("gen");
    for (int unsigned i = 0; i < n_insns; i++) begin
      if (!gen.randomize())
        `uvm_fatal("RAND_GEN", "Failed to randomize instruction")
      gen.encode(insn, len);
      if (len == 2) push_half(bytes, insn[15:0]);
      else          push_word(bytes, insn);
      if (gen.kind == rand_instr_gen::GEN_BRANCH_FWD) begin
        // Guaranteed 4-byte skipped slot so forward branch +8 never misaligns PC
        push_word(bytes, 32'h0013_0313); // addi x6, x6, 1
      end
    end

    // Epilogue: c.ebreak + ebreak padding
    push_half(bytes, 16'h9002);
    push_word(bytes, 32'h0010_0073);

    fd = $fopen(path, "w");
    if (fd == 0)
      `uvm_fatal("RAND_GEN", $sformatf("Cannot open '%s' for writing", path))

    $fdisplay(fd, "// Auto-generated constrained-random RV32IMC test (%0d insns)", n_insns);
    $fdisplay(fd, "@80000000");
    for (int i = 0; i < bytes.size(); i++) begin
      $fwrite(fd, "%02x%s", bytes[i], ((i % 16 == 15) || (i == bytes.size() - 1)) ? "\n" : " ");
    end
    $fclose(fd);
    `uvm_info("RAND_GEN", $sformatf("Generated %0d random RV32IMC instructions (%0d bytes) -> %s",
                                    n_insns, bytes.size(), path), UVM_LOW)
  endfunction

  protected static function void push_half(ref bit [7:0] q[$], input bit [15:0] h);
    q.push_back(h[ 7:0]);
    q.push_back(h[15:8]);
  endfunction

  protected static function void push_word(ref bit [7:0] q[$], input bit [31:0] w);
    q.push_back(w[ 7: 0]);
    q.push_back(w[15: 8]);
    q.push_back(w[23:16]);
    q.push_back(w[31:24]);
  endfunction

endclass : rand_prog_test

// =============================================================================
// 4..18. Directed ISA, Memory Stress, Trap, Mid-Reset, and Interrupt Tests
// =============================================================================
`define PICORV32_DIRECTED_TEST(TNAME, HEXPATH)                               \
class TNAME extends base_test;                                               \
  `uvm_component_utils(TNAME)                                                \
  function new(string name = `"TNAME`", uvm_component parent = null);        \
    super.new(name, parent);                                                 \
  endfunction                                                                \
  virtual function void build_phase(uvm_phase phase);                        \
    uvm_config_db#(string)::set(this, "*", "default_hex", HEXPATH);          \
    super.build_phase(phase);                                                \
  endfunction                                                                \
endclass

`PICORV32_DIRECTED_TEST(rv32i_alu_branches_test,  "directed_hex/rv32i_alu_branches.hex")
`PICORV32_DIRECTED_TEST(rv32i_jumps_upper_test,   "directed_hex/rv32i_jumps_upper.hex")
`PICORV32_DIRECTED_TEST(rv32im_corner_test,       "directed_hex/rv32im_corners.hex")
`PICORV32_DIRECTED_TEST(rv32c_compressed_test,    "directed_hex/rv32c_compressed.hex")
`PICORV32_DIRECTED_TEST(mem_edge_stress_test,     "directed_hex/mem_edge_stress.hex")
`PICORV32_DIRECTED_TEST(misaligned_half_trap_test,"directed_hex/misaligned_half_trap.hex")
`PICORV32_DIRECTED_TEST(illegal_insn_trap_test,   "directed_hex/illegal_insn_trap.hex")
`PICORV32_DIRECTED_TEST(csr_counter_test,         "directed_hex/csr_counters.hex")
`PICORV32_DIRECTED_TEST(misaligned_store_trap_test,"directed_hex/misaligned_store_trap.hex")
`PICORV32_DIRECTED_TEST(ecall_trap_test,          "directed_hex/ecall_trap.hex")

class mem_zero_wait_test extends base_test;
  `uvm_component_utils(mem_zero_wait_test)
  function new(string name = "mem_zero_wait_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/mem_edge_stress.hex");
    super.build_phase(phase);
  endfunction
  virtual function void configure_mem(mem_agent_cfg cfg);
    cfg.ifetch_min_delay     = 0;
    cfg.ifetch_max_delay     = 0;
    cfg.data_min_delay       = 0;
    cfg.data_max_delay       = 0;
    cfg.randomize_idle_rdata = 1'b0;
  endfunction
endclass

class mem_long_stall_test extends base_test;
  `uvm_component_utils(mem_long_stall_test)
  function new(string name = "mem_long_stall_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/mem_edge_stress.hex");
    max_cycles = 300_000;
    super.build_phase(phase);
  endfunction
  virtual function void configure_mem(mem_agent_cfg cfg);
    cfg.ifetch_min_delay     = 8;
    cfg.ifetch_max_delay     = 14;
    cfg.data_min_delay       = 8;
    cfg.data_max_delay       = 14;
    cfg.randomize_idle_rdata = 1'b1;
  endfunction
endclass

class mem_backpressure_test extends base_test;
  `uvm_component_utils(mem_backpressure_test)
  function new(string name = "mem_backpressure_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/rv32im_corners.hex");
    max_cycles = 300_000;
    super.build_phase(phase);
  endfunction
  virtual function void configure_mem(mem_agent_cfg cfg);
    cfg.ifetch_min_delay     = 0;
    cfg.ifetch_max_delay     = 10;
    cfg.data_min_delay       = 0;
    cfg.data_max_delay       = 12;
    cfg.randomize_idle_rdata = 1'b1;
  endfunction
endclass

class reset_mid_exec_test extends base_test;
  `uvm_component_utils(reset_mid_exec_test)
  function new(string name = "reset_mid_exec_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/rv32im_corners.hex");
    super.build_phase(phase);
  endfunction
  virtual task run_phase(uvm_phase phase);
    phase.raise_objection(this, "reset_mid_exec_test");
    wait (env_cfg.rvfi_vif.resetn === 1'b1);
    fork
      begin
        // Wait for mid-test reset assertion triggered by tb_top at +MID_RESET_CYCLE
        @(negedge env_cfg.rvfi_vif.resetn);
        env.get_mem().clear();
        void'(env.get_mem().load_hex(env_cfg.hex_file));
        env.m_scoreboard.reinit_cosim();
        `uvm_info("MID_RESET", "Mid-execution reset observed - reloaded RAM and re-synced Spike", UVM_LOW)
        @(posedge env_cfg.rvfi_vif.resetn);
        @(env.m_rvfi_mon.halt_e);
      end
      begin
        repeat (max_cycles) @(posedge env_cfg.rvfi_vif.clk);
        `uvm_error("TEST_TIMEOUT", "reset_mid_exec_test timed out")
      end
    join_any
    disable fork;
    repeat (drain_cycles) @(posedge env_cfg.rvfi_vif.clk);
    phase.drop_objection(this, "reset_mid_exec_test complete");
  endtask
endclass

class irq_basic_test extends base_test;
  `uvm_component_utils(irq_basic_test)
  function new(string name = "irq_basic_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/irq_controller.hex");
    super.build_phase(phase);
    env_cfg.irq_mode = 1'b1;
  endfunction
  virtual task run_phase(uvm_phase phase);
    irq_storm_seq seq;
    fork
      begin
        wait (env_cfg.rvfi_vif.resetn === 1'b1);
        seq = irq_storm_seq::type_id::create("irq_storm");
        seq.num_pulses = 3;
        seq.start(env.m_irq_agent.sequencer);
      end
    join_none
    super.run_phase(phase);
  endtask
endclass

class irq_masked_test extends base_test;
  `uvm_component_utils(irq_masked_test)
  function new(string name = "irq_masked_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/irq_controller.hex");
    super.build_phase(phase);
    env_cfg.irq_mode = 1'b1;
  endfunction
  virtual task run_phase(uvm_phase phase);
    irq_pulse_seq s_masked, s_unmasked;
    fork
      begin
        wait (env_cfg.rvfi_vif.resetn === 1'b1);
        // Bit 8 is masked in irq_controller.hex (0xffffff00): pulse must NOT ack
        s_masked = irq_pulse_seq::type_id::create("s_masked");
        s_masked.irq_mask     = 32'h0000_0100;
        s_masked.delay_cycles = 10;
        s_masked.hold_cycles  = 8;
        s_masked.wait_for_eoi = 1'b0;
        s_masked.start(env.m_irq_agent.sequencer);
        // Bit 3 is unmasked: must trigger ISR and EOI
        s_unmasked = irq_pulse_seq::type_id::create("s_unmasked");
        s_unmasked.irq_mask     = 32'h0000_0008;
        s_unmasked.delay_cycles = 10;
        s_unmasked.hold_cycles  = 20;
        s_unmasked.wait_for_eoi = 1'b1;
        s_unmasked.start(env.m_irq_agent.sequencer);
      end
    join_none
    super.run_phase(phase);
  endtask
endclass

class irq_timer_test extends base_test;
  `uvm_component_utils(irq_timer_test)
  function new(string name = "irq_timer_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction
  virtual function void build_phase(uvm_phase phase);
    uvm_config_db#(string)::set(this, "*", "default_hex", "directed_hex/irq_timer.hex");
    super.build_phase(phase);
    env_cfg.irq_mode = 1'b1;
  endfunction
endclass

`endif // PICORV32_TESTS_SV
