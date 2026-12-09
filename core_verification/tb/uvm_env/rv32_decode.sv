// =============================================================================
// rv32_decode.sv
//   Lightweight RV32IMC decode helpers for scoreboard reporting / policy.
//   (Mnemonic only - for full disassembly use Spike's commit log, +SPIKE_LOG=.)
// =============================================================================
`ifndef RV32_DECODE_SV
`define RV32_DECODE_SV

class rv32_decode;

  // ---------------------------------------------------------------------------
  // Mnemonic of a 32-bit or (zero-extended) 16-bit instruction.
  // ---------------------------------------------------------------------------
  static function string mnemonic(logic [31:0] insn);
    if ($isunknown(insn)) return "<X>";
    if (insn[1:0] != 2'b11) return rvc_mnemonic(insn[15:0]);

    case (insn[6:0])
      7'h37: return "lui";
      7'h17: return "auipc";
      7'h6f: return "jal";
      7'h67: return "jalr";
      7'h63: case (insn[14:12])
               3'b000: return "beq";   3'b001: return "bne";
               3'b100: return "blt";   3'b101: return "bge";
               3'b110: return "bltu";  3'b111: return "bgeu";
               default: return "branch?";
             endcase
      7'h03: case (insn[14:12])
               3'b000: return "lb";  3'b001: return "lh";  3'b010: return "lw";
               3'b100: return "lbu"; 3'b101: return "lhu";
               default: return "load?";
             endcase
      7'h23: case (insn[14:12])
               3'b000: return "sb"; 3'b001: return "sh"; 3'b010: return "sw";
               default: return "store?";
             endcase
      7'h13: case (insn[14:12])
               3'b000: return "addi";  3'b010: return "slti";  3'b011: return "sltiu";
               3'b100: return "xori";  3'b110: return "ori";   3'b111: return "andi";
               3'b001: return "slli";
               3'b101: return insn[30] ? "srai" : "srli";
             endcase
      7'h33: if (insn[31:25] == 7'b0000001)
               case (insn[14:12])
                 3'b000: return "mul";   3'b001: return "mulh";
                 3'b010: return "mulhsu";3'b011: return "mulhu";
                 3'b100: return "div";   3'b101: return "divu";
                 3'b110: return "rem";   3'b111: return "remu";
               endcase
             else
               case (insn[14:12])
                 3'b000: return insn[30] ? "sub" : "add";
                 3'b001: return "sll";   3'b010: return "slt";  3'b011: return "sltu";
                 3'b100: return "xor";
                 3'b101: return insn[30] ? "sra" : "srl";
                 3'b110: return "or";    3'b111: return "and";
               endcase
      7'h0f: return (insn[14:12] == 3'b001) ? "fence.i" : "fence";
      7'h73: begin
               if (is_counter_read(insn)) return counter_name(insn[31:20]);
               case (insn[14:12])
                 3'b000: case (insn)
                           32'h0000_0073: return "ecall";
                           32'h0010_0073: return "ebreak";
                           32'h3020_0073: return "mret";
                           32'h1050_0073: return "wfi";
                           default:       return "system?";
                         endcase
                 3'b001: return "csrrw";  3'b010: return "csrrs";  3'b011: return "csrrc";
                 3'b101: return "csrrwi"; 3'b110: return "csrrsi"; 3'b111: return "csrrci";
                 default: return "system?";
               endcase
             end
      7'h0b: case (insn[31:25])
               7'b0000000: return "getq";
               7'b0000001: return "setq";
               7'b0000010: return "retirq";
               7'b0000011: return "maskirq";
               7'b0000100: return "waitirq";
               7'b0000101: return "timer";
               default:    return "picorv32-irq";
             endcase
      default: return "unknown";
    endcase
  endfunction

  static function string rvc_mnemonic(logic [15:0] c);
    case (c[1:0])
      2'b00: case (c[15:13])
               3'b000: return (c == 16'h0) ? "c.illegal" : "c.addi4spn";
               3'b010: return "c.lw";
               3'b110: return "c.sw";
               default: return "c.q0?";
             endcase
      2'b01: case (c[15:13])
               3'b000: return (c[11:7] == 5'd0) ? "c.nop" : "c.addi";
               3'b001: return "c.jal";
               3'b010: return "c.li";
               3'b011: return (c[11:7] == 5'd2) ? "c.addi16sp" : "c.lui";
               3'b100: case (c[11:10])
                         2'b00: return "c.srli";
                         2'b01: return "c.srai";
                         2'b10: return "c.andi";
                         2'b11: if (c[12]) return "c.q1-rsvd";
                                else case (c[6:5])
                                  2'b00: return "c.sub"; 2'b01: return "c.xor";
                                  2'b10: return "c.or";  2'b11: return "c.and";
                                endcase
                       endcase
               3'b101: return "c.j";
               3'b110: return "c.beqz";
               3'b111: return "c.bnez";
             endcase
      2'b10: case (c[15:13])
               3'b000: return "c.slli";
               3'b010: return "c.lwsp";
               3'b100: if (!c[12])  return (c[6:2] == 5'd0) ? "c.jr" : "c.mv";
                       else if (c[11:7] == 5'd0 && c[6:2] == 5'd0) return "c.ebreak";
                       else         return (c[6:2] == 5'd0) ? "c.jalr" : "c.add";
               3'b110: return "c.swsp";
               default: return "c.q2?";
             endcase
      default: return "rvc?";
    endcase
  endfunction

  // ---------------------------------------------------------------------------
  // Policy helpers
  // ---------------------------------------------------------------------------

  // rdcycle[h] / rdtime[h] / rdinstret[h]: csrrs rd, <counter>, x0.
  // Results are timing-dependent and can never match an ISS.
  static function bit is_counter_read(logic [31:0] insn);
    return (insn[6:0]   == 7'h73)  &&
           (insn[14:12] == 3'b010) &&
           (insn[19:15] == 5'd0)   &&
           (insn[31:20] inside {12'hC00, 12'hC01, 12'hC02,
                                12'hC80, 12'hC81, 12'hC82});
  endfunction

  static function string counter_name(logic [11:0] csr);
    case (csr)
      12'hC00: return "rdcycle";   12'hC80: return "rdcycleh";
      12'hC01: return "rdtime";    12'hC81: return "rdtimeh";
      12'hC02: return "rdinstret"; 12'hC82: return "rdinstreth";
      default: return "csrr";
    endcase
  endfunction

  // ecall / ebreak / c.ebreak - conventional end-of-test markers.
  static function bit is_eot_insn(logic [31:0] insn);
    return (insn === 32'h0000_0073) || (insn === 32'h0010_0073) || (insn === 32'h0000_9002);
  endfunction

  static function string cause_name(logic [31:0] cause);
    case (cause)
      0:  return "insn-addr-misaligned";
      1:  return "insn-access-fault";
      2:  return "illegal-insn";
      3:  return "breakpoint";
      4:  return "load-addr-misaligned";
      5:  return "load-access-fault";
      6:  return "store-addr-misaligned";
      7:  return "store-access-fault";
      8:  return "ecall-U";
      9:  return "ecall-S";
      11: return "ecall-M";
      default: return $sformatf("cause-%0d", cause);
    endcase
  endfunction

endclass : rv32_decode

`endif // RV32_DECODE_SV
