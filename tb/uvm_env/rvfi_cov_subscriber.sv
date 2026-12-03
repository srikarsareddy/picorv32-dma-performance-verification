// =============================================================================
// rvfi_cov_subscriber.sv
//   Functional coverage collector subscribing to rvfi_monitor (retired insns)
//   and mem_monitor (bus transfers with wait states).
//
//   Implements:
//     * Native SystemVerilog covergroups (QuestaSim / Synopsys VCS).
//     * Deterministic exact bin-level tracker (`v1_baseline` = 338 bins)
//       for cross-simulator reproducibility & JSON export (+COV_JSON=<path>).
// =============================================================================
`ifndef RVFI_COV_SUBSCRIBER_SV
`define RVFI_COV_SUBSCRIBER_SV

`uvm_analysis_imp_decl(_mem_cov)
`uvm_analysis_imp_decl(_irq_cov)

typedef enum int {
  OP_LUI      = 0,
  OP_AUIPC    = 1,
  OP_JAL      = 2,
  OP_JALR     = 3,
  OP_BRANCH   = 4,
  OP_LOAD     = 5,
  OP_STORE    = 6,
  OP_ALU_IMM  = 7,
  OP_ALU_REG  = 8,
  OP_MUL      = 9,
  OP_DIV_REM  = 10,
  OP_CSR_CNT  = 11,
  OP_SYSTEM   = 12,
  OP_C_ALU    = 13,
  OP_C_MEM    = 14,
  OP_C_CTRL   = 15,
  OP_OTHER    = 16
} rv32_op_cat_e;

typedef enum bit [1:0] {
  RAW_NONE   = 2'b00,
  RAW_DIST_1 = 2'b01,   // rs matches rd of immediately preceding instruction (N-1)
  RAW_DIST_2 = 2'b10,   // rs matches rd of instruction N-2
  RAW_BOTH   = 2'b11    // rs1 and rs2 hit N-1 and/or N-2
} raw_hazard_e;

class rvfi_cov_subscriber extends uvm_subscriber #(rvfi_seq_item);

  `uvm_component_utils(rvfi_cov_subscriber)

  // Secondary analysis imps for memory bus transfers and interrupt events
  uvm_analysis_imp_mem_cov #(mem_seq_item, rvfi_cov_subscriber) mem_imp;
  uvm_analysis_imp_irq_cov #(irq_seq_item, rvfi_cov_subscriber) irq_imp;

  // Sampled per-retirement variables
  protected rvfi_seq_item  cur;
  protected mem_seq_item   cur_mem;
  protected rv32_op_cat_e  op_cat;
  protected raw_hazard_e   raw_haz;
  protected bit            raw_from_load;
  protected bit            raw_from_muldiv;

  // History of destination registers for RAW/WAW tracking
  protected logic [4:0]    prev_rd_1 = 5'd0;
  protected logic [4:0]    prev_rd_2 = 5'd0;
  protected logic [4:0]    prev_rd_3 = 5'd0;
  protected rv32_op_cat_e  prev_op_1 = OP_OTHER;

  // ---------------------------------------------------------------------------
  // Exact v1_baseline (338 bins) and v2_expanded (222 bins) trackers
  // ---------------------------------------------------------------------------
  protected int unsigned v1_hits [string];
  protected int unsigned v2_hits [string];

  function void init_v2_bins();
    string isa_list[81] = '{
      "lui","auipc","jal","jalr","beq","bne","blt","bge","bltu","bgeu",
      "lb","lh","lw","lbu","lhu","sb","sh","sw",
      "addi","slti","sltiu","xori","ori","andi","slli","srli","srai",
      "add","sub","sll","slt","sltu","xor","srl","sra","or","and","fence",
      "mul","mulh","mulhsu","mulhu","div","divu","rem","remu",
      "c.addi4spn","c.lw","c.sw","c.nop","c.addi","c.jal","c.li","c.addi16sp",
      "c.lui","c.srli","c.srai","c.andi","c.sub","c.xor","c.or","c.and",
      "c.j","c.beqz","c.bnez","c.slli","c.lwsp","c.jr","c.mv","c.jalr","c.add","c.swsp",
      "rdcycle","rdcycleh","rdtime","rdtimeh","rdinstret","rdinstreth",
      "ecall","ebreak","c.ebreak"
    };
    string cfam_list[5] = '{"alu_i","alu_r","mul","div","rvc_alu"};
    string cval_list[7] = '{"zero","one","neg_one","max_pos","min_neg","other_pos","other_neg"};
    string br_list[8]   = '{"beq","bne","blt","bge","bltu","bgeu","c.beqz","c.bnez"};
    string bro_list[4]  = '{"fwd_taken","fwd_not_taken","bwd_taken","bwd_not_taken"};
    string htyp_list[5] = '{"raw_d1","raw_d2","raw_d3","waw_d1","load_use_d1"};
    string hcon_list[5] = '{"alu_i","alu_r","branch","mem","rvc"};
    string mk2_list[3]  = '{"ifetch","dload","dstore"};
    string ws2_list[4]  = '{"ws_0","ws_1_2","ws_3_5","ws_6plus"};
    string ti_list[13]  = '{
      "trap_ebreak","trap_c_ebreak","trap_ecall","trap_illegal_insn",
      "trap_misaligned_load","trap_misaligned_store",
      "irq_entry","irq_eoi","irq_maskirq","irq_retirq","irq_waitirq","irq_timer","irq_getq_setq"
    };

    foreach (isa_list[i])  v2_hits[{"v2.isa.", isa_list[i]}] = 0;
    foreach (cfam_list[i])
      foreach (cval_list[j])
        v2_hits[{"v2.corners.", cfam_list[i], ".", cval_list[j]}] = 0;
    foreach (br_list[i])
      foreach (bro_list[j])
        v2_hits[{"v2.branch.", br_list[i], ".", bro_list[j]}] = 0;
    foreach (htyp_list[i])
      foreach (hcon_list[j])
        v2_hits[{"v2.hazard.", htyp_list[i], ".", hcon_list[j]}] = 0;

    foreach (mk2_list[i])
      foreach (ws2_list[j])
        v2_hits[{"v2.mem.bus.", mk2_list[i], ".", ws2_list[j]}] = 0;

    for (int off = 0; off < 4; off++) begin
      v2_hits[$sformatf("v2.mem.acc.lb.off%0d", off)]  = 0;
      v2_hits[$sformatf("v2.mem.acc.lbu.off%0d", off)] = 0;
      v2_hits[$sformatf("v2.mem.acc.sb.off%0d", off)]  = 0;
    end
    foreach (ti_list[i]) v2_hits[{"v2.trap_irq.", ti_list[i]}] = 0;
    v2_hits["v2.mem.acc.lh.off0"]  = 0; v2_hits["v2.mem.acc.lh.off2"]  = 0;
    v2_hits["v2.mem.acc.lhu.off0"] = 0; v2_hits["v2.mem.acc.lhu.off2"] = 0;
    v2_hits["v2.mem.acc.sh.off0"]  = 0; v2_hits["v2.mem.acc.sh.off2"]  = 0;
    v2_hits["v2.mem.acc.lw.off0"]  = 0; v2_hits["v2.mem.acc.sw.off0"]  = 0;
    v2_hits["v2.mem.acc.c.lw.off0"]   = 0; v2_hits["v2.mem.acc.c.sw.off0"]   = 0;
    v2_hits["v2.mem.acc.c.lwsp.off0"] = 0; v2_hits["v2.mem.acc.c.swsp.off0"] = 0;
  endfunction

  function void init_v1_bins();
    string op_names[14] = '{
      "rv32i_upper", "rv32i_jump", "rv32i_branch", "rv32i_load", "rv32i_store",
      "rv32i_alu_i", "rv32i_alu_r", "rv32m_mul", "rv32m_div", "rv32_csr_cnt",
      "rv32_system", "rv32c_alu", "rv32c_mem", "rv32c_ctrl"
    };
    string rd_names[6]   = '{"x0_zero", "ra_sp_gp", "temp_low", "rvc_regs", "args_saved", "temp_high"};
    string rs1_names[5]  = '{"x0_zero", "ra_sp_gp", "temp_low", "rvc_regs", "high_regs"};
    string rs2_names[4]  = '{"x0_zero", "low_regs", "rvc_regs", "high_regs"};
    string sign_names[4] = '{"zero", "all_ones", "pos", "neg"};
    string haz_names[4]  = '{"no_hazard", "dist_1", "dist_2", "multi_dep"};
    string wm_names[7]   = '{"sb_lane0", "sb_lane1", "sb_lane2", "sb_lane3", "sh_low", "sh_high", "sw_word"};
    string mk_names[3]   = '{"ifetch", "dload", "dstore"};
    string ws_names[3]   = '{"zero_wait", "short_ws", "long_ws"};

    foreach (op_names[i])   v1_hits[{"cg1.cp_op_cat.", op_names[i]}] = 0;
    v1_hits["cg1.cp_compressed.insn_32b"] = 0;
    v1_hits["cg1.cp_compressed.insn_16b"] = 0;
    foreach (rd_names[i])   v1_hits[{"cg1.cp_rd.", rd_names[i]}] = 0;
    foreach (rs1_names[i])  v1_hits[{"cg1.cp_rs1.", rs1_names[i]}] = 0;
    foreach (rs2_names[i])  v1_hits[{"cg1.cp_rs2.", rs2_names[i]}] = 0;
    foreach (sign_names[i]) v1_hits[{"cg1.cp_rs1_val_sign.", sign_names[i]}] = 0;
    foreach (sign_names[i]) v1_hits[{"cg1.cp_rd_val_sign.", sign_names[i]}] = 0;
    foreach (haz_names[i])  v1_hits[{"cg1.cp_raw_hazard.", haz_names[i]}] = 0;
    v1_hits["cg1.cp_load_use_hazard.no_load_use"]     = 0;
    v1_hits["cg1.cp_load_use_hazard.hit_load_use"]    = 0;
    v1_hits["cg1.cp_muldiv_use_hazard.no_muldiv_use"] = 0;
    v1_hits["cg1.cp_muldiv_use_hazard.hit_muldiv_use"]= 0;
    v1_hits["cg1.cp_trap.normal_retire"] = 0;
    v1_hits["cg1.cp_trap.trap_retire"]   = 0;

    foreach (op_names[i]) begin
      foreach (rd_names[j])   v1_hits[{"cg1.cx_opcode_x_rd.", op_names[i], "_x_", rd_names[j]}] = 0;
      foreach (rs1_names[j])  v1_hits[{"cg1.cx_opcode_x_rs1.", op_names[i], "_x_", rs1_names[j]}] = 0;
      foreach (sign_names[j]) v1_hits[{"cg1.cx_opcode_x_val_sign.", op_names[i], "_x_", sign_names[j]}] = 0;
      foreach (haz_names[j])  v1_hits[{"cg1.cx_opcode_x_raw_hazard.", op_names[i], "_x_", haz_names[j]}] = 0;
    end

    foreach (wm_names[i]) v1_hits[{"cg2.cp_wmask.", wm_names[i]}] = 0;
    v1_hits["cg2.cp_rmask.active_load"] = 0;

    foreach (mk_names[i]) v1_hits[{"cg3.cp_kind.", mk_names[i]}] = 0;
    foreach (ws_names[i]) v1_hits[{"cg3.cp_wait.", ws_names[i]}] = 0;
    foreach (mk_names[i])
      foreach (ws_names[j])
        v1_hits[{"cg3.cx_kind_x_wait.", mk_names[i], "_x_", ws_names[j]}] = 0;
  endfunction

`ifndef VERILATOR
  // ===========================================================================
  // Covergroup 1: Opcode, Operands, RAW Hazards, and Opcode-Operand Crosses
  // ===========================================================================
  covergroup cg_isa_opcode_operands;
    option.per_instance = 1;
    option.name         = "cg_isa_opcode_operands";

    cp_op_cat: coverpoint op_cat {
      bins rv32i_upper  = {OP_LUI, OP_AUIPC};
      bins rv32i_jump   = {OP_JAL, OP_JALR};
      bins rv32i_branch = {OP_BRANCH};
      bins rv32i_load   = {OP_LOAD};
      bins rv32i_store  = {OP_STORE};
      bins rv32i_alu_i  = {OP_ALU_IMM};
      bins rv32i_alu_r  = {OP_ALU_REG};
      bins rv32m_mul    = {OP_MUL};
      bins rv32m_div    = {OP_DIV_REM};
      bins rv32_csr_cnt = {OP_CSR_CNT};
      bins rv32_system  = {OP_SYSTEM};
      bins rv32c_alu    = {OP_C_ALU};
      bins rv32c_mem    = {OP_C_MEM};
      bins rv32c_ctrl   = {OP_C_CTRL};
    }

    cp_compressed: coverpoint cur.is_compressed() {
      bins insn_32b = {1'b0};
      bins insn_16b = {1'b1};
    }

    cp_rd: coverpoint cur.rd_addr {
      bins x0_zero    = {5'd0};
      bins ra_sp_gp   = {[5'd1  : 5'd4]};
      bins temp_low   = {[5'd5  : 5'd7]};
      bins rvc_regs   = {[5'd8  : 5'd15]};
      bins args_saved = {[5'd16 : 5'd27]};
      bins temp_high  = {[5'd28 : 5'd31]};
    }

    cp_rs1: coverpoint cur.rs1_addr {
      bins x0_zero    = {5'd0};
      bins ra_sp_gp   = {[5'd1  : 5'd4]};
      bins temp_low   = {[5'd5  : 5'd7]};
      bins rvc_regs   = {[5'd8  : 5'd15]};
      bins high_regs  = {[5'd16 : 5'd31]};
    }

    cp_rs2: coverpoint cur.rs2_addr {
      bins x0_zero    = {5'd0};
      bins low_regs   = {[5'd1  : 5'd7]};
      bins rvc_regs   = {[5'd8  : 5'd15]};
      bins high_regs  = {[5'd16 : 5'd31]};
    }

    cp_rs1_val_sign: coverpoint cur.rs1_rdata {
      bins zero     = {32'h0000_0000};
      bins all_ones = {32'hFFFF_FFFF};
      bins pos      = {[32'h0000_0001 : 32'h7FFF_FFFF]};
      bins neg      = {[32'h8000_0000 : 32'hFFFE_FFFF]};
    }

    cp_rd_val_sign: coverpoint cur.rd_wdata iff (cur.rd_addr != 5'd0) {
      bins zero     = {32'h0000_0000};
      bins all_ones = {32'hFFFF_FFFF};
      bins pos      = {[32'h0000_0001 : 32'h7FFF_FFFF]};
      bins neg      = {[32'h8000_0000 : 32'hFFFE_FFFF]};
    }

    cp_raw_hazard: coverpoint raw_haz {
      bins no_hazard = {RAW_NONE};
      bins dist_1    = {RAW_DIST_1};
      bins dist_2    = {RAW_DIST_2};
      bins multi_dep = {RAW_BOTH};
    }

    cp_load_use_hazard: coverpoint raw_from_load {
      bins no_load_use  = {1'b0};
      bins hit_load_use = {1'b1};
    }

    cp_muldiv_use_hazard: coverpoint raw_from_muldiv {
      bins no_muldiv_use  = {1'b0};
      bins hit_muldiv_use = {1'b1};
    }

    cp_trap: coverpoint cur.trap {
      bins normal_retire = {1'b0};
      bins trap_retire   = {1'b1};
    }

    cx_opcode_x_rd:         cross cp_op_cat, cp_rd;
    cx_opcode_x_rs1:        cross cp_op_cat, cp_rs1;
    cx_opcode_x_val_sign:   cross cp_op_cat, cp_rs1_val_sign;
    cx_opcode_x_raw_hazard: cross cp_op_cat, cp_raw_hazard;
  endgroup

  covergroup cg_mem_access;
    option.per_instance = 1;
    option.name         = "cg_mem_access";

    cp_wmask: coverpoint cur.mem_wmask iff (cur.mem_wmask != 4'b0000) {
      bins sb_lane0 = {4'b0001};
      bins sb_lane1 = {4'b0010};
      bins sb_lane2 = {4'b0100};
      bins sb_lane3 = {4'b1000};
      bins sh_low   = {4'b0011};
      bins sh_high  = {4'b1100};
      bins sw_word  = {4'b1111};
    }

    cp_rmask: coverpoint cur.mem_rmask iff (cur.mem_rmask != 4'b0000) {
      bins active_load = {[4'b0001 : 4'b1111]};
    }
  endgroup

  covergroup cg_bus_backpressure;
    option.per_instance = 1;
    option.name         = "cg_bus_backpressure";

    cp_kind: coverpoint cur_mem.kind {
      bins ifetch = {MEM_FETCH};
      bins dload  = {MEM_LOAD};
      bins dstore = {MEM_STORE};
    }

    cp_wait: coverpoint cur_mem.wait_cycles {
      bins zero_wait = {0};
      bins short_ws  = {[1:2]};
      bins long_ws   = {[3:5]};
    }

    cx_kind_x_wait: cross cp_kind, cp_wait;
  endgroup
`endif

  // ===========================================================================
  // Constructor & Methods
  // ===========================================================================
  function new(string name, uvm_component parent);
    super.new(name, parent);
    mem_imp = new("mem_imp", this);
    irq_imp = new("irq_imp", this);
    init_v1_bins();
    init_v2_bins();
`ifndef VERILATOR
    cg_isa_opcode_operands = new();
    cg_mem_access          = new();
    cg_bus_backpressure    = new();
`endif
  endfunction

  virtual function void write(rvfi_seq_item t);
    bit d1_rs1, d1_rs2, d2_rs1, d2_rs2;

    cur    = t;
    op_cat = classify_opcode(t.insn);

    d1_rs1 = (prev_rd_1 != 5'd0) && (t.rs1_addr == prev_rd_1);
    d1_rs2 = (prev_rd_1 != 5'd0) && (t.rs2_addr == prev_rd_1);
    d2_rs1 = (prev_rd_2 != 5'd0) && (t.rs1_addr == prev_rd_2);
    d2_rs2 = (prev_rd_2 != 5'd0) && (t.rs2_addr == prev_rd_2);

    if ((d1_rs1 || d1_rs2) && (d2_rs1 || d2_rs2))
      raw_haz = RAW_BOTH;
    else if (d1_rs1 || d1_rs2)
      raw_haz = RAW_DIST_1;
    else if (d2_rs1 || d2_rs2)
      raw_haz = RAW_DIST_2;
    else
      raw_haz = RAW_NONE;

    raw_from_load   = (d1_rs1 || d1_rs2) && (prev_op_1 inside {OP_LOAD, OP_C_MEM});
    raw_from_muldiv = (d1_rs1 || d1_rs2) && (prev_op_1 inside {OP_MUL, OP_DIV_REM});

    sample_v1_insn(t);
    sample_v2_insn(t);
`ifndef VERILATOR
    cg_isa_opcode_operands.sample();
    if (t.is_load() || t.is_store())
      cg_mem_access.sample();
`endif

    prev_rd_3 = prev_rd_2;
    prev_rd_2 = prev_rd_1;
    prev_rd_1 = t.trap ? 5'd0 : t.rd_addr;
    prev_op_1 = op_cat;
  endfunction

  virtual function void write_mem_cov(mem_seq_item m);
    cur_mem = m;
    sample_v1_mem(m);
    sample_v2_mem(m);
`ifndef VERILATOR
    cg_bus_backpressure.sample();
`endif
  endfunction

  virtual function void write_irq_cov(irq_seq_item q);
    if (q.eoi_seen !== 32'h0) inc_v2("v2.trap_irq.irq_eoi");
  endfunction

  // ---------------------------------------------------------------------------
  // v1_baseline exact bin sampling helpers
  // ---------------------------------------------------------------------------
  protected function string v1_op_name(rv32_op_cat_e c);
    case (c)
      OP_LUI, OP_AUIPC: return "rv32i_upper";
      OP_JAL, OP_JALR:  return "rv32i_jump";
      OP_BRANCH:        return "rv32i_branch";
      OP_LOAD:          return "rv32i_load";
      OP_STORE:         return "rv32i_store";
      OP_ALU_IMM:       return "rv32i_alu_i";
      OP_ALU_REG:       return "rv32i_alu_r";
      OP_MUL:           return "rv32m_mul";
      OP_DIV_REM:       return "rv32m_div";
      OP_CSR_CNT:       return "rv32_csr_cnt";
      OP_SYSTEM:        return "rv32_system";
      OP_C_ALU:         return "rv32c_alu";
      OP_C_MEM:         return "rv32c_mem";
      OP_C_CTRL:        return "rv32c_ctrl";
      default:          return "";
    endcase
  endfunction

  protected function string v1_rd_name(logic [4:0] r);
    if (r == 0)       return "x0_zero";
    if (r <= 4)       return "ra_sp_gp";
    if (r <= 7)       return "temp_low";
    if (r <= 15)      return "rvc_regs";
    if (r <= 27)      return "args_saved";
    return "temp_high";
  endfunction

  protected function string v1_rs1_name(logic [4:0] r);
    if (r == 0)  return "x0_zero";
    if (r <= 4)  return "ra_sp_gp";
    if (r <= 7)  return "temp_low";
    if (r <= 15) return "rvc_regs";
    return "high_regs";
  endfunction

  protected function string v1_rs2_name(logic [4:0] r);
    if (r == 0)  return "x0_zero";
    if (r <= 7)  return "low_regs";
    if (r <= 15) return "rvc_regs";
    return "high_regs";
  endfunction

  protected function string v1_sign_name(logic [31:0] v);
    if (v === 32'h0000_0000) return "zero";
    if (v === 32'hFFFF_FFFF) return "all_ones";
    if (v[31] === 1'b0)      return "pos";
    return "neg";
  endfunction

  protected function string v1_haz_name(raw_hazard_e h);
    case (h)
      RAW_NONE:   return "no_hazard";
      RAW_DIST_1: return "dist_1";
      RAW_DIST_2: return "dist_2";
      RAW_BOTH:   return "multi_dep";
    endcase
  endfunction

  protected function void inc_v1(string k);
    if (v1_hits.exists(k)) v1_hits[k]++;
  endfunction

  protected function void sample_v1_insn(rvfi_seq_item t);
    string op_s   = v1_op_name(op_cat);
    string rd_s   = v1_rd_name(t.rd_addr);
    string rs1_s  = v1_rs1_name(t.rs1_addr);
    string rs2_s  = v1_rs2_name(t.rs2_addr);
    string sign_s = v1_sign_name(t.rs1_rdata);
    string haz_s  = v1_haz_name(raw_haz);

    if (op_s != "") inc_v1({"cg1.cp_op_cat.", op_s});
    inc_v1(t.is_compressed() ? "cg1.cp_compressed.insn_16b" : "cg1.cp_compressed.insn_32b");
    inc_v1({"cg1.cp_rd.", rd_s});
    inc_v1({"cg1.cp_rs1.", rs1_s});
    inc_v1({"cg1.cp_rs2.", rs2_s});
    inc_v1({"cg1.cp_rs1_val_sign.", sign_s});
    if (t.rd_addr != 5'd0) inc_v1({"cg1.cp_rd_val_sign.", v1_sign_name(t.rd_wdata)});
    inc_v1({"cg1.cp_raw_hazard.", haz_s});
    inc_v1(raw_from_load   ? "cg1.cp_load_use_hazard.hit_load_use"     : "cg1.cp_load_use_hazard.no_load_use");
    inc_v1(raw_from_muldiv ? "cg1.cp_muldiv_use_hazard.hit_muldiv_use" : "cg1.cp_muldiv_use_hazard.no_muldiv_use");
    inc_v1(t.trap ? "cg1.cp_trap.trap_retire" : "cg1.cp_trap.normal_retire");

    if (op_s != "") begin
      inc_v1({"cg1.cx_opcode_x_rd.", op_s, "_x_", rd_s});
      inc_v1({"cg1.cx_opcode_x_rs1.", op_s, "_x_", rs1_s});
      inc_v1({"cg1.cx_opcode_x_val_sign.", op_s, "_x_", sign_s});
      inc_v1({"cg1.cx_opcode_x_raw_hazard.", op_s, "_x_", haz_s});
    end

    if (t.is_load() || t.is_store()) begin
      if (t.mem_wmask == 4'b0001) inc_v1("cg2.cp_wmask.sb_lane0");
      if (t.mem_wmask == 4'b0010) inc_v1("cg2.cp_wmask.sb_lane1");
      if (t.mem_wmask == 4'b0100) inc_v1("cg2.cp_wmask.sb_lane2");
      if (t.mem_wmask == 4'b1000) inc_v1("cg2.cp_wmask.sb_lane3");
      if (t.mem_wmask == 4'b0011) inc_v1("cg2.cp_wmask.sh_low");
      if (t.mem_wmask == 4'b1100) inc_v1("cg2.cp_wmask.sh_high");
      if (t.mem_wmask == 4'b1111) inc_v1("cg2.cp_wmask.sw_word");
      if (t.mem_rmask != 4'b0000) inc_v1("cg2.cp_rmask.active_load");
    end
  endfunction

  protected function void sample_v1_mem(mem_seq_item m);
    string mk = (m.kind == MEM_FETCH) ? "ifetch" : (m.kind == MEM_LOAD ? "dload" : "dstore");
    string ws = "";
    if (m.wait_cycles == 0)                           ws = "zero_wait";
    else if (m.wait_cycles >= 1 && m.wait_cycles <= 2) ws = "short_ws";
    else if (m.wait_cycles >= 3 && m.wait_cycles <= 5) ws = "long_ws";

    inc_v1({"cg3.cp_kind.", mk});
    if (ws != "") begin
      inc_v1({"cg3.cp_wait.", ws});
      inc_v1({"cg3.cx_kind_x_wait.", mk, "_x_", ws});
    end
  endfunction

  protected function rv32_op_cat_e classify_opcode(logic [31:0] insn);
    if ($isunknown(insn)) return OP_OTHER;

    if (insn[1:0] != 2'b11) begin
      case (insn[1:0])
        2'b00: return (insn[15:13] inside {3'b010, 3'b110}) ? OP_C_MEM : OP_C_ALU;
        2'b01: return (insn[15:13] inside {3'b001, 3'b101, 3'b110, 3'b111}) ? OP_C_CTRL : OP_C_ALU;
        2'b10: begin
          if (insn[15:13] inside {3'b010, 3'b110}) return OP_C_MEM;
          if (insn[15:13] == 3'b100 && insn[6:2] == 5'd0) return OP_C_CTRL;
          return OP_C_ALU;
        end
        default: return OP_OTHER;
      endcase
    end

    case (insn[6:0])
      7'h37: return OP_LUI;
      7'h17: return OP_AUIPC;
      7'h6f: return OP_JAL;
      7'h67: return OP_JALR;
      7'h63: return OP_BRANCH;
      7'h03: return OP_LOAD;
      7'h23: return OP_STORE;
      7'h13: return OP_ALU_IMM;
      7'h33: begin
        if (insn[31:25] == 7'b0000001)
          return insn[14] ? OP_DIV_REM : OP_MUL;
        else
          return OP_ALU_REG;
      end
      7'h73: return rv32_decode::is_counter_read(insn) ? OP_CSR_CNT : OP_SYSTEM;
      default: return OP_OTHER;
    endcase
  endfunction

  function void get_group_cov(string prefix, output int unsigned tot, output int unsigned hit, output real pct);
    tot = 0;
    hit = 0;
    foreach (v1_hits[k]) begin
      if (k.len() >= prefix.len() && k.substr(0, prefix.len()-1) == prefix) begin
        tot++;
        if (v1_hits[k] > 0) hit++;
      end
    end
    pct = tot ? (100.0 * real'(hit) / real'(tot)) : 0.0;
  endfunction

  protected function void inc_v2(string key);
    if (v2_hits.exists(key)) v2_hits[key]++;
  endfunction

  protected function string v2_corner_tag(logic [31:0] v);
    if ($isunknown(v))       return "";
    if (v == 32'h0000_0000)  return "zero";
    if (v == 32'h0000_0001)  return "one";
    if (v == 32'hFFFF_FFFF)  return "neg_one";
    if (v == 32'h7FFF_FFFF)  return "max_pos";
    if (v == 32'h8000_0000)  return "min_neg";
    if (v[31] == 1'b1)       return "other_neg";
    return "other_pos";
  endfunction

  protected function void sample_v2_mem(mem_seq_item m);
    string mk = (m.kind == MEM_FETCH) ? "ifetch" : (m.kind == MEM_LOAD ? "dload" : "dstore");
    string ws;
    if (m.wait_cycles == 0)      ws = "ws_0";
    else if (m.wait_cycles <= 2) ws = "ws_1_2";
    else if (m.wait_cycles <= 5) ws = "ws_3_5";
    else                         ws = "ws_6plus";
    inc_v2({"v2.mem.bus.", mk, ".", ws});
  endfunction

  protected function void sample_v2_insn(rvfi_seq_item t);
    string mn = rv32_decode::mnemonic(t.insn);
    string cfam = "";
    string hcon = "";
    bit d1, d2, d3, waw1, lu1;

    // 1. ISA coverage (normal instructions + ecall/ebreak markers)
    if (!t.trap || rv32_decode::is_eot_insn(t.insn))
      inc_v2({"v2.isa.", mn});

    // 2. Traps & Interrupts
    if (t.intr === 1'b1)
      inc_v2("v2.trap_irq.irq_entry");

    if (t.trap) begin
      if (t.insn === 32'h0010_0073)      inc_v2("v2.trap_irq.trap_ebreak");
      else if (t.insn === 32'h0000_9002) inc_v2("v2.trap_irq.trap_c_ebreak");
      else if (t.insn === 32'h0000_0073) inc_v2("v2.trap_irq.trap_ecall");
      else if (t.insn[6:0] == 7'h03 && (t.insn[14:12] inside {3'd1,3'd2,3'd5}))
        inc_v2("v2.trap_irq.trap_misaligned_load");
      else if (t.insn[6:0] == 7'h23 && (t.insn[14:12] inside {3'd1,3'd2}))
        inc_v2("v2.trap_irq.trap_misaligned_store");
      else
        inc_v2("v2.trap_irq.trap_illegal_insn");
      return;
    end

    if (t.insn[6:0] == 7'h0b) begin
      case (t.insn[31:25])
        7'b0000000, 7'b0000001: inc_v2("v2.trap_irq.irq_getq_setq");
        7'b0000010:             inc_v2("v2.trap_irq.irq_retirq");
        7'b0000011:             inc_v2("v2.trap_irq.irq_maskirq");
        7'b0000100:             inc_v2("v2.trap_irq.irq_waitirq");
        7'b0000101:             inc_v2("v2.trap_irq.irq_timer");
        default: ;
      endcase
    end

    // 3. Value corners x compute family
    case (op_cat)
      OP_ALU_IMM: cfam = "alu_i";
      OP_ALU_REG: cfam = "alu_r";
      OP_MUL:     cfam = "mul";
      OP_DIV_REM: cfam = "div";
      OP_C_ALU:   cfam = "rvc_alu";
      default:    cfam = "";
    endcase
    if (cfam != "") begin
      string t1 = (t.rs1_addr != 5'd0) ? v2_corner_tag(t.rs1_rdata) : "";
      string t2 = (t.rs2_addr != 5'd0) ? v2_corner_tag(t.rs2_rdata) : "";
      string td = (t.rd_addr  != 5'd0) ? v2_corner_tag(t.rd_wdata)  : "";
      if (t1 != "") inc_v2({"v2.corners.", cfam, ".", t1});
      if (t2 != "") inc_v2({"v2.corners.", cfam, ".", t2});
      if (td != "") inc_v2({"v2.corners.", cfam, ".", td});
    end

    // 4. Branch direction x outcome
    if (op_cat == OP_BRANCH || (mn == "c.beqz") || (mn == "c.bnez")) begin
      bit is_bwd, is_taken;
      bit [31:0] ilen = t.is_compressed() ? 32'd2 : 32'd4;
      is_taken = (t.pc_wdata != (t.pc_rdata + ilen));
      if (t.is_compressed()) is_bwd = t.insn[12];
      else                   is_bwd = t.insn[31];
      inc_v2({"v2.branch.", mn, ".", is_bwd ? "bwd" : "fwd", "_", is_taken ? "taken" : "not_taken"});
    end

    // 5. Hazards x consumer class
    case (op_cat)
      OP_ALU_IMM:            hcon = "alu_i";
      OP_ALU_REG, OP_MUL,
      OP_DIV_REM:            hcon = "alu_r";
      OP_BRANCH:             hcon = "branch";
      OP_LOAD, OP_STORE:     hcon = "mem";
      OP_C_ALU, OP_C_MEM,
      OP_C_CTRL:             hcon = "rvc";
      default:               hcon = "";
    endcase
    d1   = (prev_rd_1 != 5'd0) && ((t.rs1_addr == prev_rd_1) || (t.rs2_addr == prev_rd_1));
    d2   = (prev_rd_2 != 5'd0) && ((t.rs1_addr == prev_rd_2) || (t.rs2_addr == prev_rd_2));
    d3   = (prev_rd_3 != 5'd0) && ((t.rs1_addr == prev_rd_3) || (t.rs2_addr == prev_rd_3));
    waw1 = (t.rd_addr != 5'd0) && (prev_rd_1 == t.rd_addr);
    lu1  = d1 && (prev_op_1 inside {OP_LOAD, OP_C_MEM});
    if (hcon != "") begin
      if (d1)   inc_v2({"v2.hazard.raw_d1.", hcon});
      if (d2)   inc_v2({"v2.hazard.raw_d2.", hcon});
      if (d3)   inc_v2({"v2.hazard.raw_d3.", hcon});
      if (waw1) inc_v2({"v2.hazard.waw_d1.", hcon});
      if (lu1)  inc_v2({"v2.hazard.load_use_d1.", hcon});
    end

    // 6. Memory access width x effective byte offset
    if (mn == "lb" || mn == "lbu") begin
      int off = (t.insn[6:0] == 7'h03) ? int'((t.rs1_rdata + {{20{t.insn[31]}}, t.insn[31:20]}) & 32'h3) : 0;
      inc_v2($sformatf("v2.mem.acc.%s.off%0d", mn, off));
    end else if (mn == "lh" || mn == "lhu") begin
      int off = int'((t.rs1_rdata + {{20{t.insn[31]}}, t.insn[31:20]}) & 32'h3);
      if (off == 0 || off == 2) inc_v2($sformatf("v2.mem.acc.%s.off%0d", mn, off));
    end else if (mn == "lw" || mn == "c.lw" || mn == "c.lwsp") begin
      inc_v2({"v2.mem.acc.", mn, ".off0"});
    end else if (mn == "sb") begin
      int off = (t.mem_wmask == 4'b0001) ? 0 :
                (t.mem_wmask == 4'b0010) ? 1 :
                (t.mem_wmask == 4'b0100) ? 2 : 3;
      inc_v2($sformatf("v2.mem.acc.sb.off%0d", off));
    end else if (mn == "sh") begin
      int off = (t.mem_wmask == 4'b0011) ? 0 : 2;
      inc_v2($sformatf("v2.mem.acc.sh.off%0d", off));
    end else if (mn == "sw" || mn == "c.sw" || mn == "c.swsp") begin
      inc_v2({"v2.mem.acc.", mn, ".off0"});
    end
  endfunction

  function void get_v2_group_cov(string prefix, output int unsigned tot, output int unsigned hit, output real pct);
    tot = 0;
    hit = 0;
    foreach (v2_hits[k]) begin
      if (k.len() >= prefix.len() && k.substr(0, prefix.len()-1) == prefix) begin
        tot++;
        if (v2_hits[k] > 0) hit++;
      end
    end
    pct = tot ? (100.0 * real'(hit) / real'(tot)) : 0.0;
  endfunction

  function void report_phase(uvm_phase phase);
    int unsigned t1, h1, t2, h2, t3, h3;
    int unsigned v2t_isa, v2h_isa, v2t_cor, v2h_cor, v2t_br, v2h_br;
    int unsigned v2t_haz, v2h_haz, v2t_mem, v2h_mem, v2t_ti, v2h_ti;
    int unsigned v2_tot, v2_hit;
    real p1, p2, p3, ptot;
    real p_isa, p_cor, p_br, p_haz, p_mem, p_ti, pv2;
    string cov_json;
    int fd;

    super.report_phase(phase);
    get_group_cov("cg1.", t1, h1, p1);
    get_group_cov("cg2.", t2, h2, p2);
    get_group_cov("cg3.", t3, h3, p3);
    ptot = (t1+t2+t3) ? (100.0 * real'(h1+h2+h3) / real'(t1+t2+t3)) : 0.0;

    get_v2_group_cov("v2.isa.",      v2t_isa, v2h_isa, p_isa);
    get_v2_group_cov("v2.corners.",  v2t_cor, v2h_cor, p_cor);
    get_v2_group_cov("v2.branch.",   v2t_br,  v2h_br,  p_br);
    get_v2_group_cov("v2.hazard.",   v2t_haz, v2h_haz, p_haz);
    get_v2_group_cov("v2.mem.",      v2t_mem, v2h_mem, p_mem);
    get_v2_group_cov("v2.trap_irq.", v2t_ti,  v2h_ti,  p_ti);
    v2_tot = v2t_isa + v2t_cor + v2t_br + v2t_haz + v2t_mem + v2t_ti;
    v2_hit = v2h_isa + v2h_cor + v2h_br + v2h_haz + v2h_mem + v2h_ti;
    pv2    = v2_tot ? (100.0 * real'(v2_hit) / real'(v2_tot)) : 0.0;

    `uvm_info("COV", $sformatf("Functional Coverage Summary (v1_baseline): ISA/Operands/Hazards=%0.1f%% (%0d/%0d) | MemMasks=%0.1f%% (%0d/%0d) | BusBackpressure=%0.1f%% (%0d/%0d) | Total=%0.1f%% (%0d/%0d)",
                               p1, h1, t1, p2, h2, t2, p3, h3, t3, ptot, (h1+h2+h3), (t1+t2+t3)), UVM_LOW)
    `uvm_info("COV_V2", $sformatf("Expanded v2 Coverage: ISA=%0.1f%%(%0d/%0d) Corners=%0.1f%%(%0d/%0d) Branch=%0.1f%%(%0d/%0d) Hazard=%0.1f%%(%0d/%0d) Mem=%0.1f%%(%0d/%0d) TrapIRQ=%0.1f%%(%0d/%0d) | Total=%0.1f%% (%0d/%0d)",
                                  p_isa, v2h_isa, v2t_isa, p_cor, v2h_cor, v2t_cor,
                                  p_br, v2h_br, v2t_br, p_haz, v2h_haz, v2t_haz,
                                  p_mem, v2h_mem, v2t_mem, p_ti, v2h_ti, v2t_ti,
                                  pv2, v2_hit, v2_tot), UVM_LOW)

    if ($value$plusargs("COV_JSON=%s", cov_json)) begin
      fd = $fopen(cov_json, "w");
      if (fd != 0) begin
        int first = 1;
        $fwrite(fd, "{\n  \"v1_baseline\": {\n");
        $fwrite(fd, "    \"total_bins\": %0d, \"covered_bins\": %0d, \"pct\": %0.4f,\n", (t1+t2+t3), (h1+h2+h3), ptot);
        $fwrite(fd, "    \"groups\": {\"cg1\": %0.4f, \"cg2\": %0.4f, \"cg3\": %0.4f},\n", p1, p2, p3);
        $fwrite(fd, "    \"bins\": {\n");
        foreach (v1_hits[k]) begin
          $fwrite(fd, "%s      \"%s\": %0d", first ? "" : ",\n", k, v1_hits[k]);
          first = 0;
        end
        $fwrite(fd, "\n    }\n  },\n");
        $fwrite(fd, "  \"v2_expanded\": {\n");
        $fwrite(fd, "    \"total_bins\": %0d, \"covered_bins\": %0d, \"pct\": %0.4f,\n", v2_tot, v2_hit, pv2);
        $fwrite(fd, "    \"groups\": {\"isa\": %0.4f, \"corners\": %0.4f, \"branch\": %0.4f, \"hazard\": %0.4f, \"mem\": %0.4f, \"trap_irq\": %0.4f},\n",
                p_isa, p_cor, p_br, p_haz, p_mem, p_ti);
        $fwrite(fd, "    \"bins\": {\n");
        first = 1;
        foreach (v2_hits[k]) begin
          $fwrite(fd, "%s      \"%s\": %0d", first ? "" : ",\n", k, v2_hits[k]);
          first = 0;
        end
        $fwrite(fd, "\n    }\n  }\n}\n");
        $fclose(fd);
      end
    end
  endfunction

endclass : rvfi_cov_subscriber

`endif // RVFI_COV_SUBSCRIBER_SV
