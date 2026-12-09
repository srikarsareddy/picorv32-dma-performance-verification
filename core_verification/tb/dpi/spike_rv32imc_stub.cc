// =============================================================================
// spike_rv32imc_stub.cc
//   Standalone C++ RV32IMC golden reference engine implementing the exact same
//   DPI-C API as spike_wrapper.cc (`spike_init`, `spike_step`, `spike_get_state`,
//   `spike_init_ex`, `spike_get_commit`, `spike_set_gpr`, `spike_fini`).
//
//   When to use:
//     * EDA Playground or lightweight Ubuntu setups where the full external
//       Spike (riscv-isa-sim) library is not pre-installed.
//     * Compiles directly with `g++ -shared -fPIC` or on EDA Playground's
//       command line without any external headers or libraries!
// =============================================================================

#include <algorithm>
#include <cctype>
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <unordered_map>

namespace {

struct commit_t {
  uint32_t pc_rdata  = 0;
  uint32_t pc_wdata  = 0;
  uint32_t insn      = 0;
  uint32_t rd_addr   = 0;
  uint32_t rd_wdata  = 0;
  uint32_t mem_addr  = 0;
  uint32_t mem_rmask = 0;
  uint32_t mem_wmask = 0;
  uint32_t mem_rdata = 0;
  uint32_t mem_wdata = 0;
  uint32_t trap      = 0;
  uint32_t cause     = 0;
};

class rv32imc_iss_t {
 public:
  uint32_t pc = 0x80000000u;
  uint32_t xpr[32] = {0};
  std::unordered_map<uint32_t, uint8_t> mem;
  commit_t last;
  bool last_trapped = false;
  uint64_t steps = 0, traps = 0;

  void reset(uint32_t start_pc) {
    pc = start_pc;
    std::memset(xpr, 0, sizeof(xpr));
    mem.clear();
    last = commit_t{};
    last_trapped = false;
    steps = traps = 0;
  }

  uint8_t  r8(uint32_t a)  const { auto it = mem.find(a); return it == mem.end() ? 0 : it->second; }
  uint16_t r16(uint32_t a) const { return uint16_t(r8(a) | (uint16_t(r8(a + 1)) << 8)); }
  uint32_t r32(uint32_t a) const { return uint32_t(r16(a)) | (uint32_t(r16(a + 2)) << 16); }
  void     w8(uint32_t a, uint8_t v)  { mem[a] = v; }
  void     w16(uint32_t a, uint16_t v){ w8(a, v & 0xFF); w8(a + 1, (v >> 8) & 0xFF); }
  void     w32(uint32_t a, uint32_t v){ w16(a, v & 0xFFFF); w16(a + 2, (v >> 16) & 0xFFFF); }

  bool load_hex(const std::string& path) {
    std::ifstream f(path);
    if (!f) {
      std::fprintf(stderr, "[spike_dpi] ERROR: cannot open hex file '%s'\n", path.c_str());
      return false;
    }
    uint32_t addr = 0x80000000u;
    size_t nbytes = 0;
    bool in_block = false;
    std::string line;
    while (std::getline(f, line)) {
      std::string clean;
      for (size_t i = 0; i < line.size(); ++i) {
        if (in_block) { if (line.compare(i, 2, "*/") == 0) { in_block = false; ++i; } continue; }
        if (line.compare(i, 2, "/*") == 0) { in_block = true; ++i; continue; }
        if (line.compare(i, 2, "//") == 0 || line[i] == '#') break;
        clean.push_back(line[i]);
      }
      size_t pos = 0;
      while (pos < clean.size()) {
        while (pos < clean.size() && std::isspace(static_cast<unsigned char>(clean[pos]))) ++pos;
        if (pos >= clean.size()) break;
        size_t end = pos;
        while (end < clean.size() && !std::isspace(static_cast<unsigned char>(clean[end]))) ++end;
        std::string tok = clean.substr(pos, end - pos);
        pos = end;
        tok.erase(std::remove(tok.begin(), tok.end(), '_'), tok.end());
        if (tok.empty()) continue;
        if (tok[0] == '@') {
          addr = static_cast<uint32_t>(std::stoul(tok.substr(1), nullptr, 16));
          continue;
        }
        uint32_t val = static_cast<uint32_t>(std::stoul(tok, nullptr, 16));
        size_t len = tok.size() / 2;
        for (size_t b = 0; b < len; ++b) w8(addr + b, static_cast<uint8_t>(val >> (8 * b)));
        addr += len;
        nbytes += len;
      }
    }
    std::printf("[spike_dpi] loaded %zu bytes from '%s'\n", nbytes, path.c_str());
    return true;
  }

  static int32_t sext(uint32_t v, int bits) {
    uint32_t m = 1u << (bits - 1);
    return static_cast<int32_t>((v ^ m) - m);
  }

  void write_rd(commit_t& c, uint32_t rd, uint32_t val) {
    if (rd != 0 && rd < 32) {
      xpr[rd]    = val;
      c.rd_addr  = rd;
      c.rd_wdata = val;
    }
    xpr[0] = 0;
  }

  void do_load(commit_t& c, uint32_t addr, unsigned size, bool is_unsigned, uint32_t rd) {
    if ((size == 4 && (addr & 3u)) || (size == 2 && (addr & 1u))) {
      c.trap = 1; c.cause = 4; return;
    }
    uint32_t waddr = addr & ~3u;
    uint32_t mask  = ((size == 4) ? 0xFu : ((1u << size) - 1u)) << (addr & 3u);
    c.mem_addr  = waddr;
    c.mem_rmask = mask & 0xFu;
    c.mem_rdata = r32(waddr);
    uint32_t val = 0;
    if (size == 1)      val = is_unsigned ? r8(addr)  : static_cast<uint32_t>(int32_t(int8_t(r8(addr))));
    else if (size == 2) val = is_unsigned ? r16(addr) : static_cast<uint32_t>(int32_t(int16_t(r16(addr))));
    else                val = r32(addr);
    write_rd(c, rd, val);
  }

  void do_store(commit_t& c, uint32_t addr, unsigned size, uint32_t data) {
    if ((size == 4 && (addr & 3u)) || (size == 2 && (addr & 1u))) {
      c.trap = 1; c.cause = 6; return;
    }
    uint32_t waddr = addr & ~3u;
    uint32_t mask  = ((size == 4) ? 0xFu : ((1u << size) - 1u)) << (addr & 3u);
    uint32_t smask = (size == 4) ? 0xFFFFFFFFu : ((1u << (8 * size)) - 1u);
    c.mem_addr  = waddr;
    c.mem_wmask = mask & 0xFu;
    c.mem_wdata = (data & smask) << (8 * (addr & 3u));
    if (size == 1)      w8(addr, data & 0xFFu);
    else if (size == 2) w16(addr, data & 0xFFFFu);
    else                w32(addr, data);
  }

  void step_one() {
    commit_t c;
    c.pc_rdata = pc;
    uint16_t lo = r16(pc);
    bool is_rvc = ((lo & 3u) != 3u);
    c.insn = is_rvc ? uint32_t(lo) : (uint32_t(lo) | (uint32_t(r16(pc + 2)) << 16));
    uint32_t next_pc = pc + (is_rvc ? 2u : 4u);

    if (is_rvc) {
      exec_rvc(lo, c, next_pc);
    } else {
      exec_rv32(c.insn, c, next_pc);
    }

    if (!c.trap && (next_pc & 1u)) {
      c.trap = 1; c.cause = 0;
    }
    c.pc_wdata = next_pc;
    pc = next_pc;
    last = c;
    ++steps;
    if (c.trap) { ++traps; last_trapped = true; }
  }

  void exec_rvc(uint16_t insn, commit_t& c, uint32_t& next_pc) {
    uint32_t op = insn & 3u;
    uint32_t f3 = (insn >> 13) & 7u;
    uint32_t rd_p  = 8u + ((insn >> 2) & 7u);
    uint32_t rs1_p = 8u + ((insn >> 7) & 7u);
    uint32_t rs2_p = 8u + ((insn >> 2) & 7u);
    uint32_t rd    = (insn >> 7) & 0x1Fu;
    uint32_t rs2   = (insn >> 2) & 0x1Fu;

    if (insn == 0) { c.trap = 1; c.cause = 2; return; }

    if (op == 0) {
      if (f3 == 0) { // c.addi4spn
        uint32_t nzuimm = ((insn >> 7) & 0x30u) | ((insn >> 1) & 0x3C0u) |
                          ((insn >> 4) & 0x4u)  | ((insn << 1) & 0x8u);
        if (nzuimm == 0) { c.trap = 1; c.cause = 2; return; }
        write_rd(c, rd_p, xpr[2] + nzuimm);
      } else if (f3 == 2 || f3 == 6) { // c.lw / c.sw
        uint32_t uimm = ((insn >> 7) & 0x38u) | ((insn >> 4) & 0x4u) | ((insn << 1) & 0x40u);
        if (f3 == 2) do_load(c, xpr[rs1_p] + uimm, 4, false, rd_p);
        else         do_store(c, xpr[rs1_p] + uimm, 4, xpr[rs2_p]);
      } else { c.trap = 1; c.cause = 2; }
    } else if (op == 1) {
      int32_t imm6 = sext(((insn >> 7) & 0x20u) | ((insn >> 2) & 0x1Fu), 6);
      if (f3 == 0) { // c.addi / c.nop
        write_rd(c, rd, xpr[rd] + imm6);
      } else if (f3 == 1 || f3 == 5) { // c.jal / c.j
        uint32_t raw = ((insn >> 1) & 0x800u) | ((insn << 2) & 0x400u) | ((insn >> 1) & 0x300u) |
                       ((insn << 1) & 0x80u)  | ((insn >> 1) & 0x40u)  | ((insn << 3) & 0x20u)  |
                       ((insn >> 7) & 0x10u)  | ((insn >> 2) & 0xEu);
        int32_t off = sext(raw, 12);
        if (f3 == 1) write_rd(c, 1, next_pc);
        next_pc = pc + off;
      } else if (f3 == 2) { // c.li
        write_rd(c, rd, imm6);
      } else if (f3 == 3) {
        if ((insn & 0x107Cu) == 0) {
          c.trap = 1; c.cause = 2; // reserved imm==0 for C.ADDI16SP / C.LUI
        } else if (rd == 2) { // c.addi16sp
          uint32_t raw = ((insn >> 3) & 0x200u) | ((insn << 4) & 0x180u) |
                         ((insn << 1) & 0x40u)  | ((insn << 3) & 0x20u)  | ((insn >> 2) & 0x10u);
          write_rd(c, 2, xpr[2] + sext(raw, 10));
        } else { // c.lui
          write_rd(c, rd, uint32_t(imm6) << 12);
        }
      } else if (f3 == 4) {
        uint32_t f2 = (insn >> 10) & 3u;
        uint32_t sh = ((insn >> 7) & 0x20u) | ((insn >> 2) & 0x1Fu);
        if (f2 == 0) {
          if (sh & 0x20u) { c.trap = 1; c.cause = 2; }
          else            write_rd(c, rs1_p, xpr[rs1_p] >> (sh & 0x1Fu));
        } else if (f2 == 1) {
          if (sh & 0x20u) { c.trap = 1; c.cause = 2; }
          else            write_rd(c, rs1_p, uint32_t(int32_t(xpr[rs1_p]) >> (sh & 0x1Fu)));
        } else if (f2 == 2) {
          write_rd(c, rs1_p, xpr[rs1_p] & imm6);
        } else {
          if ((insn >> 12) & 1u) {
            c.trap = 1; c.cause = 2; // C.SUBW/C.ADDW reserved on RV32C
          } else {
            uint32_t subop = (insn >> 5) & 3u;
            if (subop == 0)      write_rd(c, rs1_p, xpr[rs1_p] - xpr[rs2_p]);
            else if (subop == 1) write_rd(c, rs1_p, xpr[rs1_p] ^ xpr[rs2_p]);
            else if (subop == 2) write_rd(c, rs1_p, xpr[rs1_p] | xpr[rs2_p]);
            else                 write_rd(c, rs1_p, xpr[rs1_p] & xpr[rs2_p]);
          }
        }
      } else if (f3 == 6 || f3 == 7) { // c.beqz / c.bnez
        uint32_t raw = ((insn >> 4) & 0x100u) | ((insn << 1) & 0xC0u) |
                       ((insn << 3) & 0x20u)  | ((insn >> 7) & 0x18u) | ((insn >> 2) & 0x6u);
        int32_t off = sext(raw, 9);
        bool take = (f3 == 6) ? (xpr[rs1_p] == 0) : (xpr[rs1_p] != 0);
        if (take) next_pc = pc + off;
      }
    } else if (op == 2) {
      uint32_t sh = ((insn >> 7) & 0x20u) | ((insn >> 2) & 0x1Fu);
      if (f3 == 0) { // c.slli
        if (sh & 0x20u) { c.trap = 1; c.cause = 2; }
        else            write_rd(c, rd, xpr[rd] << (sh & 0x1Fu));
      } else if (f3 == 2) { // c.lwsp
        if (rd == 0) { c.trap = 1; c.cause = 2; }
        else {
          uint32_t uimm = ((insn << 4) & 0xC0u) | ((insn >> 7) & 0x20u) | ((insn >> 2) & 0x1Cu);
          do_load(c, xpr[2] + uimm, 4, false, rd);
        }
      } else if (f3 == 4) {
        bool b12 = (insn >> 12) & 1u;
        if (!b12 && rs2 == 0) { // c.jr
          if (rd == 0) { c.trap = 1; c.cause = 2; }
          else         next_pc = xpr[rd] & ~1u;
        } else if (!b12) { // c.mv
          write_rd(c, rd, xpr[rs2]);
        } else if (b12 && rd == 0 && rs2 == 0) { // c.ebreak
          c.trap = 1; c.cause = 3;
        } else if (b12 && rs2 == 0) { // c.jalr (rd != 0 already implied)
          uint32_t t = xpr[rd] & ~1u;
          write_rd(c, 1, next_pc);
          next_pc = t;
        } else { // c.add
          write_rd(c, rd, xpr[rd] + xpr[rs2]);
        }
      } else if (f3 == 6) { // c.swsp
        uint32_t uimm = ((insn >> 1) & 0xC0u) | ((insn >> 7) & 0x3Cu);
        do_store(c, xpr[2] + uimm, 4, xpr[rs2]);
      } else { c.trap = 1; c.cause = 2; }
    }
  }

  void exec_rv32(uint32_t insn, commit_t& c, uint32_t& next_pc) {
    uint32_t opc = insn & 0x7Fu;
    uint32_t rd  = (insn >> 7)  & 0x1Fu;
    uint32_t f3  = (insn >> 12) & 0x7u;
    uint32_t rs1 = (insn >> 15) & 0x1Fu;
    uint32_t rs2 = (insn >> 20) & 0x1Fu;
    uint32_t f7  = (insn >> 25) & 0x7Fu;
    uint32_t v1  = xpr[rs1], v2 = xpr[rs2];

    switch (opc) {
      case 0x37: write_rd(c, rd, insn & 0xFFFFF000u); break; // LUI
      case 0x17: write_rd(c, rd, pc + (insn & 0xFFFFF000u)); break; // AUIPC
      case 0x6F: { // JAL
        uint32_t raw = ((insn >> 11) & 0x100000u) | (insn & 0xFF000u) |
                       ((insn >> 9)  & 0x800u)    | ((insn >> 20) & 0x7FEu);
        write_rd(c, rd, next_pc);
        next_pc = pc + sext(raw, 21);
        break;
      }
      case 0x67: { // JALR
        if (f3 != 0) { c.trap = 1; c.cause = 2; break; }
        int32_t imm = sext(insn >> 20, 12);
        uint32_t t = (v1 + imm) & ~1u;
        write_rd(c, rd, next_pc);
        next_pc = t;
        break;
      }
      case 0x63: { // BRANCH
        if (f3 == 2 || f3 == 3) { c.trap = 1; c.cause = 2; break; }
        uint32_t raw = ((insn >> 19) & 0x1000u) | ((insn << 4) & 0x800u) |
                       ((insn >> 20) & 0x7E0u)  | ((insn >> 7) & 0x1Eu);
        int32_t off = sext(raw, 13);
        bool take = false;
        if (f3 == 0)      take = (v1 == v2);
        else if (f3 == 1) take = (v1 != v2);
        else if (f3 == 4) take = (int32_t(v1) <  int32_t(v2));
        else if (f3 == 5) take = (int32_t(v1) >= int32_t(v2));
        else if (f3 == 6) take = (v1 <  v2);
        else if (f3 == 7) take = (v1 >= v2);
        if (take) next_pc = pc + off;
        break;
      }
      case 0x03: { // LOAD
        if (f3 == 3 || f3 == 6 || f3 == 7) { c.trap = 1; c.cause = 2; break; }
        int32_t imm = sext(insn >> 20, 12);
        unsigned sz = (f3 & 3u) == 0 ? 1 : ((f3 & 3u) == 1 ? 2 : 4);
        do_load(c, v1 + imm, sz, (f3 & 4u) != 0, rd);
        break;
      }
      case 0x23: { // STORE
        if (f3 >= 3) { c.trap = 1; c.cause = 2; break; }
        uint32_t raw = ((insn >> 20) & 0xFE0u) | ((insn >> 7) & 0x1Fu);
        int32_t imm = sext(raw, 12);
        unsigned sz = (f3 & 3u) == 0 ? 1 : ((f3 & 3u) == 1 ? 2 : 4);
        do_store(c, v1 + imm, sz, v2);
        break;
      }
      case 0x13: { // OP-IMM
        if ((f3 == 1 && f7 != 0) || (f3 == 5 && f7 != 0 && f7 != 0x20u)) {
          c.trap = 1; c.cause = 2; break;
        }
        int32_t imm = sext(insn >> 20, 12);
        uint32_t sh = rs2;
        uint32_t res = 0;
        if (f3 == 0)      res = v1 + imm;
        else if (f3 == 2) res = (int32_t(v1) < imm) ? 1u : 0u;
        else if (f3 == 3) res = (v1 < uint32_t(imm)) ? 1u : 0u;
        else if (f3 == 4) res = v1 ^ imm;
        else if (f3 == 6) res = v1 | imm;
        else if (f3 == 7) res = v1 & imm;
        else if (f3 == 1) res = v1 << sh;
        else if (f3 == 5) res = (f7 & 0x20u) ? uint32_t(int32_t(v1) >> sh) : (v1 >> sh);
        write_rd(c, rd, res);
        break;
      }
      case 0x33: { // OP / MULDIV
        uint32_t res = 0;
        if (f7 == 1) {
          int64_t  s1 = int32_t(v1), s2 = int32_t(v2);
          uint64_t u1 = v1,          u2 = v2;
          if (f3 == 0)      res = uint32_t(s1 * s2);
          else if (f3 == 1) res = uint32_t((s1 * s2) >> 32);
          else if (f3 == 2) res = uint32_t((s1 * int64_t(u2)) >> 32);
          else if (f3 == 3) res = uint32_t((u1 * u2) >> 32);
          else if (f3 == 4) res = (v2 == 0) ? 0xFFFFFFFFu :
                                  ((v1 == 0x80000000u && v2 == 0xFFFFFFFFu) ? v1 : uint32_t(int32_t(v1) / int32_t(v2)));
          else if (f3 == 5) res = (v2 == 0) ? 0xFFFFFFFFu : (v1 / v2);
          else if (f3 == 6) res = (v2 == 0) ? v1 :
                                  ((v1 == 0x80000000u && v2 == 0xFFFFFFFFu) ? 0u : uint32_t(int32_t(v1) % int32_t(v2)));
          else if (f3 == 7) res = (v2 == 0) ? v1 : (v1 % v2);
        } else if (f7 == 0x00u || (f7 == 0x20u && (f3 == 0 || f3 == 5))) {
          uint32_t sh = v2 & 0x1Fu;
          if (f3 == 0)      res = (f7 & 0x20u) ? (v1 - v2) : (v1 + v2);
          else if (f3 == 1) res = v1 << sh;
          else if (f3 == 2) res = (int32_t(v1) < int32_t(v2)) ? 1u : 0u;
          else if (f3 == 3) res = (v1 < v2) ? 1u : 0u;
          else if (f3 == 4) res = v1 ^ v2;
          else if (f3 == 5) res = (f7 & 0x20u) ? uint32_t(int32_t(v1) >> sh) : (v1 >> sh);
          else if (f3 == 6) res = v1 | v2;
          else if (f3 == 7) res = v1 & v2;
        } else {
          c.trap = 1; c.cause = 2; break;
        }
        write_rd(c, rd, res);
        break;
      }
      case 0x0F: { // FENCE (fence.i traps under PicoRV32 CATCH_ILLINSN=1)
        if (f3 != 0) { c.trap = 1; c.cause = 2; }
        break;
      }
      case 0x73: { // SYSTEM / CSR counter reads
        uint32_t csr = insn >> 20;
        if (f3 == 2 && rs1 == 0 &&
            (csr == 0xC00 || csr == 0xC01 || csr == 0xC02 ||
             csr == 0xC80 || csr == 0xC81 || csr == 0xC82)) {
          write_rd(c, rd, uint32_t(steps)); // overwritten by scoreboard via spike_set_gpr()
        } else if (insn == 0x00000073u) {
          c.trap = 1; c.cause = 11; // ecall
        } else if (insn == 0x00100073u) {
          c.trap = 1; c.cause = 3;  // ebreak
        } else {
          c.trap = 1; c.cause = 2;
        }
        break;
      }
      default: c.trap = 1; c.cause = 2; break;
    }
  }
};

rv32imc_iss_t g_iss;

} // namespace

extern "C" {

int spike_init_ex(const char* hex_file, const char*, uint32_t start_pc, const char*) {
  g_iss.reset(start_pc);
  if (hex_file && *hex_file) {
    if (!g_iss.load_hex(hex_file)) return -1;
  }
  return 0;
}

void spike_init(const char* hex_file) {
  (void)spike_init_ex(hex_file, nullptr, 0x80000000u, nullptr);
}

void spike_step(uint32_t num_steps) {
  g_iss.last_trapped = false;
  for (uint32_t i = 0; i < num_steps; ++i) {
    g_iss.step_one();
    if (g_iss.last_trapped) break;
  }
}

void spike_get_state(uint64_t* pc, uint32_t* regs, uint32_t* trap) {
  if (pc)   *pc = g_iss.pc;
  if (regs) std::memcpy(regs, g_iss.xpr, sizeof(uint32_t) * 32);
  if (trap) *trap = g_iss.last_trapped ? 1u : 0u;
}

void spike_get_commit(uint32_t* pc_rdata, uint32_t* pc_wdata, uint32_t* insn,
                      uint32_t* rd_addr,  uint32_t* rd_wdata,
                      uint32_t* mem_addr, uint32_t* mem_rmask, uint32_t* mem_wmask,
                      uint32_t* mem_rdata, uint32_t* mem_wdata,
                      uint32_t* trap, uint32_t* cause) {
  const commit_t& c = g_iss.last;
  if (pc_rdata)  *pc_rdata  = c.pc_rdata;
  if (pc_wdata)  *pc_wdata  = c.pc_wdata;
  if (insn)      *insn      = c.insn;
  if (rd_addr)   *rd_addr   = c.rd_addr;
  if (rd_wdata)  *rd_wdata  = c.rd_wdata;
  if (mem_addr)  *mem_addr  = c.mem_addr;
  if (mem_rmask) *mem_rmask = c.mem_rmask;
  if (mem_wmask) *mem_wmask = c.mem_wmask;
  if (mem_rdata) *mem_rdata = c.mem_rdata;
  if (mem_wdata) *mem_wdata = c.mem_wdata;
  if (trap)      *trap      = c.trap;
  if (cause)     *cause     = c.cause;
}

void spike_set_gpr(uint32_t idx, uint32_t value) {
  if (idx > 0 && idx < 32) {
    g_iss.xpr[idx] = value;
    if (g_iss.last.rd_addr == idx) g_iss.last.rd_wdata = value;
  }
}

void spike_fini(void) {
  std::printf("[spike_dpi] shutdown: steps=%" PRIu64 " traps=%" PRIu64 "\n",
              g_iss.steps, g_iss.traps);
}

} // extern "C"
